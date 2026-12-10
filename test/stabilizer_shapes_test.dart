import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart'
    show MaterialApp, Builder, TextButton, TextField;
import 'package:flutter/widgets.dart' show Text;
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/shape_geometry.dart';
import 'package:sketch/src/editor/stroke_input.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/color_palette.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/ui/color_picker_dialog.dart';

DrawingController _controller() => DrawingController(
  document: SketchDocument.blank(name: 'test', width: 400, height: 400),
);

void main() {
  test('lazy rope ignores jitter and trails by its radius', () {
    final rope = StrokeStabilizer(radius: 10, start: Offset.zero);
    expect(rope.follow(const Offset(6, 6)), Offset.zero);
    expect(rope.follow(const Offset(30, 0)), const Offset(20, 0));
  });

  test('stabilized stroke ends at the last pointer position', () {
    for (final pointerUp in [const Offset(200, 100), null]) {
      final controller = _controller()..setStabilization(100);
      controller.beginStroke(const Offset(100, 100));
      controller.extendStroke(const Offset(200, 100));
      controller.endStroke(documentPoint: pointerUp);
      final points = controller.document.layers.first.strokes.single.points;
      expect(points.last.position, const Offset(200, 100));
      controller.dispose();
    }
  });

  test('zero stabilization and the eraser follow the pointer', () {
    for (final tool in [EditorTool.ink, EditorTool.eraser]) {
      final controller = _controller()..setTool(tool);
      if (tool == EditorTool.eraser) controller.setStabilization(100);
      controller.beginStroke(const Offset(100, 100));
      controller.extendStroke(const Offset(110, 100));
      expect(controller.activeStrokePointCount, greaterThan(1));
      controller.endStroke();
      expect(
        controller.document.layers.first.strokes.single.points.last.position,
        const Offset(110, 100),
      );
      controller.dispose();
    }
  });

  test('stabilization, shapes and 20 recent colors persist', () {
    var state = BrushState.defaults().copyWith(
      stabilization: 40,
      shapes: const ShapeSettings(
        width: 9,
        fill: true,
        fillColor: Color(0xFF00FF00),
      ),
    );
    for (var i = 0; i < 30; i++) {
      state = state.withRecentColor(Color(0xFF000000 | i));
    }
    final loaded = BrushState.fromJson(
      jsonDecode(jsonEncode(state.toJson())) as Map<String, dynamic>,
    );
    expect(loaded.stabilization, 40);
    expect(loaded.shapes.width, 9);
    expect(loaded.shapes.fillColor, const Color(0xFF00FF00));
    expect(loaded.recentColors, hasLength(BrushState.maxRecentColors));
    expect(BrushState.fromJson(const {}).stabilization, 0);
  });

  test('constraints give squares and 45 degree lines', () {
    expect(
      ShapeGeometry.constrain(
        ShapeKind.rectangle,
        Offset.zero,
        const Offset(-30, 10),
      ),
      const Offset(-30, 30),
    );
    final line = ShapeGeometry.constrain(
      ShapeKind.line,
      Offset.zero,
      const Offset(100, 90),
    );
    expect(line.dx, closeTo(line.dy, 1e-9));
  });

  test('every shape stays inside its drag box; taps create nothing', () {
    const start = Offset(10, 20), end = Offset(110, 80);
    for (final kind in ShapeKind.values) {
      final strokes = ShapeGeometry.strokes(
        kind: kind,
        start: start,
        end: end,
        color: const Color(0xFF000000),
        width: 4,
        fillColor: const Color(0xFFFF0000),
      );
      expect(strokes, hasLength(kind == ShapeKind.line ? 1 : 2));
      for (final stroke in strokes) {
        for (final point in stroke.points) {
          expect(
            Rect.fromPoints(start, end).inflate(0.01).contains(point.position),
            isTrue,
            reason: '$kind ${point.position}',
          );
        }
      }
      expect(
        ShapeGeometry.strokes(
          kind: kind,
          start: start,
          end: start,
          color: const Color(0xFF000000),
          width: 4,
        ),
        isEmpty,
      );
    }
  });

  test('filled shape is one undo step and survives serialization', () {
    final controller = _controller()
      ..setShapeKind(ShapeKind.rectangle)
      ..setShapeSettings(const ShapeSettings(fill: true));
    controller.beginStroke(const Offset(50, 50));
    controller.extendStroke(const Offset(150, 120));
    expect(controller.isDrawing, isTrue);
    controller.endStroke(documentPoint: const Offset(150, 120));

    final strokes = controller.document.layers.first.strokes;
    expect(strokes, hasLength(2));
    final restored = Stroke.fromJson(strokes.last.toJson());
    expect(restored.tool, EditorTool.marker);
    expect(restored.points, hasLength(strokes.last.points.length));

    controller.undo();
    expect(controller.document.layers.first.strokes, isEmpty);
    controller.redo();
    expect(controller.document.layers.first.strokes, hasLength(2));

    controller.setTool(EditorTool.eyedropper);
    controller.setColor(const Color(0xFF123456));
    expect(controller.shapeKind, ShapeKind.rectangle);
    controller.setTool(EditorTool.ink);
    expect(controller.shapeKind, isNull);
    controller.dispose();
  });

  testWidgets('a palette can be created and renamed in the picker', (
    tester,
  ) async {
    var palettes = ColorPaletteState.defaults();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showColorPicker(
              context,
              current: const Color(0xFF112233),
              recentColors: const [],
              paletteState: palettes,
              onPaletteChanged: (next) => palettes = next,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    for (final (tooltip, name) in [
      ('Новая палитра', 'Mine'),
      ('Переименовать палитру', 'Ours'),
    ]) {
      await tester.ensureVisible(find.byTooltip(tooltip));
      await tester.tap(find.byTooltip(tooltip));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, name);
      await tester.tap(find.text('Применить').last);
      await tester.pumpAndSettle();
      expect(palettes.customPalettes.single.name, name);
    }
  });
}
