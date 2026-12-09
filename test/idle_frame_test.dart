// ignore_for_file: avoid_print

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/theme.dart';
import 'package:sketch/src/ui/drawing_page.dart';
import 'package:sketch/src/ui/projects_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Check if idle ProjectsPage continuously schedules frames', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);

    final settings = AppSettings();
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

    // Let any initial loading/microtasks complete
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    print(
      'Has CircularProgressIndicator: ${find.byType(CircularProgressIndicator).evaluate().isNotEmpty}',
    );
    print(
      'Has empty text: ${find.text('Ваша галерея пуста').evaluate().isNotEmpty}',
    );
    print(
      'Has scheduled frame before idle check: ${tester.binding.hasScheduledFrame}',
    );

    // Now app should be completely idle!
    // Check if any frame is scheduled or if frames keep firing
    var frameCount = 0;
    void countFrame(Duration timestamp) {
      frameCount++;
    }

    SchedulerBinding.instance.addPersistentFrameCallback(countFrame);

    // Pump a single frame
    await tester.pump();
    final initialCount = frameCount;

    // Wait 500ms without touching anything
    await tester.pump(const Duration(milliseconds: 500));
    final laterCount = frameCount;

    print(
      'IDLE_TEST: frames scheduled while idle: ${laterCount - initialCount}',
    );
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('Check if idle DrawingPage continuously schedules frames', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.reset);

    final settings = AppSettings();
    final theme = buildSketchTheme(
      AppTheme.dark,
      AppFont.raleway,
      AppWeight.regular,
      AppAccent.blue,
    );
    final doc = SketchDocument.blank(
      name: 'Idle test',
      width: 1200,
      height: 800,
    );

    await tester.pumpWidget(
      AppScope(
        settings: settings,
        child: MaterialApp(
          theme: theme,
          home: DrawingPage(project: doc, onChanged: (_) async {}),
        ),
      ),
    );

    // Settle startup timers/preferences
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    var frameCount = 0;
    void countFrame(Duration timestamp) {
      frameCount++;
    }

    SchedulerBinding.instance.addPersistentFrameCallback(countFrame);

    await tester.pump();
    final initialCount = frameCount;

    // Idle for 1000ms
    await tester.pump(const Duration(milliseconds: 1000));
    final laterCount = frameCount;

    print(
      'IDLE_DRAWING_TEST: frames scheduled while idle: ${laterCount - initialCount}',
    );
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
