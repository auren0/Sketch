import 'package:google_sign_in/google_sign_in.dart';

import '../sync_models.dart';
import 'auth_service.dart';

/// Android sign-in through Credential Manager (google_sign_in 7).
/// Requires an Android OAuth client (package + SHA-1) and a web client ID
/// passed as [serverClientId].
class GoogleSignInAuth extends AuthService {
  GoogleSignInAuth({required this.serverClientId});

  final String serverClientId;
  GoogleSignInAccount? _account;
  Future<void>? _init;

  Future<void> _ensureInit() => _init ??= GoogleSignIn.instance.initialize(
    serverClientId: serverClientId.isEmpty ? null : serverClientId,
  );

  @override
  AuthUnavailable? get unavailable =>
      serverClientId.isEmpty ? AuthUnavailable.notConfigured : null;

  @override
  String? get accountLabel => _account?.email;

  @override
  Future<bool> restore() async {
    if (unavailable != null) return false;
    try {
      await _ensureInit();
      _account = await GoogleSignIn.instance.attemptLightweightAuthentication();
      if (_account == null) return false;
      // Silent authorization only; never show UI from here.
      final authz = await _account!.authorizationClient.authorizationForScopes([
        kDriveAppDataScope,
      ]);
      if (authz == null) {
        _account = null;
        return false;
      }
      return true;
    } catch (_) {
      _account = null;
      return false;
    }
  }

  @override
  Future<void> signIn() async {
    await _ensureInit();
    final account = await GoogleSignIn.instance.authenticate(
      scopeHint: const [kDriveAppDataScope],
    );
    await account.authorizationClient.authorizeScopes([kDriveAppDataScope]);
    _account = account;
  }

  @override
  Future<void> signOut() async {
    _account = null;
    try {
      await _ensureInit();
      await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }

  @override
  Future<String> accessToken({bool forceRefresh = false}) async {
    final account = _account;
    if (account == null) throw SyncAuthException('not signed in');
    final client = account.authorizationClient;
    if (forceRefresh) {
      final stale = await client.authorizationForScopes([kDriveAppDataScope]);
      if (stale != null) {
        await client.clearAuthorizationToken(accessToken: stale.accessToken);
      }
    }
    final authz = await client.authorizationForScopes([kDriveAppDataScope]);
    if (authz == null) throw SyncAuthException('authorization required');
    return authz.accessToken;
  }
}
