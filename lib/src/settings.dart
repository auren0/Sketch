import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../fluent_icons.dart';
import 'editor/symmetry.dart';

enum AppLanguage {
  en('en', 'English'),
  ru('ru', 'Русский'),
  de('de', 'Deutsch');

  const AppLanguage(this.code, this.nativeLabel);
  final String code;
  final String nativeLabel;
}

enum AppTheme {
  /// Follows the operating system brightness (light or dark).
  system(FluentIcons.phone_desktop_24_regular),
  light(FluentIcons.weather_sunny_24_regular),
  dark(FluentIcons.weather_moon_24_regular),
  oled(FluentIcons.dark_theme_24_regular);

  const AppTheme(this.icon);
  final IconData icon;
}

enum AppFont {
  raleway('Raleway', 'Raleway', FluentIcons.text_font_24_regular),
  montserrat('Montserrat', 'Montserrat', FluentIcons.text_font_24_regular),
  robotoMono(
    'Roboto Mono',
    'RobotoMono',
    FluentIcons.text_font_info_24_regular,
  );

  const AppFont(this.label, this.family, this.icon);
  final String label;
  final String family;
  final IconData icon;
}

enum AppWeight {
  regular(FluentIcons.text_font_24_regular),
  bold(FluentIcons.text_font_info_24_regular);

  const AppWeight(this.icon);
  final IconData icon;
}

enum AppAccent {
  violet(Color(0xFF6750A4)),
  blue(Color(0xFF007AFF)),
  teal(Color(0xFF00A6A6)),
  green(Color(0xFF34C759)),
  orange(Color(0xFFFF9500)),
  pink(Color(0xFFFF2D55));

  const AppAccent(this.color);
  final Color color;
}

class AppSettings extends ChangeNotifier {
  static const _themeKey = 'sketch_theme_v1';
  static const _fontKey = 'sketch_font_v1';
  static const _weightKey = 'sketch_weight_v1';
  static const _accentKey = 'sketch_accent_v1';
  static const _languageKey = 'sketch_language_v1';
  static const _diagnosticsKey = 'sketch_diagnostics_v1';
  static const _symmetryKey = 'sketch_symmetry_v1';
  static const _snappingKey = 'sketch_snapping_v1';

  AppTheme theme = AppTheme.system;
  AppFont font = AppFont.raleway;
  AppWeight weight = AppWeight.regular;
  AppAccent accent = AppAccent.violet;
  AppLanguage language = AppLanguage.en;
  bool performanceOverlayEnabled = false;
  bool snapping = true;
  SymmetrySettings symmetry = const SymmetrySettings();

  AppSettings() {
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final themeName = prefs.getString(_themeKey);
      final fontName = prefs.getString(_fontKey);
      final weightName = prefs.getString(_weightKey);
      final accentName = prefs.getString(_accentKey);
      final languageCode = prefs.getString(_languageKey);

      if (themeName != null) {
        theme = AppTheme.values.firstWhere(
          (value) => value.name == themeName,
          orElse: () => AppTheme.system,
        );
      }
      if (fontName != null) {
        font = AppFont.values.firstWhere(
          (value) => value.name == fontName,
          orElse: () => AppFont.raleway,
        );
      }
      if (weightName != null) {
        weight = AppWeight.values.firstWhere(
          (value) => value.name == weightName,
          orElse: () => AppWeight.regular,
        );
      }
      if (accentName != null) {
        accent = AppAccent.values.firstWhere(
          (value) => value.name == accentName,
          orElse: () => AppAccent.violet,
        );
      }
      if (languageCode != null) {
        language = AppLanguage.values.firstWhere(
          (value) => value.code == languageCode,
          orElse: () => AppLanguage.en,
        );
      }
      final diagnosticsVal = prefs.getBool(_diagnosticsKey);
      if (diagnosticsVal != null) {
        performanceOverlayEnabled = diagnosticsVal;
      }

      snapping = prefs.getBool(_snappingKey) ?? true;
      symmetry = SymmetrySettings.decode(prefs.getString(_symmetryKey));

      notifyListeners();
    } catch (error) {
      debugPrint('Could not load app settings: $error');
    }
  }

  Future<void> _persist(String key, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    } catch (error) {
      debugPrint('Could not persist $key: $error');
    }
  }

  Future<void> setTheme(AppTheme value) async {
    if (theme == value) return;
    theme = value;
    notifyListeners();
    await _persist(_themeKey, value.name);
  }

  Future<void> setFont(AppFont value) async {
    if (font == value) return;
    font = value;
    notifyListeners();
    await _persist(_fontKey, value.name);
  }

  Future<void> setWeight(AppWeight value) async {
    if (weight == value) return;
    weight = value;
    notifyListeners();
    await _persist(_weightKey, value.name);
  }

  Future<void> setAccent(AppAccent value) async {
    if (accent == value) return;
    accent = value;
    notifyListeners();
    await _persist(_accentKey, value.name);
  }

  Future<void> setLanguage(AppLanguage value) async {
    if (language == value) return;
    language = value;
    notifyListeners();
    await _persist(_languageKey, value.code);
  }

  Future<void> _persistBool(String key, bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, value);
    } catch (error) {
      debugPrint('Could not persist $key: $error');
    }
  }

  Future<void> setSymmetry(SymmetrySettings value) async {
    if (symmetry == value) return;
    symmetry = value;
    notifyListeners();
    await _persist(_symmetryKey, value.encode());
  }

  Future<void> setSnapping(bool value) async {
    if (snapping == value) return;
    snapping = value;
    notifyListeners();
    await _persistBool(_snappingKey, value);
  }

  Future<void> setPerformanceOverlayEnabled(bool value) async {
    if (performanceOverlayEnabled == value) return;
    performanceOverlayEnabled = value;
    notifyListeners();
    await _persistBool(_diagnosticsKey, value);
  }
}

class AppScope extends InheritedNotifier<AppSettings> {
  const AppScope({
    super.key,
    required AppSettings settings,
    required super.child,
  }) : super(notifier: settings);

  static AppSettings? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<AppScope>()?.notifier;
  }

  static AppSettings of(BuildContext context) {
    final settings = maybeOf(context);
    assert(settings != null, 'AppScope is missing above this context');
    return settings!;
  }
}
