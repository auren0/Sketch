import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/canvas_ops.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/selection.dart';
import 'package:sketch/src/export/document_exporter.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/raster.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/ui/crop_overlay.dart';

Stroke _stroke(String id, List<Offset> points) => Stroke.fromBrush(
  id: id,
  brush: BrushSpec.defaults(EditorTool.ink).copyWith(size: 4),
  seed: 1,
  points: [
    for (final p in points) StrokePoint(position: p, pressure: 1, tilt: 0),
  ],
);

RasterItem _image({double rotation = 0}) => RasterItem(
  id: 'img',
  asset: RasterAsset.fromBytes(Uint8List.fromList([1, 2, 3])),
  width: 40,
  height: 20,
  position: const Offset(100, 50),
  rotation: rotation,
);

SketchDocument _document({double rotation = 0}) {
  final blank = SketchDocument.blank(name: 'c', width: 300, height: 200);
  final layer = blank.layers.single;
  return blank.copyWith(
    layers: [
      layer.copyWith(
        strokes: [
          _stroke('a', const [Offset(10, 20), Offset(50, 20)]),
          _stroke('far', const [Offset(280, 180), Offset(290, 180)]),
        ],
      ),
      layer.copyWith(
        id: 'two',
        locked: true,
        strokes: [_image(rotation: rotation)],
      ),
    ],
  );
}

Offset _first(SketchDocument d) =>
    d.layers.first.strokes.first.points.first.position;

Rect _imageRect(SketchDocument d) => d.rasterItems.single.bounds;

void _near(Offset a, Offset b) {
  expect(a.dx, closeTo(b.dx, 1e-6));
  expect(a.dy, closeTo(b.dy, 1e-6));
}

void _nearRect(Rect a, Rect b) {
  _near(a.topLeft, b.topLeft);
  _near(a.bottomRight, b.bottomRight);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('rotations and flips move strokes and images on every layer', () {
    final doc = _document();
    final right = rotateCanvas(doc, CanvasTurn.right);
    expect((right.width, right.height), (200, 300));
    _near(_first(right), const Offset(180, 10));
    _nearRect(_imageRect(right), const Rect.fromLTRB(130, 100, 150, 140));
    final back = rotateCanvas(right, CanvasTurn.left);
    _near(_first(back), _first(doc));
    _nearRect(_imageRect(back), _imageRect(doc));

    _near(_first(rotateCanvas(doc, CanvasTurn.half)), const Offset(290, 180));
    final mirrored = flipCanvas(doc, horizontal: true);
    _near(_first(mirrored), const Offset(290, 20));
    _nearRect(_imageRect(mirrored), const Rect.fromLTRB(160, 50, 200, 70));
    _near(_first(flipCanvas(doc, horizontal: false)), const Offset(10, 180));
    expect(
      identical(
        mirrored.rasterItems.single.asset,
        doc.rasterItems.single.asset,
      ),
      isTrue,
    );
  });

  test('resize keeps the anchored side, scale scales everything', () {
    final doc = _document();
    final grown = resizeCanvas(doc, 400, 300, anchorX: 1, anchorY: -1);
    _near(_first(grown), const Offset(110, 20));
    expect(grown.totalStrokes, doc.totalStrokes);
    _near(_first(resizeCanvas(doc, 401, 200)), const Offset(60, 20));

    final scaled = scaleImage(doc, 600, 600);
    _near(_first(scaled), const Offset(20, 60));
    _nearRect(_imageRect(scaled), const Rect.fromLTRB(200, 150, 280, 210));
    expect(scaled.layers.first.strokes.first.size, closeTo(4 * 2.449489, 1e-5));

    final turned = _document(rotation: 0.4);
    expect(canScaleFreely(turned), isFalse);
    final even = scaleImage(turned, 600, 600);
    expect(even.rasterItems.single.rotation, closeTo(0.4, 1e-9));
  });

  test('crop shifts content and discards what is fully outside', () {
    final cropped = cropCanvas(
      _document(),
      const Rect.fromLTWH(5, 10, 120, 100),
    );
    expect((cropped.width, cropped.height), (120, 100));
    expect(cropped.layers.first.strokes.map((s) => s.id), ['a']);
    _near(_first(cropped), const Offset(5, 10));
    // Partly outside: kept whole.
    _nearRect(_imageRect(cropped), const Rect.fromLTRB(95, 40, 135, 60));
  });

  test('limits and crop dragging', () {
    final doc = _document();
    expect(canvasSizeAllowed(doc, kMaxCanvasSide, kMinCanvasSide), isTrue);
    expect(canvasSizeAllowed(doc, kMaxCanvasSide + 1, 100), isFalse);
    expect(canvasSizeAllowed(doc, 100, kMinCanvasSide - 1), isFalse);
    const size = Size(300, 200);
    const full = Rect.fromLTWH(0, 0, 300, 200);
    expect(
      dragCrop(full, SelectionHandle.topLeft, const Offset(40.4, 500), size),
      const Rect.fromLTRB(40, 184, 300, 200),
    );
    expect(
      dragCrop(
        const Rect.fromLTWH(10, 10, 50, 50),
        SelectionHandle.move,
        const Offset(900, -900),
        size,
      ),
      const Rect.fromLTWH(250, 0, 50, 50),
    );
  });

  test('one undo step each, and the view and export follow', () async {
    final editor = DrawingController(document: _document())
      ..setViewSize(const Size(600, 600));
    final original = editor.document;
    editor.applyCanvas(rotateCanvas(editor.document, CanvasTurn.right));
    expect(editor.viewport.documentSize, const Size(200, 300));
    editor.applyCanvas(resizeCanvas(editor.document, 100, 80));
    editor.undo();
    expect(editor.viewport.documentSize, const Size(200, 300));
    editor.undo();
    expect(identical(editor.document, original), isTrue);
    expect(editor.canUndo, isFalse);
    editor.redo();
    expect(editor.viewport.documentSize, const Size(200, 300));

    final vector = editor.document.copyWith(
      layers: [editor.document.layers.first],
    );
    final png = await DocumentExporter.encodePng(vector);
    final codec = await instantiateImageCodec(png);
    final image = (await codec.getNextFrame()).image;
    expect((image.width, image.height), (200, 300));
    editor.dispose();
  });

  test('the result survives a round trip without a format change', () {
    final doc = rotateCanvas(_document(), CanvasTurn.right);
    final vector = doc.copyWith(layers: [doc.layers.first]);
    expect(vector.toJson()['version'], kVectorFormatVersion);
    final back = SketchDocument.fromJson(
      jsonDecode(jsonEncode(vector.toJson())) as Map<String, dynamic>,
    );
    expect((back.width, back.height), (200, 300));
    _near(_first(back), _first(vector));
  });
}
