import 'auth_service.dart';

/// Web (no dart:io): programmatic Google sign-in is not available. The
/// google_sign_in web plugin only supports a rendered Google button plus a
/// separate scope-authorization step, which this app does not ship yet.
AuthService createAuthService() =>
    UnavailableAuthService(AuthUnavailable.platform);
