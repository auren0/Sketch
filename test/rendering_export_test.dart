import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/export/document_exporter.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

SketchDocument _transparentDocument() {
  final stroke = Stroke.fromBrush(
    id: 'line',
    brush: BrushSpec.defaults(EditorTool.ink)
        .copyWith(size: 12, color: const Color(0xFFFF0000)),
    seed: 1,
    points: const [
      StrokePoint(position: Offset(32, 8), pressure: 1, tilt: 0),
      StrokePoint(position: Offset(32, 56), pressure: 1, tilt: 0),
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
  return SketchDocument(
    id: 'doc',
    name: 'Render test',
    width: 64,
    height: 64,
    background: CanvasBackground.transparentBackground,
    layers: [layer],
    activeLayerId: 'layer',
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'PNG export preserves transparent pixels and composite content',
    () async {
      final document = _transparentDocument();
      final png = await DocumentExporter.encodePng(document);
      expect(png.length, greaterThan(20));
      expect(
        png.sublist(0, 8),
        Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
      );

      final image = await DocumentRenderer.renderToImage(
        document,
        includeBackground: false,
      );
      try {
        final raw = await image.toByteData(format: ImageByteFormat.rawRgba);
        expect(raw, isNotNull);
        final bytes = raw!;
        final cornerAlpha = bytes.getUint8(3);
        final centerAlpha = bytes.getUint8((32 * image.width + 32) * 4 + 3);
        expect(cornerAlpha, 0);
        expect(centerAlpha, greaterThan(0));
      } finally {
        image.dispose();
      }
    },
  );

  test('PNG export can include a solid background', () async {
    final document = _transparentDocument().copyWith(
      background: const CanvasBackground(
        transparent: false,
        color: Color(0xFFFFFFFF),
      ),
    );
    final png = await DocumentExporter.encodePng(
      document,
      includeBackground: true,
    );
    expect(png.length, greaterThan(20));

    final image = await DocumentRenderer.renderToImage(
      document,
      includeBackground: true,
    );
    try {
      final raw = await image.toByteData(format: ImageByteFormat.rawRgba);
      expect(raw!.getUint8(3), 255);
    } finally {
      image.dispose();
    }
  });

  test('JPEG export always flattens onto a background', () async {
    final jpg = await DocumentExporter.encodeJpeg(_transparentDocument());
    expect(jpg.length, greaterThan(20));
    expect(jpg[0], 0xFF);
    expect(jpg[1], 0xD8);
  });

  test('project export is valid versioned JSON', () async {
    final bytes = await DocumentExporter.encodeProject(_transparentDocument());
    final text = String.fromCharCodes(bytes);
    expect(text, contains('"format": "sketch"'));
    expect(text, contains('"version": 3'));
  });
}
