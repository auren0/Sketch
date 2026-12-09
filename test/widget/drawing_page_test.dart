import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/ui/drawing_page.dart';

SketchDocument _document() =>
    SketchDocument.blank(name: 'Widget test', width: 800, height: 600);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> setViewport(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
  }

  testWidgets('draws a stroke and autosaves it', (tester) async {
    await setViewport(tester, const Size(1200, 800));
    SketchDocument? saved;

    await tester.pumpWidget(
      MaterialApp(
        home: DrawingPage(
          project: _document(),
          onChanged: (document) async => saved = document,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final gesture = await tester.startGesture(
      const Offset(400, 300),
      kind: PointerDeviceKind.touch,
    );
    await gesture.moveTo(const Offset(480, 340));
    await gesture.moveTo(const Offset(560, 380));
    await gesture.up();
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(saved, isNotNull);
    expect(saved!.totalStrokes, 1);
    expect(saved!.layers.single.strokes.first.points.length, greaterThan(2));
  });

  testWidgets('autosave waits until the active stroke ends', (tester) async {
    await setViewport(tester, const Size(1200, 800));
    SketchDocument? saved;

    await tester.pumpWidget(
      MaterialApp(
        home: DrawingPage(
          project: _document(),
          onChanged: (document) async => saved = document,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final first = await tester.startGesture(
      const Offset(400, 300),
      pointer: 1,
      kind: PointerDeviceKind.touch,
    );
    await first.moveTo(const Offset(450, 330));
    await first.up();
    await tester.pump();

    // Start a second stroke before the first autosave timer fires and keep the
    // pointer down. The timer must defer instead of serializing mid-stroke.
    final second = await tester.startGesture(
      const Offset(480, 340),
      pointer: 2,
      kind: PointerDeviceKind.touch,
    );
    await second.moveTo(const Offset(520, 360));
    await tester.pump(const Duration(milliseconds: 1600));
    expect(saved, isNull);

    await second.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();

    expect(saved, isNotNull);
    expect(saved!.totalStrokes, 2);
  });

  testWidgets('zoom control updates the percentage and fit/reset work', (
    tester,
  ) async {
    await setViewport(tester, const Size(1200, 800));

    await tester.pumpWidget(
      MaterialApp(
        home: DrawingPage(project: _document(), onChanged: (_) async {}),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsOneWidget);

    await tester.tap(find.byTooltip('Увеличить'));
    await tester.pump();
    expect(find.text('125%'), findsOneWidget);

    await tester.tap(find.byTooltip('Сбросить масштаб (100%)'));
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
  });

  testWidgets('two-finger navigation does not create a stray stroke', (
    tester,
  ) async {
    await setViewport(tester, const Size(1200, 800));
    SketchDocument? saved;

    await tester.pumpWidget(
      MaterialApp(
        home: DrawingPage(
          project: _document(),
          onChanged: (document) async => saved = document,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final first = await tester.startGesture(
      const Offset(500, 400),
      pointer: 1,
      kind: PointerDeviceKind.touch,
    );
    final second = await tester.startGesture(
      const Offset(700, 400),
      pointer: 2,
      kind: PointerDeviceKind.touch,
    );
    await first.moveTo(const Offset(440, 400));
    await second.moveTo(const Offset(760, 400));
    await first.up();
    await second.up();
    await tester.pump();

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(saved, isNull);
    expect(find.text('100%'), findsNothing);
  });

  testWidgets('narrow phone layout has no overflow', (tester) async {
    await setViewport(tester, const Size(390, 844));

    await tester.pumpWidget(
      MaterialApp(
        home: DrawingPage(project: _document(), onChanged: (_) async {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Слои'), findsOneWidget);
  });

  testWidgets('very narrow layout still fits the top chrome', (tester) async {
    await setViewport(tester, const Size(320, 640));

    await tester.pumpWidget(
      MaterialApp(
        home: DrawingPage(project: _document(), onChanged: (_) async {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
