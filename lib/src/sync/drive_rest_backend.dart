import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'backoff.dart';
import 'sync_models.dart';

typedef AccessTokenProvider = Future<String> Function({bool forceRefresh});

/// Google Drive API v3 client restricted to the `drive.appdata` scope: every
/// file lives in the hidden per-app `appDataFolder` of the user's own Drive.
class DriveRestBackend implements DriveBackend {
  DriveRestBackend({
    required this.accessToken,
    http.Client? client,
    this.sleep,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  final AccessTokenProvider accessToken;
  final http.Client _client;
  final SleepFn? sleep;
  final Duration requestTimeout;

  static const _api = 'https://www.googleapis.com/drive/v3';
  static const _upload = 'https://www.googleapis.com/upload/drive/v3/files';
  static const _fileFields = 'id,name,appProperties';
  static const _resumableThreshold = 5 * 1024 * 1024;

  static const _kProject = 'pid';
  static const _kUpdated = 'ms';
  static const _kDeleted = 'del';
  static const _kName = 'nm';

  /// Image files carry no [_kProject], so older builds ignore them.
  static const _kAssetOf = 'assetOf';
  static const _kHash = 'hash';

  /// Sends one request with auth, error mapping and backoff on 403/429/5xx.
  Future<http.Response> _send(
    Future<http.Response> Function(Map<String, String> headers) build,
  ) {
    return withBackoff(() async {
      var forceRefresh = false;
      for (var attempt = 0; attempt < 2; attempt++) {
        final token = await accessToken(forceRefresh: forceRefresh);
        final http.Response response;
        try {
          response = await build({'Authorization': 'Bearer $token'})
              .timeout(requestTimeout);
        } on TimeoutException {
          throw SyncOfflineException('timeout');
        } on http.ClientException catch (e) {
          throw SyncOfflineException(e.message);
        } on Exception catch (e) {
          // SocketException and friends (dart:io is not importable on web).
          throw SyncOfflineException(e.toString());
        }
        final code = response.statusCode;
        if (code == 401 && !forceRefresh) {
          forceRefresh = true; // token may simply have expired
          continue;
        }
        if (code == 401) throw SyncAuthException('unauthorized');
        if (code == 429 ||
            code >= 500 ||
            (code == 403 && _isRateLimit(response))) {
          throw SyncRetryableException(code, response.body);
        }
        return response;
      }
      throw SyncAuthException('unauthorized');
    }, sleep: sleep);
  }

  static bool _isRateLimit(http.Response r) {
    final body = r.body.toLowerCase();
    return body.contains('ratelimit') || body.contains('quotaexceeded');
  }

  void _ensureOk(http.Response r, [String what = 'Drive request']) {
    if (r.statusCode >= 200 && r.statusCode < 300) return;
    if (r.statusCode == 403) throw SyncAuthException('forbidden: ${r.body}');
    throw Exception('$what failed (${r.statusCode}): ${r.body}');
  }

  RemoteFile? _parse(Map<String, dynamic> json) {
    final props = (json['appProperties'] as Map?)?.cast<String, dynamic>();
    final pid = props?[_kProject] as String?;
    if (pid == null) return null; // not one of ours
    return RemoteFile(
      fileId: json['id'] as String,
      projectId: pid,
      name: props?[_kName] as String? ?? '',
      updatedAtMs: int.tryParse('${props?[_kUpdated]}') ?? 0,
      deleted: props?[_kDeleted] == '1',
    );
  }

  @override
  Future<List<RemoteFile>> listAll() async {
    final result = <RemoteFile>[];
    String? pageToken;
    do {
      final uri = Uri.parse('$_api/files').replace(
        queryParameters: {
          'spaces': 'appDataFolder',
          'pageSize': '1000',
          'q': 'trashed=false',
          'fields': 'nextPageToken,files($_fileFields)',
          'pageToken': ?pageToken,
        },
      );
      final r = await _send((h) => _client.get(uri, headers: h));
      _ensureOk(r, 'List files');
      final json = jsonDecode(r.body) as Map<String, dynamic>;
      for (final f in (json['files'] as List? ?? const [])) {
        final parsed = _parse(Map<String, dynamic>.from(f as Map));
        if (parsed != null) result.add(parsed);
      }
      pageToken = json['nextPageToken'] as String?;
    } while (pageToken != null);
    return result;
  }

  @override
  Future<String> startPageToken() async {
    final uri = Uri.parse('$_api/changes/startPageToken')
        .replace(queryParameters: {'spaces': 'appDataFolder'});
    final r = await _send((h) => _client.get(uri, headers: h));
    _ensureOk(r, 'Start page token');
    return (jsonDecode(r.body) as Map)['startPageToken'] as String;
  }

  @override
  Future<RemoteChanges> changes(String pageToken) async {
    final changed = <String, RemoteFile>{};
    final removed = <String>[];
    var token = pageToken;
    while (true) {
      final uri = Uri.parse('$_api/changes').replace(
        queryParameters: {
          'pageToken': token,
          'spaces': 'appDataFolder',
          'pageSize': '100',
          'fields':
              'nextPageToken,newStartPageToken,changes(fileId,removed,file($_fileFields,trashed))',
        },
      );
      final r = await _send((h) => _client.get(uri, headers: h));
      if (r.statusCode == 410 || r.statusCode == 404) {
        throw SyncTokenExpiredException();
      }
      _ensureOk(r, 'List changes');
      final json = jsonDecode(r.body) as Map<String, dynamic>;
      for (final c in (json['changes'] as List? ?? const [])) {
        final change = Map<String, dynamic>.from(c as Map);
        final fileId = change['fileId'] as String;
        final file = change['file'] as Map?;
        if (change['removed'] == true ||
            file == null ||
            file['trashed'] == true) {
          removed.add(fileId);
          continue;
        }
        final parsed = _parse(Map<String, dynamic>.from(file));
        if (parsed != null) changed[fileId] = parsed;
      }
      final next = json['nextPageToken'] as String?;
      if (next != null) {
        token = next;
        continue;
      }
      return RemoteChanges(
        changed: changed.values.toList(),
        removedFileIds: removed,
        newPageToken: json['newStartPageToken'] as String? ?? token,
      );
    }
  }

  @override
  Future<Uint8List> download(String fileId) async {
    final uri = Uri.parse('$_api/files/$fileId')
        .replace(queryParameters: {'alt': 'media'});
    final r = await _send((h) => _client.get(uri, headers: h));
    _ensureOk(r, 'Download');
    return r.bodyBytes;
  }

  @override
  Future<Map<String, String>> listAssets(String projectId) async {
    final result = <String, String>{};
    final id = projectId.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    String? pageToken;
    do {
      final uri = Uri.parse('$_api/files').replace(
        queryParameters: {
          'spaces': 'appDataFolder',
          'pageSize': '1000',
          'q':
              "appProperties has { key='$_kAssetOf' and value='$id' } "
              'and trashed=false',
          'fields': 'nextPageToken,files($_fileFields)',
          'pageToken': ?pageToken,
        },
      );
      final r = await _send((h) => _client.get(uri, headers: h));
      _ensureOk(r, 'List images');
      final json = jsonDecode(r.body) as Map<String, dynamic>;
      for (final f in (json['files'] as List? ?? const [])) {
        final file = f as Map;
        final hash = (file['appProperties'] as Map?)?[_kHash];
        if (hash is String) result[hash] = file['id'] as String;
      }
      pageToken = json['nextPageToken'] as String?;
    } while (pageToken != null);
    return result;
  }

  @override
  Future<void> uploadAsset(
    String projectId,
    String hash,
    Uint8List bytes,
  ) async {
    final metadata = <String, dynamic>{
      'name': '$projectId.$hash',
      'appProperties': {_kAssetOf: projectId, _kHash: hash},
      'parents': ['appDataFolder'],
    };
    const type = 'application/octet-stream';
    final r = await (bytes.length >= _resumableThreshold
        ? _resumableUpload(null, metadata, bytes, contentType: type)
        : _multipartUpload(null, metadata, bytes, contentType: type));
    _ensureOk(r, 'Upload image');
  }

  @override
  Future<RemoteFile?> stat(String fileId) async {
    final uri = Uri.parse('$_api/files/$fileId')
        .replace(queryParameters: {'fields': _fileFields});
    final r = await _send((h) => _client.get(uri, headers: h));
    if (r.statusCode == 404) return null;
    _ensureOk(r, 'File info');
    return _parse(jsonDecode(r.body) as Map<String, dynamic>);
  }

  @override
  Future<void> deleteFile(String fileId) async {
    final uri = Uri.parse('$_api/files/$fileId');
    final r = await _send((h) => _client.delete(uri, headers: h));
    if (r.statusCode != 404) _ensureOk(r, 'Delete');
  }

  @override
  Future<RemoteFile> upload({
    String? fileId,
    required String projectId,
    required String name,
    required int updatedAtMs,
    required bool deleted,
    required Uint8List bytes,
  }) async {
    final metadata = <String, dynamic>{
      'name': '$projectId.sketch.gz',
      'appProperties': {
        _kProject: projectId,
        _kUpdated: '$updatedAtMs',
        _kDeleted: deleted ? '1' : '0',
        _kName: _clip(name),
      },
      if (fileId == null) 'parents': ['appDataFolder'],
    };

    http.Response r = await (bytes.length >= _resumableThreshold
        ? _resumableUpload(fileId, metadata, bytes)
        : _multipartUpload(fileId, metadata, bytes));
    if (fileId != null && r.statusCode == 404) {
      // The cloud file vanished (e.g. app data cleared): recreate it.
      metadata['parents'] = ['appDataFolder'];
      r = await (bytes.length >= _resumableThreshold
          ? _resumableUpload(null, metadata, bytes)
          : _multipartUpload(null, metadata, bytes));
    }
    _ensureOk(r, 'Upload');
    final parsed = _parse(jsonDecode(r.body) as Map<String, dynamic>);
    if (parsed == null) throw Exception('Upload returned no project metadata');
    return parsed;
  }

  Future<http.Response> _multipartUpload(
    String? fileId,
    Map<String, dynamic> metadata,
    Uint8List bytes, {
    String contentType = 'application/gzip',
  }) {
    const boundary = 'sketch_sync_boundary_7f3a';
    final head = utf8.encode(
      '--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n'
      '${jsonEncode(metadata)}\r\n'
      '--$boundary\r\nContent-Type: $contentType\r\n\r\n',
    );
    final tail = utf8.encode('\r\n--$boundary--');
    final body = Uint8List(head.length + bytes.length + tail.length)
      ..setRange(0, head.length, head)
      ..setRange(head.length, head.length + bytes.length, bytes)
      ..setRange(
        head.length + bytes.length,
        head.length + bytes.length + tail.length,
        tail,
      );
    final uri = Uri.parse(fileId == null ? _upload : '$_upload/$fileId')
        .replace(
          queryParameters: {'uploadType': 'multipart', 'fields': _fileFields},
        );
    return _send(
      (h) => fileId == null
          ? _client.post(
              uri,
              headers: {
                ...h,
                'Content-Type': 'multipart/related; boundary=$boundary',
              },
              body: body,
            )
          : _client.patch(
              uri,
              headers: {
                ...h,
                'Content-Type': 'multipart/related; boundary=$boundary',
              },
              body: body,
            ),
    );
  }

  Future<http.Response> _resumableUpload(
    String? fileId,
    Map<String, dynamic> metadata,
    Uint8List bytes, {
    String contentType = 'application/gzip',
  }) async {
    final init = Uri.parse(fileId == null ? _upload : '$_upload/$fileId')
        .replace(
          queryParameters: {'uploadType': 'resumable', 'fields': _fileFields},
        );
    final started = await _send((h) {
      final headers = {
        ...h,
        'Content-Type': 'application/json; charset=UTF-8',
        'X-Upload-Content-Type': contentType,
        'X-Upload-Content-Length': '${bytes.length}',
      };
      final body = jsonEncode(metadata);
      return fileId == null
          ? _client.post(init, headers: headers, body: body)
          : _client.patch(init, headers: headers, body: body);
    });
    if (started.statusCode == 404) return started;
    _ensureOk(started, 'Start resumable upload');
    final session = started.headers['location'];
    if (session == null) throw Exception('Resumable upload has no session URI');
    return _send(
      (h) => _client.put(
        Uri.parse(session),
        headers: {...h, 'Content-Type': contentType},
        body: bytes,
      ),
    );
  }

  /// appProperties values are limited to 124 bytes (key + value).
  static String _clip(String name) {
    var out = name;
    while (utf8.encode(out).length > 100) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }
}
