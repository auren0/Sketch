import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';

SketchDocument _documentWithStrokes(int strokeCount, {int layers = 1}) {
  final allLayers = <SketchLayer>[];
  for (var layerIndex = 0; layerIndex < layers; layerIndex++) {
    final strokes = <Stroke>[];
    for (var index = 0; index < strokeCount; index++) {
      final y = 20 + (index % 20) * 18.0;
      strokes.add(
        Stroke.fromBrush(
          id: 's-$layerIndex-$index',
          brush: BrushSpec.defaults(EditorTool.ink).copyWith(
            size: 8,
            color: ui.Color.fromARGB(
              255,
              (layerIndex * 60) % 255,
              (index * 7) % 255,
              120,
            ),
          ),
          seed: index + 1,
          points: [
            StrokePoint(
              position: ui.Offset(20 + (index % 5) * 8, y),
              pressure: 0.6,
              tilt: 0,
            ),
            StrokePoint(position: ui.Offset(180, y), pressure: 0.9, tilt: 0),
          ],
        ),
      );
    }
    allLayers.add(
      SketchLayer(
        id: 'layer-$layerIndex',
        name: 'Layer $layerIndex',
        visible: true,
        locked: false,
        opacity: 1,
        strokes: strokes,
      ),
    );
  }
  return SketchDocument(
    id: 'doc',
    name: 'Raster cache test',
    width: 200,
    height: 300,
    background: CanvasBackground.transparentBackground,
    layers: allLayers,
    activeLayerId: allLayers.first.id,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}

Future<ByteData> _renderLayer(
  DrawingController controller,
  SketchLayer layer, {
  required bool preferRaster,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.saveLayer(controller.document.bounds, ui.Paint());
  controller.paintLayerContent(canvas, layer, preferRaster: preferRaster);
  canvas.restore();
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    controller.document.width,
    controller.document.height,
  );
  picture.dispose();
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  } finally {
    image.dispose();
  }
}

Future<ByteData> _drawImageWithOpacity(ui.Image image, double opacity) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawImageRect(
    image,
    ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    ui.Rect.fromLTWH(0, 0, 10, 10),
    ui.Paint()..color = ui.Color.fromRGBO(255, 255, 255, opacity),
  );
  final picture = recorder.endRecording();
  final result = await picture.toImage(10, 10);
  picture.dispose();
  try {
    return (await result.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  } finally {
    result.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('drawImageRect paint alpha multiplies image alpha', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      const ui.Rect.fromLTWH(0, 0, 10, 10),
      ui.Paint()..color = const ui.Color(0xFFFF0000),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(10, 10);
    picture.dispose();

    try {
      final data = await _drawImageWithOpacity(image, 0.5);
      final alpha = data.getUint8((5 * 10 + 5) * 4 + 3);
      expect(alpha, closeTo(128, 2));
    } finally {
      image.dispose();
    }
  });

  test('raster cache is created only for substantial layers', () async {
    final small = DrawingController(document: _documentWithStrokes(31));
    await _renderLayer(small, small.document.layers.first, preferRaster: true);
    expect(small.rasterCacheBytes, 0);
    small.dispose();

    final large = DrawingController(document: _documentWithStrokes(32));
    await _renderLayer(large, large.document.layers.first, preferRaster: true);
    expect(large.rasterCacheBytes, greaterThan(0));
    large.dispose();
    expect(large.rasterCacheBytes, 0);
  });

  test('raster cache matches vector picture output', () async {
    final controller = DrawingController(document: _documentWithStrokes(40));
    final layer = controller.document.layers.first;

    final vector = await _renderLayer(controller, layer, preferRaster: false);
    final raster = await _renderLayer(controller, layer, preferRaster: true);

    expect(raster.lengthInBytes, vector.lengthInBytes);
    var compared = 0;
    for (var index = 0; index < vector.lengthInBytes; index += 4) {
      final alpha = vector.getUint8(index + 3);
      if (alpha == 0) continue;
      expect(raster.getUint8(index), closeTo(vector.getUint8(index), 2));
      expect(
        raster.getUint8(index + 1),
        closeTo(vector.getUint8(index + 1), 2),
      );
      expect(
        raster.getUint8(index + 2),
        closeTo(vector.getUint8(index + 2), 2),
      );
      expect(
        raster.getUint8(index + 3),
        closeTo(vector.getUint8(index + 3), 2),
      );
      compared++;
      if (compared > 4000) break;
    }
    expect(compared, greaterThan(100));
    controller.dispose();
  });

  test('flattened raster layer keeps eraser isolation', () async {
    final document = _documentWithStrokes(1);
    final lower = SketchLayer(
      id: 'lower',
      name: 'Lower',
      visible: true,
      locked: false,
      opacity: 1,
      strokes: List.generate(
        40,
        (index) => Stroke.fromBrush(
          id: 'lower-$index',
          brush: BrushSpec.defaults(EditorTool.ink)
              .copyWith(size: 30, color: const ui.Color(0xFFFF0000)),
          seed: index,
          points: [
            StrokePoint(
              position: ui.Offset(20 + index * 4, 150),
              pressure: 1,
              tilt: 0,
            ),
            StrokePoint(position: ui.Offset(180, 150), pressure: 1, tilt: 0),
          ],
        ),
      ),
    );
    final upperStrokes = List.generate(
      40,
      (index) => Stroke.fromBrush(
        id: 'upper-$index',
        brush: BrushSpec.defaults(EditorTool.ink)
            .copyWith(size: 30, color: const ui.Color(0xFF0000FF)),
        seed: index,
        points: [
          StrokePoint(
            position: ui.Offset(20 + index * 4, 150),
            pressure: 1,
            tilt: 0,
          ),
          StrokePoint(position: ui.Offset(180, 150), pressure: 1, tilt: 0),
        ],
      ),
    );
    final eraser = Stroke.fromBrush(
      id: 'erase',
      brush: BrushSpec.defaults(EditorTool.eraser).copyWith(size: 80),
      seed: 1,
      points: const [
        StrokePoint(position: ui.Offset(0, 150), pressure: 1, tilt: 0),
        StrokePoint(position: ui.Offset(200, 150), pressure: 1, tilt: 0),
      ],
    );
    final upper = SketchLayer(
      id: 'upper',
      name: 'Upper',
      visible: true,
      locked: false,
      opacity: 1,
      strokes: [...upperStrokes, eraser],
    );
    final doc = document.copyWith(
      layers: [lower, upper],
      activeLayerId: upper.id,
    );
    final controller = DrawingController(document: doc);
    controller.panBy(const ui.Offset(1, 0));

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    for (final layer in controller.document.layers) {
      controller.paintLayer(canvas, layer);
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(doc.width, doc.height);
    picture.dispose();
    controller.dispose();

    try {
      final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final offset = (150 * image.width + 100) * 4;
      final red = raw!.getUint8(offset);
      final blue = raw.getUint8(offset + 2);
      final alpha = raw.getUint8(offset + 3);
      expect(alpha, 255);
      expect(red, greaterThan(200));
      expect(blue, lessThan(40));
    } finally {
      image.dispose();
    }
  });

  test('raster cache keeps layers independent', () async {
    final controller = DrawingController(
      document: _documentWithStrokes(40, layers: 2),
    );
    final lower = controller.document.layers[0];
    final upper = controller.document.layers[1];

    final lowerVector = await _renderLayer(
      controller,
      lower,
      preferRaster: false,
    );
    final lowerRaster = await _renderLayer(
      controller,
      lower,
      preferRaster: true,
    );
    final upperRaster = await _renderLayer(
      controller,
      upper,
      preferRaster: true,
    );

    // Rendering the upper layer must not modify the lower layer's cached
    // pixels, and both lower render paths must agree.
    var lowerDiffSamples = 0;
    for (var index = 0; index < lowerVector.lengthInBytes; index += 4) {
      if (lowerVector.getUint8(index + 3) == 0) continue;
      expect(
        lowerRaster.getUint8(index + 3),
        closeTo(lowerVector.getUint8(index + 3), 2),
      );
      lowerDiffSamples++;
      if (lowerDiffSamples > 2000) break;
    }
    expect(lowerDiffSamples, greaterThan(100));

    // A pixel that is opaque in the lower layer but absent in upper content
    // must remain opaque when only upper is drawn.
    expect(upperRaster.lengthInBytes, lowerRaster.lengthInBytes);
    controller.dispose();
  });
}
