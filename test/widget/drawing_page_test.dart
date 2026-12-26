import 'package:sketch/fluent_icons.dart';
import 'package:sketch/src/ui/panels/blend_mode_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/ui/drawing_page.dart';
import 'package:sketch/src/ui/panels/canvas_panel.dart';
import 'package:sketch/src/ui/panels/fill_panel.dart';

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

  for (final size in const [Size(1200, 800), Size(380, 780)]) {
    testWidgets('fill tool fills on tap at ${size.width}', (tester) async {
      await setViewport(tester, size);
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

      final button = find.byIcon(FluentIcons.color_fill_24_regular);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(FillPanelBody), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // The fill runs in an isolate, which needs real time.
      await tester.runAsync(() async {
        await tester.tapAt(size.center(Offset.zero));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump(const Duration(milliseconds: 100));
      expect(saved?.rasterItems, hasLength(1));

      await tester.tap(find.byIcon(FluentIcons.more_horizontal_24_regular));
      await tester.pumpAndSettle();
      expect(find.byIcon(FluentIcons.image_24_regular), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in const [Size(1200, 800), Size(380, 780)]) {
    testWidgets('selection gestures at ${size.width}', (tester) async {
      await setViewport(tester, size);
      SketchDocument? saved;
      final blank = _document();
      final line = Stroke.fromBrush(
        id: 'line',
        brush: BrushSpec.defaults(EditorTool.ink),
        seed: 1,
        points: const [
          StrokePoint(position: Offset(300, 300), pressure: 1, tilt: 0),
          StrokePoint(position: Offset(500, 300), pressure: 1, tilt: 0),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DrawingPage(
            project: blank.withLayer(
              blank.layers.single.copyWith(strokes: [line]),
            ),
            onChanged: (document) async => saved = document,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tool = find.byIcon(FluentIcons.select_object_24_regular);
      await tester.ensureVisible(tool);
      await tester.pumpAndSettle();
      await tester.tap(tool);
      await tester.pumpAndSettle();
      // Dismiss the first-run hint, which covers the bar on a phone.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(FluentIcons.select_all_on_24_regular));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // The line lies on the centre of the canvas and of the view.
      final center = size.center(Offset.zero);
      Future<void> drag({bool pinch = false}) async {
        final finger = await tester.startGesture(center, pointer: 1);
        await finger.moveBy(const Offset(20, 20));
        await finger.moveBy(const Offset(20, 20));
        if (pinch) {
          final other = await tester.startGesture(
            center + const Offset(60, -60),
            pointer: 2,
          );
          await other.moveBy(const Offset(30, -30));
          await finger.moveBy(const Offset(10, 10));
          await other.up();
        }
        await finger.up();
        await tester.pump();
      }

      // Two fingers move the view, not the selection.
      await drag(pinch: true);
      expect(find.byIcon(FluentIcons.checkmark_24_regular), findsNothing);
      final deselect = find.byIcon(FluentIcons.select_all_off_24_regular);
      await tester.ensureVisible(deselect);
      await tester.pumpAndSettle();
      await tester.tap(deselect);
      await tester.pumpAndSettle();
      expect(saved, isNull, reason: 'nothing was edited');
    });

    testWidgets('transform applies and cancels at ${size.width}', (
      tester,
    ) async {
      await setViewport(tester, size);
      SketchDocument? saved;
      final blank = _document();
      final line = Stroke.fromBrush(
        id: 'line',
        brush: BrushSpec.defaults(EditorTool.ink),
        seed: 1,
        points: const [
          StrokePoint(position: Offset(300, 300), pressure: 1, tilt: 0),
          StrokePoint(position: Offset(500, 300), pressure: 1, tilt: 0),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DrawingPage(
            project: blank.withLayer(
              blank.layers.single.copyWith(strokes: [line]),
            ),
            onChanged: (document) async => saved = document,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final tool = find.byIcon(FluentIcons.select_object_24_regular);
      await tester.ensureVisible(tool);
      await tester.pumpAndSettle();
      await tester.tap(tool);
      await tester.pumpAndSettle();
      // Dismiss the first-run hint, which covers the bar on a phone.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(FluentIcons.select_all_on_24_regular));
      await tester.pumpAndSettle();

      final center = size.center(Offset.zero);
      Future<void> drag() async {
        final finger = await tester.startGesture(center);
        await finger.moveBy(const Offset(20, 20));
        await finger.moveBy(const Offset(20, 20));
        await finger.up();
        await tester.pumpAndSettle();
      }

      await drag();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byIcon(FluentIcons.checkmark_24_regular), findsNothing);

      await drag();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump(const Duration(milliseconds: 100));
      final moved = saved!.layers.single.strokes.single.points.first.position;
      expect(moved.dx, greaterThan(310));
      expect(moved.dy, greaterThan(310));
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in const [Size(1200, 800), Size(380, 780)]) {
    testWidgets('canvas menu rotates and crops at ${size.width}', (
      tester,
    ) async {
      await setViewport(tester, size);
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
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      Future<void> choose(IconData icon) async {
        await tester.tap(find.byIcon(FluentIcons.more_horizontal_24_regular));
        await tester.pumpAndSettle();
        final entry = find.byIcon(FluentIcons.document_24_regular).first;
        await tester.ensureVisible(find.text('Холст'));
        await tester.pumpAndSettle();
        expect(entry, findsOneWidget);
        await tester.tap(find.text('Холст'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byIcon(icon));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(icon));
        await tester.pumpAndSettle();
      }

      await choose(FluentIcons.arrow_rotate_clockwise_24_regular);
      await choose(FluentIcons.crop_24_regular);
      expect(find.byType(CropBar), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await choose(FluentIcons.resize_24_regular);
      await tester.enterText(find.byType(TextField).first, '9000');
      await tester.pump();
      expect(find.textContaining('4096'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '500');
      await tester.pump();
      await tester.tap(find.byType(FilledButton));
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump(const Duration(milliseconds: 100));
      expect((saved!.width, saved!.height), (500, 800));
      expect(tester.takeException(), isNull);
    });
  }

  for (final size in const [Size(1200, 800), Size(380, 780), Size(740, 360)]) {
    testWidgets('layer blend, alpha lock and merge at ${size.width}', (
      tester,
    ) async {
      await setViewport(tester, size);
      SketchDocument? saved;
      final blank = _document();
      await tester.pumpWidget(
        MaterialApp(
          home: DrawingPage(
            project: blank.withLayers([
              blank.layers.single,
              blank.layers.single.copyWith(id: 'top', name: 'Top'),
            ], active: 'top'),
            onChanged: (document) async => saved = document,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Dismiss the first-run hint, which covers the bar on a phone.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      final layers = find.byIcon(FluentIcons.layer_24_regular).first;
      await tester.ensureVisible(layers);
      await tester.pumpAndSettle();
      await tester.tap(layers);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final mode = find.byType(BlendModeButton);
      await tester.ensureVisible(mode);
      await tester.pumpAndSettle();
      await tester.tap(mode);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Умножение').last);
      await tester.pumpAndSettle();

      final lock = find.widgetWithText(FilterChip, 'α');
      await tester.ensureVisible(lock);
      await tester.pumpAndSettle();
      await tester.tap(lock);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(saved?.activeLayer?.blendMode, LayerBlendMode.multiply);
      expect(saved?.activeLayer?.alphaLock, isTrue);

      await tester.tap(find.byTooltip('Объединить видимые'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Объединить видимые').last);
      // Flattening renders and runs an isolate: real time and test frames
      // have to alternate.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(saved?.layers, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }
}
