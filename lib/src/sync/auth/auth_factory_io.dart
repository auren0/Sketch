import 'dart:io';

import 'android_auth.dart';
import 'auth_service.dart';
import 'loopback_auth.dart';

AuthService createAuthService() {
  if (Platform.isAndroid) {
    return GoogleSignInAuth(serverClientId: GoogleOAuthConfig.webClientId);
  }
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    return LoopbackOAuthAuth(
      clientId: GoogleOAuthConfig.desktopClientId,
      clientSecret: GoogleOAuthConfig.desktopClientSecret,
    );
  }
  return UnavailableAuthService(AuthUnavailable.platform);
}
