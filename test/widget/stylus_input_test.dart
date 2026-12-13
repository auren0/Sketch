import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:sketch/fluent_icons.dart';

import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/ui/drawing_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  SketchDocument? saved;

  Future<void> open(WidgetTester tester) async {
    saved = null;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: DrawingPage(
          project: SketchDocument.blank(name: 'Pen', width: 800, height: 600),
          onChanged: (document) async => saved = document,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  PointerDownEvent down(int pointer, Offset at, PointerDeviceKind kind) =>
      PointerDownEvent(
        pointer: pointer,
        position: at,
        kind: kind,
        pressure: 0.6,
        pressureMin: 0,
        pressureMax: 1,
        tilt: -0.5,
      );

  testWidgets('a resting palm neither draws nor moves the view', (
    tester,
  ) async {
    await open(tester);
    // The hand lands first, then the pen, then more of the hand.
    tester.binding.handlePointerEvent(
      down(1, const Offset(700, 500), PointerDeviceKind.touch),
    );
    tester.binding.handlePointerEvent(
      down(2, const Offset(400, 300), PointerDeviceKind.stylus),
    );
    tester.binding.handlePointerEvent(
      down(3, const Offset(720, 520), PointerDeviceKind.touch),
    );
    for (final (pointer, to, kind) in [
      (1, const Offset(760, 560), PointerDeviceKind.touch),
      (3, const Offset(660, 460), PointerDeviceKind.touch),
      (2, const Offset(500, 340), PointerDeviceKind.stylus),
    ]) {
      tester.binding.handlePointerEvent(
        PointerMoveEvent(
          pointer: pointer,
          position: to,
          kind: kind,
          pressure: 0.6,
          pressureMin: 0,
          pressureMax: 1,
          tilt: -0.5,
        ),
      );
    }
    for (final (pointer, kind) in [
      (2, PointerDeviceKind.stylus),
      (1, PointerDeviceKind.touch),
      (3, PointerDeviceKind.touch),
    ]) {
      tester.binding.handlePointerEvent(
        PointerUpEvent(
          pointer: pointer,
          position: const Offset(500, 340),
          kind: kind,
        ),
      );
    }
    await settle(tester);

    expect(saved!.totalStrokes, 1);
    final points = saved!.layers.single.strokes.single.points;
    // Tilt to the left is still tilt, and lifting does not thin the end.
    expect(points.first.tilt, closeTo(0.5, 0.01));
    expect(points.last.pressure, closeTo(0.6, 0.01));
  });

  testWidgets('with finger drawing off one finger does not draw', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byIcon(FluentIcons.more_horizontal_24_regular));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пальцы рисуют'));
    await tester.pumpAndSettle();

    await tester.timedDragFrom(
      const Offset(400, 300),
      const Offset(150, 0),
      const Duration(milliseconds: 200),
    );
    await settle(tester);

    expect(saved, isNull);
  });
}
