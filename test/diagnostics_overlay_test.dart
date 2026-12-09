import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/ui/settings_page.dart';
import 'package:sketch/src/ui/widgets/performance_hud.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Performance diagnostics toggle persists and shows HUD', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final settings = AppSettings();
    expect(settings.performanceOverlayEnabled, isFalse);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SettingsPage(settings: settings)),
      ),
    );
    await tester.pumpAndSettle();

    // Verify switch is off initially
    final switchFinder = find.byType(Switch);
    expect(switchFinder, findsOneWidget);
    expect(tester.widget<Switch>(switchFinder).value, isFalse);

    // Scroll until visible and toggle switch on
    await tester.ensureVisible(switchFinder);
    await tester.pumpAndSettle();
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();

    expect(settings.performanceOverlayEnabled, isTrue);

    // Verify persistence in SharedPreferences
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('sketch_diagnostics_v1'), isTrue);

    // Pump with PerformanceHud
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PerformanceHud())),
    );
    await tester.pump();
    expect(find.byType(PerformanceHud), findsOneWidget);
    expect(find.textContaining('FPS'), findsOneWidget);
  });
}
