// ignore_for_file: avoid_print

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sketch/src/settings.dart';
import 'package:sketch/src/theme.dart';
import 'package:sketch/src/ui/projects_page.dart';
import 'package:sketch/src/ui/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('20 navigation cycles between ProjectsPage and SettingsPage', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);

    final settings = AppSettings()..language = AppLanguage.ru;
    final theme = buildSketchTheme(
      AppTheme.dark,
      AppFont.raleway,
      AppWeight.regular,
      AppAccent.blue,
    );

    await tester.pumpWidget(
      AppScope(
        settings: settings,
        child: MaterialApp(
          theme: theme,
          home: ProjectsPage(settings: settings),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));

    final stopwatch = Stopwatch()..start();
    final frameDurations = <Duration>[];

    for (var cycle = 0; cycle < 20; cycle++) {
      // 1. Open Settings
      final settingsButton = find.byTooltip('Настройки');
      expect(settingsButton, findsOneWidget);

      await tester.tap(settingsButton);
      await tester.pump(); // start route animation

      // Pump through the page transition
      for (var f = 0; f < 25; f++) {
        final fStart = stopwatch.elapsed;
        await tester.pump(const Duration(milliseconds: 16));
        frameDurations.add(stopwatch.elapsed - fStart);
      }
      expect(find.byType(SettingsPage), findsOneWidget);

      // 2. Close Settings (Back)
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.pop();
      await tester.pump();

      // Pump through exit transition
      for (var f = 0; f < 30; f++) {
        final fStart = stopwatch.elapsed;
        await tester.pump(const Duration(milliseconds: 16));
        frameDurations.add(stopwatch.elapsed - fStart);
      }
      expect(find.byType(SettingsPage), findsNothing);
    }

    final totalElapsedMs = stopwatch.elapsedMilliseconds;
    print('NAV_BENCH: 20 cycles total time: ${totalElapsedMs}ms');
    print(
      'NAV_BENCH: Total pumped transition frames: ${frameDurations.length}',
    );
  });
}
