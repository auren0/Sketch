import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/shape_geometry.dart';
import 'package:sketch/src/editor/symmetry.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';

const _size = ui.Size(800, 600);

List<ui.Offset> _copies(SymmetrySettings settings, ui.Offset point) => [
  for (final t in settings.transforms(_size)) t.apply(point),
];

void _expectPoints(List<ui.Offset> actual, List<ui.Offset> expected) {
  expect(actual.length, expected.length);
  for (var i = 0; i < actual.length; i++) {
    expect((actual[i] - expected[i]).distance, lessThan(1e-6), reason: '#$i');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const point = ui.Offset(100, 50);

  test('mirror and quad geometry', () {
    _expectPoints(_copies(const SymmetrySettings(), point), []);
    _expectPoints(
      _copies(const SymmetrySettings(mode: SymmetryMode.vertical), point),
      const [ui.Offset(700, 50)],
    );
    _expectPoints(
      _copies(const SymmetrySettings(mode: SymmetryMode.horizontal), point),
      const [ui.Offset(100, 550)],
    );
    _expectPoints(
      _copies(const SymmetrySettings(mode: SymmetryMode.quad), point),
      const [ui.Offset(700, 50), ui.Offset(100, 550), ui.Offset(700, 550)],
    );
  });

  test('radial geometry, mirror and the copy limit', () {
    const settings = SymmetrySettings(
      mode: SymmetryMode.radial,
      segments: 4,
      center: ui.Offset(200, 200),
    );
    const from = ui.Offset(210, 200);
    _expectPoints(_copies(settings, from), const [
      ui.Offset(200, 210),
      ui.Offset(190, 200),
      ui.Offset(200, 190),
    ]);
    final mirrored = _copies(settings.copyWith(mirror: true), from);
    expect(mirrored.length, 7);
    expect(
      (mirrored.first - const ui.Offset(190, 200)).distance,
      lessThan(1e-6),
    );
    for (final p in mirrored) {
      expect((p - const ui.Offset(200, 200)).distance, closeTo(10, 1e-6));
    }
    for (var segments = 2; segments <= 12; segments++) {
      for (final mirror in [false, true]) {
        final count =
            settings
                .copyWith(segments: segments, mirror: mirror)
                .transforms(_size)
                .length +
            1;
        expect(count, lessThanOrEqualTo(SymmetrySettings.maxCopies));
      }
    }
  });

  test('settings survive encoding and default to off', () {
    expect(SymmetrySettings.decode(null).mode, SymmetryMode.off);
    expect(SymmetrySettings.decode('broken').mode, SymmetryMode.off);
    const settings = SymmetrySettings(
      mode: SymmetryMode.radial,
      segments: 9,
      mirror: true,
      center: ui.Offset(12.5, 40),
    );
    expect(SymmetrySettings.decode(settings.encode()), settings);
    expect(settings.resetCenter().centerFor(_size), const ui.Offset(400, 300));
  });

  group('drawing', () {
    late DrawingController controller;

    setUp(() {
      controller = DrawingController(
        document: SketchDocument.blank(name: 'T', width: 800, height: 600),
      );
      controller.setViewSize(_size);
    });

    tearDown(() => controller.dispose());

    void draw({double pressure = 0.5}) {
      controller.beginStroke(const ui.Offset(100, 50), pressure: pressure);
      controller.extendStroke(const ui.Offset(150, 90), pressure: pressure);
      controller.endStroke(documentPoint: const ui.Offset(180, 100));
    }

    test('copies are ordinary strokes in one undo step', () {
      controller.setSymmetry(const SymmetrySettings(mode: SymmetryMode.quad));
      draw();
      final strokes = controller.document.layers.single.strokes;
      expect(strokes.length, 4);
      expect(strokes.map((s) => s.id).toSet().length, 4);
      final original = strokes.first;
      for (final copy in strokes.skip(1)) {
        expect(copy.points.length, original.points.length);
        expect(copy.seed, original.seed);
        expect(copy.opacity, original.opacity);
        for (var i = 0; i < copy.points.length; i++) {
          expect(copy.points[i].pressure, original.points[i].pressure);
        }
        expect(copy.toJson().keys, original.toJson().keys);
      }
      controller.undo();
      expect(controller.document.totalStrokes, 0);
      expect(controller.canUndo, isFalse);
    });

    test('axis stays in document coordinates when the view is rotated', () {
      controller.setSymmetry(
        const SymmetrySettings(mode: SymmetryMode.vertical),
      );
      controller.rotateAt(const ui.Offset(400, 300), math.pi / 3);
      controller.zoomAt(const ui.Offset(100, 100), 2);
      draw();
      final strokes = controller.document.layers.single.strokes;
      expect(strokes.last.points.first.position, const ui.Offset(700, 50));
    });

    test('eraser, shapes and alpha lock', () {
      controller.setSymmetry(
        const SymmetrySettings(mode: SymmetryMode.horizontal),
      );
      controller.toggleAlphaLock(controller.activeLayer!.id);
      draw();
      var strokes = controller.document.layers.single.strokes;
      expect(strokes.map((s) => s.atop), [true, true]);

      controller.setTool(EditorTool.eraser);
      draw();
      strokes = controller.document.layers.single.strokes;
      expect(strokes.skip(2).map((s) => s.isEraser), [true, true]);

      controller.setSnapping(false);
      controller.setShapeKind(ShapeKind.line);
      draw();
      strokes = controller.document.layers.single.strokes;
      expect(strokes.length, 6);
      expect(strokes.last.points.first.position, const ui.Offset(100, 550));
    });

    test('long airbrush strokes are chunked per copy and committed', () {
      controller.setSymmetry(
        const SymmetrySettings(mode: SymmetryMode.radial, segments: 12),
      );
      controller.setTool(EditorTool.airbrush);
      controller.beginStroke(const ui.Offset(10, 10));
      for (var i = 1; i <= 300; i++) {
        controller.extendStroke(ui.Offset(10 + i * 2, 10 + (i % 7) * 3));
      }
      expect(controller.activeChunkCount, lessThan(4));
      final recorder = ui.PictureRecorder();
      controller.paintActiveStroke(ui.Canvas(recorder));
      recorder.endRecording().dispose();
      controller.endStroke();
      expect(controller.document.totalStrokes, 12);
    });
  });
}
