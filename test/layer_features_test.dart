import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/selection.dart';
import 'package:sketch/src/editor/selection_controller.dart';
import 'package:sketch/src/export/document_exporter.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';
import 'package:sketch/src/storage/project_store.dart';

const _red = Color(0xFFD03020);
const _blue = Color(0xFF2060C0);
const _yellow = Color(0xFFE0C020);
const _clearCanvas = CanvasBackground(
  transparent: true,
  color: Color(0xFFFFFFFF),
);
const _paper = CanvasBackground(transparent: false, color: Color(0xFFB0C0A0));

var _ids = 0;

Stroke _bar(
  Color color,
  Offset from,
  Offset to, {
  double size = 40,
  double opacity = 1,
  EditorTool tool = EditorTool.ink,
}) => Stroke.fromBrush(
  id: 's${_ids++}',
  brush: BrushSpec.defaults(tool)
      .copyWith(size: size, color: color, opacity: opacity),
  seed: 3,
  points: [
    for (final p in [from, to]) StrokePoint(position: p, pressure: 1, tilt: 0),
  ],
);

SketchLayer _layer(
  String id,
  List<Stroke> strokes, {
  LayerBlendMode blend = LayerBlendMode.normal,
  double opacity = 1,
  bool alphaLock = false,
}) => SketchLayer(
  id: id,
  name: id,
  visible: true,
  locked: false,
  opacity: opacity,
  strokes: strokes,
  blendMode: blend,
  alphaLock: alphaLock,
);

SketchDocument _document(
  List<SketchLayer> layers, {
  CanvasBackground background = _paper,
}) => SketchDocument.blank(
  name: 'layers',
  width: 200,
  height: 150,
  background: background,
).copyWith(layers: layers, activeLayerId: layers.last.id);

/// Three overlapping layers that exercise blending and partial transparency.
List<SketchLayer> _stack(LayerBlendMode middle, LayerBlendMode top) => [
  _layer('a', [_bar(_red, const Offset(20, 60), const Offset(150, 60))]),
  _layer(
    'b',
    [_bar(_blue, const Offset(60, 20), const Offset(60, 130), opacity: 0.7)],
    blend: middle,
    opacity: 0.8,
  ),
  _layer(
    'c',
    [_bar(_yellow, const Offset(30, 30), const Offset(180, 110))],
    blend: top,
    opacity: 0.6,
  ),
];

Future<Uint8List> _bytes(Image image) async {
  final data = (await image.toByteData())!;
  image.dispose();
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

Future<Uint8List> _render(SketchDocument document) async =>
    _bytes(await DocumentRenderer.renderToImage(document));

Future<Uint8List> _record(void Function(Canvas) paint) async {
  final recorder = PictureRecorder();
  paint(Canvas(recorder));
  return _bytes(await recorder.endRecording().toImage(200, 150));
}

/// What the editor shows, without its checkerboard.
Future<Uint8List> _live(DrawingController controller) => _record((canvas) {
  final document = controller.document;
  if (!document.background.transparent) {
    canvas.drawRect(
      document.bounds,
      Paint()..color = document.background.color,
    );
  }
  final group = DocumentRenderer.isolatesLayers(document);
  if (group) canvas.saveLayer(document.bounds, Paint());
  for (final layer in document.layers) {
    controller.paintLayer(canvas, layer);
  }
  if (group) canvas.restore();
});

int _difference(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var worst = 0;
  for (var i = 0; i < a.length; i++) {
    worst = math.max(worst, (a[i] - b[i]).abs());
  }
  return worst;
}

List<int> _pixel(Uint8List rgba, int x, int y) =>
    rgba.sublist((y * 200 + x) * 4, (y * 200 + x) * 4 + 4);

DrawingController _open(SketchDocument document) {
  final controller = DrawingController(document: document)
    ..setViewSize(const Size(200, 150));
  addTearDown(controller.dispose);
  return controller;
}

void _draw(DrawingController controller, Offset from, Offset to) {
  controller.beginStroke(from);
  controller.extendStroke(to);
  controller.endStroke(documentPoint: to);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(SelectionController.clearClipboard);

  group('format', () {
    test('new fields are optional and plain projects stay v3', () {
      final plain = _document([_layer('a', [])]).toJson();
      final layer = (plain['document'] as Map)['layers'][0] as Map;
      expect(layer.containsKey('blend'), isFalse);
      expect(layer.containsKey('alphaLock'), isFalse);
      expect(plain['version'], kVectorFormatVersion);

      final old = SketchDocument.fromJson(
        jsonDecode(jsonEncode(plain)) as Map<String, dynamic>,
      );
      expect(old.layers.single.blendMode, LayerBlendMode.normal);
      expect(old.layers.single.alphaLock, isFalse);
    });

    test('blend mode, alpha lock and locked strokes round trip', () {
      for (final mode in LayerBlendMode.values) {
        final stroke = _bar(
          _red,
          Offset.zero,
          const Offset(9, 9),
        ).copyWith(atop: true);
        final json = _document([
          _layer('a', [stroke], blend: mode, alphaLock: true),
        ]).toJson();
        expect(json['version'], kProjectFormatVersion);
        final back = SketchDocument.fromJson(
          jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
        ).layers.single;
        expect((back.blendMode, back.alphaLock), (mode, true));
        expect(back.strokes.single.atop, isTrue);
      }
      expect(LayerBlendMode.fromName('fromTheFuture'), LayerBlendMode.normal);
    });
  });

  group('protected format', () {
    test('only blend mode, alpha lock or locked strokes need v4', () {
      final line = _bar(_red, Offset.zero, const Offset(9, 9));
      int version(SketchLayer layer) =>
          _document([layer]).toJson()['version'] as int;
      expect(version(_layer('a', [line])), kVectorFormatVersion);
      for (final layer in [
        _layer('a', [line], blend: LayerBlendMode.screen),
        _layer('a', [line], alphaLock: true),
        _layer('a', [line.copyWith(atop: true)]),
      ]) {
        // The sync file is this JSON: builds without v4 refuse to load it.
        expect(version(layer), kProjectFormatVersion);
      }
    });

    test('the store keeps the v3 file and can go back to v3', () async {
      final dir = await Directory.systemTemp.createTemp('sketch_v4_');
      addTearDown(() => dir.delete(recursive: true));
      final plain = _document([_layer('a', [])]);
      final locked = _document([_layer('a', [], alphaLock: true)])
          .copyWith(id: plain.id);
      File file(String suffix) => File('${dir.path}/${plain.id}.$suffix');
      final store = ProjectStore(directory: dir);

      await store.save(plain);
      await store.save(locked);
      expect(file('sketch').existsSync(), isFalse);
      expect(file('sketch4').existsSync(), isTrue);
      expect(
        file('sketch.v3backup').readAsStringSync(),
        contains('"version":3'),
      );
      final loaded = (await ProjectStore(directory: dir).load()).single;
      expect(loaded.layers.single.alphaLock, isTrue);

      await store.save(plain);
      expect(file('sketch').existsSync(), isTrue);
      expect(file('sketch4').existsSync(), isFalse);
    });
  });

  group('alpha lock', () {
    SketchDocument base() => _document([
      _layer('a', [_bar(_red, const Offset(20, 60), const Offset(100, 60))]),
    ], background: _clearCanvas);

    test('strokes only recolour what is painted, also while drawn', () async {
      final controller = _open(base());
      final before = await _render(controller.document);
      controller
        ..toggleAlphaLock('a')
        ..setTool(EditorTool.ink)
        ..setColor(_blue)
        ..setBrushSize(20);

      controller.beginStroke(const Offset(60, 10));
      controller.extendStroke(const Offset(60, 140));
      final during = await _live(controller);
      expect(_pixel(during, 60, 120)[3], 0);
      expect(_pixel(during, 60, 60)[2], greaterThan(150));
      controller.endStroke(documentPoint: const Offset(60, 140));

      final stroke = controller.document.layers.single.strokes.last;
      expect(stroke.atop, isTrue);
      final after = await _render(controller.document);
      expect(_pixel(after, 60, 60)[2], greaterThan(150));
      for (var i = 3; i < after.length; i += 4) {
        expect((after[i] - before[i]).abs(), lessThanOrEqualTo(1));
      }
      expect(_difference(await _live(controller), after), lessThanOrEqualTo(2));

      controller.undo();
      expect(controller.document.layers.single.strokes, hasLength(1));
      controller.redo();
      expect(controller.document.layers.single.strokes.last.atop, isTrue);
    });

    test('erasing still erases and adds no flag', () async {
      final controller = _open(base())
        ..toggleAlphaLock('a')
        ..setTool(EditorTool.eraser);
      _draw(controller, const Offset(60, 10), const Offset(60, 140));
      expect(controller.document.layers.single.strokes.last.atop, isFalse);
      final after = await _render(controller.document);
      expect(_pixel(after, 60, 60)[3], 0);
    });

    test('fill recolours painted pixels and ignores empty ones', () async {
      final controller = _open(base())
        ..toggleAlphaLock('a')
        ..setColor(_blue);
      expect(
        await controller.bucketFill(const Offset(150, 130)),
        RasterResult.nothing,
      );
      final before = await _render(controller.document);
      expect(
        await controller.bucketFill(const Offset(60, 60)),
        RasterResult.success,
      );
      final fill = controller.document.rasterItems.single;
      expect((fill.atop, fill.behind), (true, false));
      final after = await _render(controller.document);
      expect(_pixel(after, 60, 60)[2], greaterThan(150));
      for (var i = 3; i < after.length; i += 4) {
        expect((after[i] - before[i]).abs(), lessThanOrEqualTo(1));
      }
    });

    test('locked shading travels with its base and survives copying', () {
      final base = _bar(_red, const Offset(20, 60), const Offset(100, 60));
      final shade = _bar(
        _blue,
        const Offset(60, 40),
        const Offset(60, 80),
      ).copyWith(atop: true);
      final runs = planRuns([base, shade], Set.identity()..add(base));
      expect(runs.single.selected, isTrue);

      final controller = _open(
        _document([
          _layer('a', [base, shade]),
        ]),
      )..selectSelectionTool();
      final selection = SelectionController(controller);
      addTearDown(selection.dispose);
      // The shading alone would be invisible as a copy, so it is unlocked.
      selection.selectRegion(const [
        Offset(55, 35),
        Offset(65, 35),
        Offset(65, 38),
        Offset(55, 38),
      ]);
      expect(selection.selectedItems, [shade]);
      expect(selection.duplicate(), PasteResult.success);
      expect(controller.document.layers.last.strokes.last.atop, isFalse);
    });
  });

  group('blend modes', () {
    test('export, editor and thumbnail agree for every mode', () async {
      for (final background in [_paper, _clearCanvas]) {
        for (final mode in LayerBlendMode.values) {
          final controller = _open(
            _document(_stack(mode, mode), background: background),
          );
          final exported = await _render(controller.document);
          expect(
            _difference(await _live(controller), exported),
            lessThanOrEqualTo(2),
            reason: 'live $mode',
          );
          // While the view moves, cached layer images are composited.
          controller.panBy(const Offset(1, 0));
          expect(controller.useRasterPreview, isTrue);
          expect(
            _difference(await _live(controller), exported),
            // Dodge and burn magnify the rounding of the cached image.
            lessThanOrEqualTo(4),
            reason: 'raster preview $mode',
          );
          final thumbnail = await _record(
            (canvas) => DocumentRenderer.paintPreview(
              canvas,
              controller.document,
              const Size(200, 150),
            ),
          );
          expect(
            _difference(thumbnail, exported),
            lessThanOrEqualTo(2),
            reason: 'thumbnail $mode',
          );
        }
      }
    });

    test('the mode changes the picture, PNG export included', () async {
      final controller = _open(
        _document(_stack(LayerBlendMode.normal, LayerBlendMode.normal)),
      );
      final normal = await _render(controller.document);
      controller.setLayerBlendMode('c', LayerBlendMode.difference);
      final blended = await _render(controller.document);
      expect(_difference(normal, blended), greaterThan(50));

      final codec = await instantiateImageCodec(
        await DocumentExporter.encodePng(controller.document),
      );
      final png = await _bytes((await codec.getNextFrame()).image);
      expect(_difference(png, blended), lessThanOrEqualTo(1));

      controller.undo();
      expect(controller.document.layers.last.blendMode, LayerBlendMode.normal);
      controller.redo();
      expect(
        controller.document.layers.last.blendMode,
        LayerBlendMode.difference,
      );
    });
  });

  group('merge', () {
    test('merge down looks the same for every mode and background', () async {
      for (final background in [_paper, _clearCanvas]) {
        for (final mode in LayerBlendMode.values) {
          // The middle pair and the top pair: with and without a layer below.
          for (final id in ['b', 'c']) {
            final controller = _open(
              _document(
                _stack(LayerBlendMode.multiply, mode),
                background: background,
              ),
            );
            final before = await _render(controller.document);
            final original = controller.document;
            expect(await controller.mergeDown(id), LayerMergeResult.success);
            expect(controller.document.layers, hasLength(2));
            expect(
              _difference(await _render(controller.document), before),
              lessThanOrEqualTo(4),
              reason: '$id $mode ${background.transparent}',
            );
            controller.undo();
            expect(identical(controller.document, original), isTrue);
            expect(controller.canUndo, isFalse);
          }
        }
      }
    });

    test('erasers, under-fills and locked strokes keep their reach', () async {
      final controller = _open(
        _document([
          _layer('a', [
            _bar(_red, const Offset(20, 60), const Offset(180, 60)),
          ]),
          _layer('b', [
            _bar(_blue, const Offset(100, 20), const Offset(100, 130)),
            _bar(
              _blue,
              const Offset(80, 60),
              const Offset(120, 60),
              tool: EditorTool.eraser,
              size: 20,
            ),
            _bar(
              _yellow,
              const Offset(90, 110),
              const Offset(160, 110),
            ).copyWith(atop: true),
          ]),
        ]),
      );
      final before = await _render(controller.document);
      expect(await controller.mergeDown('b'), LayerMergeResult.success);
      expect(controller.document.hasRaster, isTrue);
      expect(controller.document.toJson()['version'], kProjectFormatVersion);
      expect(
        _difference(await _render(controller.document), before),
        lessThanOrEqualTo(3),
      );
    });

    test('plain layers are joined and stay vector', () async {
      final controller = _open(
        _document(
          _stack(
            LayerBlendMode.normal,
            LayerBlendMode.normal,
          ).map((l) => l.copyWith(opacity: 1)).toList(),
        ),
      );
      final before = await _render(controller.document);
      expect(await controller.mergeVisible(), LayerMergeResult.success);
      expect(controller.document.layers.single.strokes, hasLength(3));
      expect(controller.document.hasRaster, isFalse);
      expect(
        _difference(await _render(controller.document), before),
        lessThanOrEqualTo(2),
      );
    });

    test('merge visible, in place or as a copy, keeps hidden layers', () async {
      for (final copy in [null, 'Merged']) {
        final layers = _stack(LayerBlendMode.screen, LayerBlendMode.colorBurn);
        final hidden = _layer('h', [
          _bar(_red, const Offset(10, 10), const Offset(190, 140)),
        ]).copyWith(visible: false);
        final controller = _open(_document([...layers, hidden]));
        controller.setActiveLayer('b');
        final before = await _render(controller.document);
        expect(
          await controller.mergeVisible(copyName: copy),
          LayerMergeResult.success,
        );
        final result = controller.document.layers;
        expect(result, hasLength(copy == null ? 2 : 5));
        expect(controller.document.layerById('h'), isNotNull);
        expect(
          _difference(await _render(controller.document), before),
          lessThanOrEqualTo(4),
        );
        controller.undo();
        expect(controller.document.layers, hasLength(4));
      }
    });
  });
}
