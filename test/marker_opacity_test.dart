import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

SketchDocument _singleStrokeDocument(
  BrushSpec brush, {
  double layerOpacity = 1,
}) {
  final stroke = Stroke.fromBrush(
    id: 'stroke',
    brush: brush,
    seed: 1,
    points: const [
      StrokePoint(position: ui.Offset(10, 50), pressure: 1, tilt: 0),
      StrokePoint(position: ui.Offset(90, 50), pressure: 1, tilt: 0),
    ],
  );
  final layer = SketchLayer(
    id: 'layer',
    name: 'Layer',
    visible: true,
    locked: false,
    opacity: layerOpacity,
    strokes: [stroke],
  );
  return SketchDocument(
    id: 'doc',
    name: 'Opacity test',
    width: 100,
    height: 100,
    background: CanvasBackground.transparentBackground,
    layers: [layer],
    activeLayerId: layer.id,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}

SketchDocument _markerDocument({double layerOpacity = 1}) {
  return _singleStrokeDocument(
    BrushSpec.defaults(EditorTool.marker).copyWith(
      size: 20,
      opacity: 0.6,
      hardness: 0.4,
      color: const ui.Color(0xFF000000),
    ),
    layerOpacity: layerOpacity,
  );
}

Future<ByteData> _renderDocument(SketchDocument document) async {
  final image = await DocumentRenderer.renderToImage(
    document,
    includeBackground: false,
  );
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  } finally {
    image.dispose();
  }
}

int _alphaAt(ByteData data, int x, int y, int width) {
  return data.getUint8((y * width + x) * 4 + 3);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('soft marker keeps requested opacity in the centre', () async {
    final data = await _renderDocument(_markerDocument());
    final centre = _alphaAt(data, 50, 50, 100);
    final fringe = _alphaAt(data, 50, 62, 100);

    expect(centre, closeTo(153, 3));
    expect(fringe, greaterThan(0));
    expect(fringe, lessThan(centre));
  });

  test('marker layer opacity multiplies stroke opacity', () async {
    final data = await _renderDocument(_markerDocument(layerOpacity: 0.5));
    final centre = _alphaAt(data, 50, 50, 100);

    expect(centre, closeTo(77, 3));
  });

  test('hard marker edge and soft marker halo reach a smooth fringe', () async {
    final hard = await _renderDocument(
      _singleStrokeDocument(
        BrushSpec.defaults(EditorTool.marker).copyWith(
          size: 20,
          opacity: 0.6,
          hardness: 1,
          color: const ui.Color(0xFF000000),
        ),
      ),
    );
    final soft = await _renderDocument(_markerDocument());

    // The soft brush adds an outer fringe without changing centre opacity.
    expect(_alphaAt(hard, 50, 62, 100), 0);
    expect(_alphaAt(soft, 50, 62, 100), greaterThan(0));
    expect(_alphaAt(hard, 50, 50, 100), closeTo(153, 3));
    expect(_alphaAt(soft, 50, 50, 100), closeTo(153, 3));
  });

  test('highlighter keeps its direct paint opacity', () async {
    final data = await _renderDocument(
      _singleStrokeDocument(
        BrushSpec.defaults(
          EditorTool.highlighter,
        ).copyWith(size: 20, opacity: 0.32, color: const ui.Color(0xFFFFCC00)),
      ),
    );
    expect(_alphaAt(data, 50, 50, 100), closeTo(82, 3));
  });

  test('grouped ink opacity still composites at the requested alpha', () async {
    final data = await _renderDocument(
      _singleStrokeDocument(
        BrushSpec.defaults(EditorTool.ink).copyWith(
          size: 20,
          opacity: 0.5,
          hardness: 1,
          color: const ui.Color(0xFF000000),
        ),
      ),
    );
    expect(_alphaAt(data, 50, 50, 100), closeTo(128, 3));
  });

  test('cache-backed marker through layer saveLayer preserves alpha', () async {
    final controller = DrawingController(
      document: _markerDocument(layerOpacity: 0.5),
    );
    final document = controller.document;
    final layer = document.layers.single;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.saveLayer(
      document.bounds,
      ui.Paint()..color = ui.Color.fromRGBO(255, 255, 255, 0.5),
    );
    controller.paintLayerContent(canvas, layer);
    canvas.restore();
    final picture = recorder.endRecording();
    final image = await picture.toImage(100, 100);
    picture.dispose();
    controller.dispose();

    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final centre = _alphaAt(data!, 50, 50, 100);
      expect(centre, closeTo(77, 3));
    } finally {
      image.dispose();
    }
  });
}
