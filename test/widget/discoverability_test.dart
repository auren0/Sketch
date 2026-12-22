import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sketch/fluent_icons.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/settings.dart';
import 'package:sketch/src/storage/project_store.dart';
import 'package:sketch/src/ui/drawing_page.dart';
import 'package:sketch/src/ui/settings_page.dart';

const _moreStart = ValueKey<String>('rail-more-start');
const _moreEnd = ValueKey<String>('rail-more-end');

Future<void> _pumpEditor(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: DrawingPage(
        project: SketchDocument.blank(name: 'T', width: 800, height: 600),
        onChanged: (_) async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // Phones, a low desktop window, and an iPad in both orientations.
  for (final size in const [
    Size(320, 640),
    Size(390, 844),
    Size(1200, 600),
    Size(820, 1180),
    Size(1180, 820),
  ]) {
    testWidgets('Layers is pinned on screen at $size', (tester) async {
      await _pumpEditor(tester, size);

      final layers = find.byIcon(FluentIcons.layer_24_regular);
      final screen = Offset.zero & size;
      expect(screen.contains(tester.getCenter(layers)), isTrue);
      expect(
        find.ancestor(of: layers, matching: find.byType(SingleChildScrollView)),
        findsNothing,
      );
      expect(layers.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (size, axis) in const [
    (Size(380, 780), Offset(-2000, 0)),
    (Size(1200, 500), Offset(0, -2000)),
  ]) {
    testWidgets('scroll arrows follow the position at $size', (tester) async {
      await _pumpEditor(tester, size);
      expect(find.byKey(_moreStart), findsNothing);
      expect(find.byKey(_moreEnd), findsOneWidget);

      final rail = find.ancestor(
        of: find.byIcon(FluentIcons.color_fill_24_regular),
        matching: find.byType(SingleChildScrollView),
      );
      await tester.drag(rail, axis);
      await tester.pumpAndSettle();

      expect(find.byKey(_moreStart), findsOneWidget);
      expect(find.byKey(_moreEnd), findsNothing);
    });
  }

  testWidgets('no scroll arrows when the whole rail fits', (tester) async {
    await _pumpEditor(tester, const Size(1400, 1200));
    expect(find.byKey(_moreStart), findsNothing);
    expect(find.byKey(_moreEnd), findsNothing);
  });

  testWidgets('tour walks through once', (tester) async {
    await _pumpEditor(tester, const Size(390, 844));
    for (var step = 1; step < 5; step++) {
      expect(find.text('$step/5'), findsOneWidget);
      await tester.tap(find.text('Далее'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.text('Понятно'));
    await tester.pumpAndSettle();
    expect(find.text('5/5'), findsNothing);
    expect(await EditorPreferences().tourSeen(), isTrue);
  });

  testWidgets('tour can be skipped and stays hidden', (tester) async {
    await _pumpEditor(tester, const Size(1180, 820));
    await tester.tap(find.text('Пропустить'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox());
    await _pumpEditor(tester, const Size(1180, 820));
    expect(find.text('1/5'), findsNothing);
  });

  testWidgets('settings can bring the tips back', (tester) async {
    await EditorPreferences().setTourSeen(true);
    final settings = AppSettings();
    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(settings: settings)),
    );
    await tester.pumpAndSettle();

    final button = find.text('Show tips again');
    await tester.scrollUntilVisible(button, 200);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(await EditorPreferences().tourSeen(), isFalse);
  });
}
