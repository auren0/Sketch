/// Drive scope used by sync: the hidden per-app folder only.
const String kDriveAppDataScope =
    'https://www.googleapis.com/auth/drive.appdata';

/// Why Google sign-in is not offered on this build.
enum AuthUnavailable { platform, notConfigured }

/// Google account access for sync. Sign-in is always user initiated.
abstract class AuthService {
  /// Null when sign-in is available on this platform/build.
  AuthUnavailable? get unavailable;

  /// Account label (email) while signed in, else null.
  String? get accountLabel;

  bool get isSignedIn => accountLabel != null;

  /// Restores a previous session silently (no UI). Returns true when signed in.
  Future<bool> restore();

  /// Interactive sign-in. Throws on cancel/failure.
  Future<void> signIn();

  /// Signs out. Local projects are never touched.
  Future<void> signOut();

  /// A valid OAuth access token for [kDriveAppDataScope].
  /// Throws `SyncAuthException` when the user must sign in again.
  Future<String> accessToken({bool forceRefresh = false});
}

/// Used when sign-in cannot work (web build, iOS, missing client IDs).
class UnavailableAuthService extends AuthService {
  UnavailableAuthService(this._reason);
  final AuthUnavailable _reason;

  @override
  AuthUnavailable? get unavailable => _reason;
  @override
  String? get accountLabel => null;
  @override
  Future<bool> restore() async => false;
  @override
  Future<void> signIn() async =>
      throw UnsupportedError('Google sign-in is not available here');
  @override
  Future<void> signOut() async {}
  @override
  Future<String> accessToken({bool forceRefresh = false}) async =>
      throw UnsupportedError('Google sign-in is not available here');
}

/// OAuth client IDs, injected at build time from an untracked file:
/// `flutter run --dart-define-from-file=google_oauth.json`
/// (see google_oauth.example.json). Nothing secret is committed.
abstract final class GoogleOAuthConfig {
  /// Web-application client ID (Android passes it as serverClientId).
  static const String webClientId = String.fromEnvironment(
    'GOOGLE_WEB_CLIENT_ID',
  );

  /// "Desktop app" client for the Windows loopback flow. Google documents the
  /// desktop client secret as non-confidential, but it still stays out of git.
  static const String desktopClientId = String.fromEnvironment(
    'GOOGLE_DESKTOP_CLIENT_ID',
  );
  static const String desktopClientSecret = String.fromEnvironment(
    'GOOGLE_DESKTOP_CLIENT_SECRET',
  );
}
