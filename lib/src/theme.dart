import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../fluent_icons.dart';

import 'settings.dart';

const Color kPaper = Color(0xFFFBFBF9);

const List<Color> kPalette = [
  Color(0xFF1C1C1E),
  Color(0xFF8E8E93),
  Color(0xFFFF3B30),
  Color(0xFFFF9500),
  Color(0xFFFFCC00),
  Color(0xFF34C759),
  Color(0xFF007AFF),
  Color(0xFFAF52DE),
];

ThemeData buildSketchTheme(
  AppTheme mode,
  AppFont font,
  AppWeight weight,
  AppAccent accent,
) {
  final isLight = mode == AppTheme.light;
  var scheme = ColorScheme.fromSeed(
    seedColor: accent.color,
    brightness: isLight ? Brightness.light : Brightness.dark,
  );

  if (mode == AppTheme.oled) {
    scheme = scheme.copyWith(
      surface: Colors.black,
      surfaceContainerLowest: Colors.black,
      surfaceContainerLow: const Color(0xFF070707),
      surfaceContainer: const Color(0xFF0E0E0E),
      surfaceContainerHigh: const Color(0xFF151515),
      surfaceContainerHighest: const Color(0xFF1C1C1C),
      surfaceTint: Colors.transparent,
      outlineVariant: const Color(0xFF2A2A2A),
    );
  }

  final typography = Typography.material2021(
    platform: defaultTargetPlatform,
    colorScheme: scheme,
  );
  final baseTextTheme = (isLight ? typography.black : typography.white).apply(
    fontFamily: font.family,
  );
  final textTheme = weight == AppWeight.bold
      ? _boldTextTheme(baseTextTheme)
      : baseTextTheme;

  return ThemeData(
    useMaterial3: true,
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (_) =>
          const Icon(FluentIcons.arrow_left_24_regular),
      closeButtonIconBuilder: (_) => const Icon(FluentIcons.dismiss_24_regular),
    ),
    colorScheme: scheme,
    fontFamily: font.family,
    textTheme: textTheme,
    primaryTextTheme: textTheme,
    scaffoldBackgroundColor: isLight
        ? kPaper
        : (mode == AppTheme.oled ? Colors.black : scheme.surface),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: DesktopFadePageTransitionsBuilder(),
        TargetPlatform.windows: DesktopFadePageTransitionsBuilder(),
        TargetPlatform.linux: DesktopFadePageTransitionsBuilder(),
        TargetPlatform.fuchsia: DesktopFadePageTransitionsBuilder(),
      },
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.45)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: false,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.outline.withValues(alpha: 0.65)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.outline.withValues(alpha: 0.65)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.error),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.error, width: 2),
      ),
    ),
  );
}

TextTheme _boldTextTheme(TextTheme theme) {
  TextStyle? bold(TextStyle? style) {
    if (style == null) return null;
    final value = (style.fontWeight ?? FontWeight.w400).value + 300;
    return style.copyWith(
      fontWeight: FontWeight(value > FontWeight.w900.value ? 900 : value),
    );
  }

  return TextTheme(
    displayLarge: bold(theme.displayLarge),
    displayMedium: bold(theme.displayMedium),
    displaySmall: bold(theme.displaySmall),
    headlineLarge: bold(theme.headlineLarge),
    headlineMedium: bold(theme.headlineMedium),
    headlineSmall: bold(theme.headlineSmall),
    titleLarge: bold(theme.titleLarge),
    titleMedium: bold(theme.titleMedium),
    titleSmall: bold(theme.titleSmall),
    bodyLarge: bold(theme.bodyLarge),
    bodyMedium: bold(theme.bodyMedium),
    bodySmall: bold(theme.bodySmall),
    labelLarge: bold(theme.labelLarge),
    labelMedium: bold(theme.labelMedium),
    labelSmall: bold(theme.labelSmall),
  );
}

Color workspaceColorFor(Brightness brightness, {bool oled = false}) {
  if (oled) return Colors.black;
  return brightness == Brightness.light
      ? const Color(0xFFE9E9E5)
      : const Color(0xFF17171A);
}

Color workspaceDotColorFor(Brightness brightness) {
  return brightness == Brightness.light
      ? const Color(0x22000000)
      : const Color(0x22FFFFFF);
}

class DesktopFadePageTransitionsBuilder extends PageTransitionsBuilder {
  const DesktopFadePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return FadeTransition(
      opacity: CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      ),
      child: child,
    );
  }
}
