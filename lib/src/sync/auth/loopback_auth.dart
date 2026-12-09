import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../sync_models.dart';
import 'auth_service.dart';

/// Desktop OAuth 2.0 loopback flow with PKCE: the system browser signs the
/// user in and redirects to a short-lived listener on 127.0.0.1 (random port).
/// The refresh token is kept in the OS secure store.
class LoopbackOAuthAuth extends AuthService {
  LoopbackOAuthAuth({
    required this.clientId,
    required this.clientSecret,
    FlutterSecureStorage? storage,
    http.Client? client,
  }) : _storage = storage ?? const FlutterSecureStorage(),
       _http = client ?? http.Client();

  final String clientId;
  final String clientSecret;
  final FlutterSecureStorage _storage;
  final http.Client _http;

  static const _refreshKey = 'sketch_google_refresh_token';
  static const _emailKey = 'sketch_google_email';
  static const _authEndpoint = 'https://accounts.google.com/o/oauth2/v2/auth';
  static const _tokenEndpoint = 'https://oauth2.googleapis.com/token';

  String? _email;
  String? _refreshToken;
  String? _accessToken;
  DateTime _expiry = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  AuthUnavailable? get unavailable => clientId.isEmpty || clientSecret.isEmpty
      ? AuthUnavailable.notConfigured
      : null;

  @override
  String? get accountLabel => _refreshToken == null ? null : (_email ?? '');

  @override
  Future<bool> restore() async {
    if (unavailable != null) return false;
    try {
      _refreshToken = await _storage.read(key: _refreshKey);
      _email = await _storage.read(key: _emailKey);
    } catch (_) {
      _refreshToken = null;
    }
    return _refreshToken != null;
  }

  static String _randomString(int length) {
    final rnd = math.Random.secure();
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    return List.generate(
      length,
      (_) => chars[rnd.nextInt(chars.length)],
    ).join();
  }

  @override
  Future<void> signIn() async {
    if (unavailable != null) throw UnsupportedError('Client ID not configured');
    final verifier = _randomString(64);
    final challenge = base64Url
        .encode(sha256.convert(utf8.encode(verifier)).bytes)
        .replaceAll('=', '');
    final state = _randomString(24);

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final redirect = 'http://127.0.0.1:${server.port}';
      final authUrl = Uri.parse(_authEndpoint).replace(
        queryParameters: {
          'client_id': clientId,
          'redirect_uri': redirect,
          'response_type': 'code',
          'scope': 'openid email $kDriveAppDataScope',
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
          'state': state,
          'access_type': 'offline',
          'prompt': 'consent',
        },
      );
      await _openBrowser(authUrl.toString());

      final code = await _awaitCode(server, state).timeout(
        const Duration(minutes: 3),
        onTimeout: () => throw TimeoutException('Sign-in timed out'),
      );
      final response = await _http.post(
        Uri.parse(_tokenEndpoint),
        body: {
          'code': code,
          'client_id': clientId,
          'client_secret': clientSecret,
          'code_verifier': verifier,
          'redirect_uri': redirect,
          'grant_type': 'authorization_code',
        },
      );
      if (response.statusCode != 200) {
        throw Exception('Token exchange failed (${response.statusCode})');
      }
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final refresh = json['refresh_token'] as String?;
      if (refresh == null) throw Exception('No refresh token returned');
      _applyToken(json);
      _refreshToken = refresh;
      _email = _emailFromIdToken(json['id_token'] as String?);
      await _storage.write(key: _refreshKey, value: refresh);
      await _storage.write(key: _emailKey, value: _email ?? '');
    } finally {
      await server.close(force: true);
    }
  }

  Future<String> _awaitCode(HttpServer server, String state) async {
    await for (final request in server) {
      final params = request.uri.queryParameters;
      if (request.uri.path != '/' && request.uri.path.isNotEmpty) {
        request.response.statusCode = 404;
        await request.response.close();
        continue;
      }
      final ok = params['state'] == state && params['code'] != null;
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.html
        ..write(
          '<html><body style="font-family:sans-serif;text-align:center;margin-top:20vh">'
          '<h3>${ok ? 'Signed in. You can close this tab and return to Sketch.' : 'Sign-in was cancelled.'}</h3>'
          '</body></html>',
        );
      await request.response.close();
      if (ok) return params['code']!;
      throw Exception(params['error'] ?? 'Sign-in failed');
    }
    throw Exception('Sign-in listener closed');
  }

  static Future<void> _openBrowser(String url) async {
    if (Platform.isWindows) {
      await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
    } else if (Platform.isMacOS) {
      await Process.run('open', [url]);
    } else {
      await Process.run('xdg-open', [url]);
    }
  }

  void _applyToken(Map<String, dynamic> json) {
    _accessToken = json['access_token'] as String?;
    final seconds = (json['expires_in'] as num?)?.toInt() ?? 3600;
    // Refresh a minute early.
    _expiry = DateTime.now().add(Duration(seconds: seconds - 60));
  }

  static String? _emailFromIdToken(String? idToken) {
    if (idToken == null) return null;
    final parts = idToken.split('.');
    if (parts.length < 2) return null;
    try {
      final payload = utf8.decode(
        base64Url.decode(base64Url.normalize(parts[1])),
      );
      return (jsonDecode(payload) as Map)['email'] as String?;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> accessToken({bool forceRefresh = false}) async {
    final refresh = _refreshToken;
    if (refresh == null) throw SyncAuthException('not signed in');
    if (!forceRefresh &&
        _accessToken != null &&
        DateTime.now().isBefore(_expiry)) {
      return _accessToken!;
    }
    final http.Response response;
    try {
      response = await _http.post(
        Uri.parse(_tokenEndpoint),
        body: {
          'client_id': clientId,
          'client_secret': clientSecret,
          'refresh_token': refresh,
          'grant_type': 'refresh_token',
        },
      );
    } on Exception catch (e) {
      throw SyncOfflineException(e.toString());
    }
    if (response.statusCode == 400 || response.statusCode == 401) {
      // invalid_grant: access revoked or token expired. Ask for sign-in again.
      await _clearStored();
      throw SyncAuthException('refresh token rejected');
    }
    if (response.statusCode != 200) {
      throw SyncRetryableException(response.statusCode, response.body);
    }
    _applyToken(jsonDecode(response.body) as Map<String, dynamic>);
    return _accessToken!;
  }

  Future<void> _clearStored() async {
    _refreshToken = null;
    _accessToken = null;
    _email = null;
    try {
      await _storage.delete(key: _refreshKey);
      await _storage.delete(key: _emailKey);
    } catch (_) {}
  }

  @override
  Future<void> signOut() async {
    final refresh = _refreshToken;
    await _clearStored();
    if (refresh != null) {
      try {
        // Best effort: revoke so the app loses access on Google's side too.
        await _http.post(
          Uri.parse('https://oauth2.googleapis.com/revoke'),
          body: {'token': refresh},
        );
      } catch (_) {}
    }
  }
}
