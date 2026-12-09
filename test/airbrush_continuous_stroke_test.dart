import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';

class _CountingCanvas extends Fake implements ui.Canvas {
  int circleCount = 0;
  final List<ui.Offset> drawnCenters = [];

  @override
  void drawCircle(ui.Offset c, double radius, ui.Paint paint) {
    circleCount++;
    drawnCenters.add(c);
  }

  @override
  void save() {}

  @override
  void restore() {}

  @override
  void saveLayer(ui.Rect? bounds, ui.Paint paint) {}

  @override
  void clipRect(
    ui.Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) {}

  int pictureCount = 0;
  int imageRectCount = 0;

  @override
  void drawPicture(ui.Picture picture) {
    pictureCount++;
  }

  @override
  void drawImageRect(ui.Image image, ui.Rect src, ui.Rect dst, ui.Paint paint) {
    imageRectCount++;
  }
}

void main() {
  test('Airbrush continuously paints during long back-and-forth stroke', () {
    final doc = SketchDocument.blank(
      name: 'Airbrush test',
      width: 2000,
      height: 2000,
    );
    final controller = DrawingController(document: doc);
    controller.setTool(EditorTool.airbrush);

    // Start stroke at left side
    controller.beginStroke(const ui.Offset(100, 100));

    // Move back and forth across 800px for 500 steps, ending at x = 900
    for (var i = 0; i <= 500; i++) {
      final x = 100.0 + (i % 2 == 0 ? 800.0 : 0.0);
      controller.extendStroke(ui.Offset(x, 100));
    }

    expect(controller.isDrawing, isTrue);

    final countingCanvas = _CountingCanvas();
    final stopwatch = Stopwatch()..start();
    controller.paintActiveStroke(countingCanvas);
    stopwatch.stop();

    // Verification of continuous rendering with chunk compaction:
    expect(controller.activeChunkCount, lessThan(16));
    expect(countingCanvas.imageRectCount, equals(1));
    expect(countingCanvas.pictureCount, equals(controller.activeChunkCount));
    expect(countingCanvas.circleCount, greaterThan(0));

    // Frame paint time must stay well within frame budget even after 500 massive steps:
    expect(stopwatch.elapsedMilliseconds, lessThan(10));

    final lastDrawn = countingCanvas.drawnCenters.isNotEmpty
        ? countingCanvas.drawnCenters.last
        : ui.Offset.zero;
    // The last point of the gesture was at (900, 100). The painted dots MUST reach near 900:
    expect(lastDrawn.dx, greaterThan(800.0));
    expect(countingCanvas.drawnCenters.any((p) => p.dx > 850.0), isTrue);

    // End stroke properly
    controller.endStroke();
    expect(controller.isDrawing, isFalse);
    expect(controller.activeChunkCount, equals(0));
    expect(controller.document.activeLayer!.strokes.length, equals(1));
  });

  test(
    'Airbrush stationary spray continuously accumulates paint at fixed spot',
    () {
      final doc = SketchDocument.blank(
        name: 'Airbrush stationary test',
        width: 2000,
        height: 2000,
      );
      final controller = DrawingController(document: doc);
      controller.setTool(EditorTool.airbrush);

      final center = const ui.Offset(400, 400);
      controller.beginStroke(center);

      // Simulate 120 stationary pulses (e.g. holding pointer stationary for ~4 seconds at 30Hz)
      for (var i = 0; i < 120; i++) {
        controller.pulseStationarySpray(center, pressure: 0.8);
      }

      expect(controller.activeStrokePointCount, greaterThan(100));
      expect(controller.activeChunkCount, greaterThan(2));

      final countingCanvas = _CountingCanvas();
      controller.paintActiveStroke(countingCanvas);

      expect(countingCanvas.pictureCount, greaterThan(0));
      expect(countingCanvas.circleCount, greaterThan(0));

      for (final point in countingCanvas.drawnCenters) {
        expect((point - center).distance, lessThan(80.0));
      }

      controller.endStroke();
      expect(controller.isDrawing, isFalse);
      expect(controller.document.activeLayer!.strokes.length, equals(1));
    },
  );
}
