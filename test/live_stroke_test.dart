import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/live_stroke.dart';
import 'package:sketch/src/editor/symmetry.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/stroke_renderer.dart';

const _size = ui.Size(700, 560);

Future<Uint8List> _render(
  DrawingController controller,
  void Function(ui.Canvas canvas) draw,
) async {
  final view = controller.viewport;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(const ui.Color(0xFF80C0A0), ui.BlendMode.src)
    ..translate(view.origin.dx, view.origin.dy)
    ..scale(view.scale)
    ..clipRect(controller.document.bounds)
    ..saveLayer(null, ui.Paint());
  draw(canvas);
  canvas.restore();
  final image = await recorder.endRecording().toImage(
    _size.width.round(),
    _size.height.round(),
  );
  final data = await image.toByteData();
  image.dispose();
  return data!.buffer.asUint8List();
}

DrawingController _controller(EditorTool tool, double zoom) {
  final controller = DrawingController(
    document: SketchDocument.blank(name: 'Live', width: 600, height: 500),
  )..setViewSize(_size);
  addTearDown(controller.dispose);
  controller
    ..zoomAt(_size.center(ui.Offset.zero), zoom / controller.viewport.scale)
    ..setTool(tool)
    ..setStabilization(0);
  return controller;
}

/// Zigzags with sharp turns, varying pressure and tilt.
void _scribble(DrawingController controller, int moves, {int from = 0}) {
  ui.Offset at(int i) => ui.Offset(
    300 + 190 * math.sin(i * 0.31),
    60 + i * 380 / 200 % 380 + 12 * math.cos(i * 0.9),
  );
  for (var i = from; i < from + moves; i++) {
    final pressure = 0.55 + 0.4 * math.sin(i * 0.2);
    i == 0
        ? controller.beginStroke(at(0), pressure: pressure, tilt: 0.3)
        : controller.extendStroke(at(i), pressure: pressure, tilt: 0.3);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final tool in [
    EditorTool.pencil,
    EditorTool.ink,
    EditorTool.marker,
    EditorTool.highlighter,
    EditorTool.pixel,
    EditorTool.eraser,
  ]) {
    test('a long live ${tool.name} stroke looks like the finished one', () async {
      for (final zoom in [1.0, 2.5]) {
        final controller = _controller(tool, zoom);
        // Drawn on frame by frame, as the finished part is added in between.
        for (var frame = 0; frame < 50; frame++) {
          _scribble(controller, 4, from: frame * 4);
          await _render(controller, controller.paintActiveStroke);
        }
        void backdrop(ui.Canvas canvas) {
          if (tool == EditorTool.eraser) {
            canvas.drawColor(const ui.Color(0xFF3050C0), ui.BlendMode.src);
          }
        }

        final live = await _render(controller, (canvas) {
          backdrop(canvas);
          controller.paintActiveStroke(canvas);
        });
        controller.endStroke();
        final stroke = controller.document.layers.single.strokes.single;
        expect(stroke.points.length, greaterThan(600));
        final whole = await _render(controller, (canvas) {
          backdrop(canvas);
          StrokeRenderer.paint(canvas, stroke);
        });

        var differing = 0;
        var worst = 0;
        for (var i = 0; i < live.length; i++) {
          final d = (live[i] - whole[i]).abs();
          worst = math.max(worst, d);
          if (d > 8) differing++;
        }
        // ignore: avoid_print
        print('${tool.name} zoom $zoom: worst $worst, over 8: $differing');
        expect(differing, lessThan(live.length * 0.005));
        expect(worst, lessThan(80));
      }
    });
  }

  test('only the end of a long stroke is redrawn', () {
    final brush = BrushSpec.defaults(EditorTool.ink);
    final points = <StrokePoint>[];
    final live = LiveStroke(brush: brush, seed: 1, lanes: [points]);
    addTearDown(live.dispose);
    var bytes = 0;
    for (var frame = 0; frame < 400; frame++) {
      for (var i = 0; i < 40; i++) {
        final n = points.length;
        points.add(
          StrokePoint(
            position: ui.Offset(300 + 200 * math.sin(n * 0.01), 250 + n % 7),
            pressure: 0.7,
            tilt: 0,
          ),
        );
      }
      final recorder = ui.PictureRecorder();
      live.paint(
        ui.Canvas(recorder),
        scale: 1,
        rotation: 0,
        dpr: 1,
        origin: ui.Offset.zero,
        viewSize: _size,
        docBounds: ui.Offset.zero & _size,
      );
      recorder.endRecording().dispose();
      expect(points.length - live.finishedCount, lessThanOrEqualTo(256 + 40));
      if (frame == 100) bytes = live.bytes;
    }
    expect(points, hasLength(16000));
    expect(live.bytes, bytes, reason: 'memory does not grow with the length');
  });

  test('moving the view keeps the whole live stroke', () async {
    final controller = _controller(EditorTool.ink, 1);
    _scribble(controller, 120);
    await _render(controller, controller.paintActiveStroke);
    controller
      ..panBy(const ui.Offset(23.5, -11))
      ..zoomAt(_size.center(ui.Offset.zero), 1.3);
    final live = await _render(controller, controller.paintActiveStroke);
    controller.endStroke();
    final stroke = controller.document.layers.single.strokes.single;
    final whole = await _render(
      controller,
      (canvas) => StrokeRenderer.paint(canvas, stroke),
    );
    var differing = 0;
    for (var i = 0; i < live.length; i++) {
      if ((live[i] - whole[i]).abs() > 8) differing++;
    }
    expect(differing, lessThan(live.length * 0.005));
  });

  test('live symmetry copies are drawn completely', () async {
    final controller = _controller(EditorTool.marker, 1)
      ..setSymmetry(const SymmetrySettings(mode: SymmetryMode.radial));
    _scribble(controller, 80);
    final live = await _render(controller, controller.paintActiveStroke);
    controller.endStroke();
    final strokes = controller.document.layers.single.strokes;
    expect(strokes.length, greaterThan(4));
    final whole = await _render(controller, (canvas) {
      for (final stroke in strokes) {
        StrokeRenderer.paint(canvas, stroke);
      }
    });
    // Copies may share tiles, so only what is covered at all is compared.
    var missing = 0;
    for (var i = 0; i < live.length; i += 4) {
      final covered = (whole[i] - 0x80).abs() > 60;
      if (covered && (live[i] - 0x80).abs() < 20) missing++;
    }
    expect(missing, 0);
  });
}
