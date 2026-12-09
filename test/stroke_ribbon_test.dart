import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';
import 'package:sketch/src/rendering/stroke_renderer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ribbon preserves pressure-dependent width', () async {
    final stroke = Stroke.fromBrush(
      id: 'pressure',
      brush: BrushSpec.defaults(EditorTool.ink).copyWith(
        size: 24,
        opacity: 1,
        hardness: 1,
        color: const ui.Color(0xFF000000),
      ),
      seed: 1,
      points: const [
        StrokePoint(position: ui.Offset(10, 50), pressure: 0.1, tilt: 0),
        StrokePoint(position: ui.Offset(90, 50), pressure: 1.0, tilt: 0),
      ],
    );
    final layer = SketchLayer(
      id: 'layer',
      name: 'Layer',
      visible: true,
      locked: false,
      opacity: 1,
      strokes: [stroke],
    );
    final document = SketchDocument(
      id: 'doc',
      name: 'Ribbon',
      width: 100,
      height: 100,
      background: CanvasBackground.transparentBackground,
      layers: [layer],
      activeLayerId: layer.id,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );

    final image = await DocumentRenderer.renderToImage(
      document,
      includeBackground: false,
    );
    try {
      final raw = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      int opaquePixels(int x) {
        var count = 0;
        for (var y = 0; y < image.height; y++) {
          if (raw.getUint8((y * image.width + x) * 4 + 3) > 10) count++;
        }
        return count;
      }

      final startWidth = opaquePixels(18);
      final endWidth = opaquePixels(82);
      expect(endWidth, greaterThan(startWidth + 4));
      expect(startWidth, greaterThan(0));
    } finally {
      image.dispose();
    }
  });

  test('variable-width stroke stays continuous without pinch or spikes on 180-degree reversals', () async {
    Future<ui.Image> renderPoints(List<StrokePoint> pts, EditorTool tool) {
      final stroke = Stroke.fromBrush(
        id: 'rev',
        brush: BrushSpec.defaults(tool).copyWith(
          size: 16,
          opacity: 1,
          hardness: 1,
          pressureEnabled: false,
          color: const ui.Color(0xFF000000),
        ),
        seed: 7,
        points: pts,
      );
      final doc = SketchDocument(
        id: 'doc',
        name: 'Reversal',
        width: 120,
        height: 120,
        background: CanvasBackground.transparentBackground,
        layers: [
          SketchLayer(
            id: 'l1',
            name: 'L1',
            visible: true,
            locked: false,
            opacity: 1,
            strokes: [stroke],
          ),
        ],
        activeLayerId: 'l1',
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      );
      return DocumentRenderer.renderToImage(doc, includeBackground: false);
    }

    // Horizontal 180-degree back-and-forth reversal at x=90 with duplicate turnaround point.
    final horiz = await renderPoints(const [
      StrokePoint(position: ui.Offset(20, 60), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(60, 60), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(90, 60), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(90, 60), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(60, 60), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(20, 60), pressure: 1, tilt: 0),
    ], EditorTool.pencil);
    try {
      final raw = (await horiz.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      int colThickness(int x) {
        var count = 0;
        for (var y = 0; y < horiz.height; y++) {
          if (raw.getUint8((y * horiz.width + x) * 4 + 3) > 128) count++;
        }
        return count;
      }

      // Near the reversal (x=75, 82, 88), thickness must stay close to full 16px,
      // not pinch to a narrow bowtie gap!
      expect(colThickness(75), greaterThanOrEqualTo(14));
      expect(colThickness(82), greaterThanOrEqualTo(14));
      expect(colThickness(88), greaterThanOrEqualTo(13));
      // Smooth round turnaround cap at (90, 60) -> center pixel must be solid.
      expect(raw.getUint8((60 * horiz.width + 90) * 4 + 3), greaterThan(200));
    } finally {
      horiz.dispose();
    }

    // Vertical 180-degree reversal at y=90: must not produce sideways spikes.
    final vert = await renderPoints(const [
      StrokePoint(position: ui.Offset(60, 20), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(60, 60), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(60, 90), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(60, 60), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(60, 20), pressure: 1, tilt: 0),
    ], EditorTool.ink);
    try {
      final raw = (await vert.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      int rowThickness(int y) {
        var count = 0;
        for (var x = 0; x < vert.width; x++) {
          if (raw.getUint8((y * vert.width + x) * 4 + 3) > 128) count++;
        }
        return count;
      }

      expect(rowThickness(75), greaterThanOrEqualTo(14));
      expect(rowThickness(85), greaterThanOrEqualTo(14));
      expect(rowThickness(90), lessThanOrEqualTo(18)); // No sideways spike!
      expect(raw.getUint8((90 * vert.width + 60) * 4 + 3), greaterThan(200));
    } finally {
      vert.dispose();
    }
  });

  test(
    'live and finalized variable-width strokes produce identical pixels',
    () async {
      final brush = BrushSpec.defaults(EditorTool.pencil).copyWith(
        size: 14,
        opacity: 0.9,
        hardness: 0.7,
        color: const ui.Color(0xFF1A1A1A),
      );
      const pts = [
        StrokePoint(position: ui.Offset(15, 30), pressure: 0.5, tilt: 0),
        StrokePoint(position: ui.Offset(85, 30), pressure: 0.9, tilt: 0),
        StrokePoint(position: ui.Offset(85, 30), pressure: 0.9, tilt: 0),
        StrokePoint(position: ui.Offset(25, 70), pressure: 0.7, tilt: 0),
        StrokePoint(position: ui.Offset(95, 70), pressure: 1.0, tilt: 0),
      ];
      final stroke = Stroke.fromBrush(
        id: 'consistency',
        brush: brush,
        seed: 42,
        points: pts,
      );

      Future<ui.Image> renderUsing(void Function(ui.Canvas) draw) async {
        final recorder = ui.PictureRecorder();
        draw(ui.Canvas(recorder));
        final pic = recorder.endRecording();
        final img = await pic.toImage(120, 100);
        pic.dispose();
        return img;
      }

      final liveImg = await renderUsing(
        (c) => StrokeRenderer.paintLive(c, brush: brush, points: pts, seed: 42),
      );
      final finalImg = await renderUsing(
        (c) => StrokeRenderer.paint(c, stroke),
      );

      try {
        final liveBytes = (await liveImg.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!.buffer.asUint8List();
        final finalBytes = (await finalImg.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!.buffer.asUint8List();
        expect(liveBytes, equals(finalBytes));
      } finally {
        liveImg.dispose();
        finalImg.dispose();
      }
    },
  );

  test(
    'constant-width marker handles duplicate points and rapid zigzag reversals cleanly',
    () async {
      Future<ui.Image> renderMarker(List<StrokePoint> pts) async {
        final stroke = Stroke.fromBrush(
          id: 'marker',
          brush: BrushSpec.defaults(EditorTool.marker).copyWith(
            size: 16,
            opacity: 1,
            hardness: 1,
            color: const ui.Color(0xFF000000),
          ),
          seed: 1,
          points: pts,
        );
        final recorder = ui.PictureRecorder();
        StrokeRenderer.paint(ui.Canvas(recorder), stroke);
        final pic = recorder.endRecording();
        final img = await pic.toImage(120, 120);
        pic.dispose();
        return img;
      }

      // Duplicate-only points must still render a visible dot, not vanish.
      final dupDot = await renderMarker(const [
        StrokePoint(position: ui.Offset(60, 60), pressure: 1, tilt: 0),
        StrokePoint(position: ui.Offset(60, 60), pressure: 1, tilt: 0),
        StrokePoint(position: ui.Offset(60.001, 60.001), pressure: 1, tilt: 0),
      ]);
      try {
        final raw = (await dupDot.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        expect(raw.getUint8((60 * 120 + 60) * 4 + 3), greaterThan(200));
      } finally {
        dupDot.dispose();
      }

      // Rapid zigzag with duplicate turnaround points must remain continuous.
      final zigzag = await renderMarker(const [
        StrokePoint(position: ui.Offset(20, 40), pressure: 1, tilt: 0),
        StrokePoint(position: ui.Offset(95, 40), pressure: 1, tilt: 0),
        StrokePoint(position: ui.Offset(95, 40), pressure: 1, tilt: 0),
        StrokePoint(position: ui.Offset(20, 52), pressure: 1, tilt: 0),
        StrokePoint(position: ui.Offset(95, 64), pressure: 1, tilt: 0),
      ]);
      try {
        final raw = (await zigzag.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        expect(raw.getUint8((40 * 120 + 55) * 4 + 3), greaterThan(200));
        expect(raw.getUint8((40 * 120 + 95) * 4 + 3), greaterThan(200));
        expect(raw.getUint8((52 * 120 + 20) * 4 + 3), greaterThan(200));
      } finally {
        zigzag.dispose();
      }
    },
  );

  test(
    'chunked live airbrush matches finalized stroke across chunk boundaries and opacity',
    () async {
      final doc = SketchDocument.blank(name: 'Air', width: 200, height: 120);
      final controller = DrawingController(document: doc);
      addTearDown(controller.dispose);

      controller.setTool(EditorTool.airbrush);
      controller.setBrushSize(20);
      controller.setBrushOpacity(0.35);
      controller.setBrushSpacing(0.15);
      controller.setBrushSmoothing(0);

      controller.beginStroke(const ui.Offset(20, 60));
      for (var i = 1; i <= 80; i++) {
        controller.extendStroke(ui.Offset(20 + i * 2.0, 60));
      }
      expect(controller.activeChunkCount, greaterThan(0));

      Future<ui.Image> render(void Function(ui.Canvas) draw) async {
        final recorder = ui.PictureRecorder();
        draw(ui.Canvas(recorder));
        final pic = recorder.endRecording();
        final img = await pic.toImage(200, 120);
        pic.dispose();
        return img;
      }

      final liveImg = await render(controller.paintActiveStroke);
      controller.endStroke();
      final finalizedStroke = controller.document.layers.first.strokes.single;
      final finalImg = await render(
        (c) => StrokeRenderer.paint(c, finalizedStroke),
      );

      try {
        final liveBytes = (await liveImg.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!.buffer.asUint8List();
        final finalBytes = (await finalImg.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!.buffer.asUint8List();
        expect(liveBytes, equals(finalBytes));
      } finally {
        liveImg.dispose();
        finalImg.dispose();
      }
    },
  );
}
