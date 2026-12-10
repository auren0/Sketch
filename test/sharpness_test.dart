import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';
import 'package:sketch/src/rendering/stroke_renderer.dart';

const _view = Size(300, 360);

/// [count] thin crossing lines, each of [points] points.
List<Stroke> _lines(int count, int points) => [
  for (var i = 0; i < count; i++)
    Stroke.fromBrush(
      id: 'l$i',
      brush: BrushSpec.defaults(EditorTool.ink)
          .copyWith(size: 1.5, color: const Color(0xFF101010)),
      seed: i,
      points: [
        for (var p = 0; p < points; p++)
          StrokePoint(
            position: Offset(
              10 + 180 * p / (points - 1),
              10 + (i * 7.0) % 180 + 30 * p / (points - 1),
            ),
            pressure: 1,
            tilt: 0,
          ),
      ],
    ),
];

SketchDocument _document(List<Stroke> strokes) {
  final blank = SketchDocument.blank(name: 's', width: 200, height: 220);
  return blank.withLayer(blank.layers.single.copyWith(strokes: strokes));
}

/// Paints like the editor does, into the physical pixels of the view.
Future<List<int>> _screen(
  DrawingController controller,
  void Function(Canvas) content,
) async {
  final dpr = controller.devicePixelRatio;
  final viewport = controller.viewport;
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder)
    ..scale(dpr)
    ..drawRect(Offset.zero & _view, Paint()..color = const Color(0xFFFFFFFF))
    ..translate(viewport.origin.dx, viewport.origin.dy)
    ..rotate(viewport.rotation)
    ..scale(viewport.scale)
    ..clipRect(controller.document.bounds);
  content(canvas);
  final image = await recorder.endRecording().toImage(
    (_view.width * dpr).round(),
    (_view.height * dpr).round(),
  );
  final data = (await image.toByteData())!;
  final width = image.width;
  image.dispose();
  // The red channel, with the row length in front.
  return [
    width,
    for (var i = 0; i < data.lengthInBytes; i += 4) data.getUint8(i),
  ];
}

/// High-frequency energy: the sum of squared steps between neighbours.
double _energy(List<int> image) {
  final width = image.first;
  var sum = 0.0;
  for (var i = 1; i < image.length - width; i++) {
    if (i % width != 0) sum += math.pow(image[i] - image[i + 1], 2);
    sum += math.pow(image[i] - image[i + width], 2);
  }
  return sum;
}

Future<double> _sharpness(DrawingController controller) async {
  final shown = await _screen(controller, (canvas) {
    for (final layer in controller.document.layers) {
      controller.paintLayer(canvas, layer, viewSpace: true);
    }
  });
  final direct = await _screen(controller, (canvas) {
    for (final layer in controller.document.layers) {
      canvas.saveLayer(controller.document.bounds, Paint());
      for (final stroke in layer.strokes) {
        StrokeRenderer.paint(canvas, stroke);
      }
      canvas.restore();
    }
  });
  return _energy(shown) / _energy(direct);
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 450));

DrawingController _open(
  List<Stroke> strokes, {
  required double dpr,
  required double zoom,
  double rotation = 0,
}) {
  final controller = DrawingController(document: _document(strokes))
    ..devicePixelRatio = dpr
    ..setViewSize(_view);
  addTearDown(controller.dispose);
  final center = _view.center(Offset.zero);
  controller.zoomAt(center, zoom / controller.viewport.scale);
  if (rotation != 0) controller.rotateAt(center, rotation);
  return controller;
}

/// Starts a stroke outside the canvas, so only the older content is compared.
void _startStroke(DrawingController controller) =>
    expect(controller.beginStroke(const Offset(-500, -500)), isTrue);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Light: no cached image. Cached: has one. Heavy: only the image was kept.
  final scenes = {
    'light': _lines(12, 20),
    'cached': _lines(40, 20),
    'heavy': _lines(40, 250),
  };

  for (final scene in scenes.entries) {
    test('${scene.key} layer stays sharp', () async {
      final results = <String, double>{};
      for (final dpr in [1.0, 2.0, 3.0]) {
        for (final zoom in [0.9, 1.0, 2.0, 3.0]) {
          for (final rotation in [0.0, 0.3]) {
            final key = 'dpr$dpr zoom$zoom rot$rotation';
            final controller = _open(
              scene.value,
              dpr: dpr,
              zoom: zoom,
              rotation: rotation,
            );
            await _settle();
            results['settled $key'] = await _sharpness(controller);
            _startStroke(controller);
            results['drawing $key'] = await _sharpness(controller);
            controller.cancelStroke();
            await _settle();
            results['after $key'] = await _sharpness(controller);
          }
        }
      }
      for (final path in ['settled', 'drawing', 'after']) {
        final values = results.entries.where((e) => e.key.startsWith(path));
        final worst = values.reduce((a, b) => a.value < b.value ? a : b);
        // ignore: avoid_print
        print(
          '${scene.key} $path worst ${worst.value.toStringAsFixed(2)} '
          '(${worst.key}), blurred in '
          '${values.where((e) => e.value < 0.95).length}/${values.length}',
        );
      }
      expect(
        results.entries.where((e) => e.value < 0.95).map((e) => e.key),
        isEmpty,
      );
    });
  }

  test('screen snapshots composite like the vectors', () async {
    final blank = _document(_lines(12, 20));
    final under = blank.layers.single;
    final document = blank.withLayers([
      under,
      under.copyWith(
        id: 'top',
        strokes: _lines(8, 20),
        blendMode: LayerBlendMode.multiply,
        opacity: 0.6,
      ),
    ], active: 'top');
    final controller = DrawingController(document: document)
      ..devicePixelRatio = 3
      ..setViewSize(_view);
    addTearDown(controller.dispose);
    controller.rotateAt(_view.center(Offset.zero), 0.3);
    await _settle();

    // One committed stroke on top of the snapshot, then a live eraser.
    controller.setTool(EditorTool.ink);
    controller.beginStroke(const Offset(20, 200));
    controller.extendStroke(const Offset(180, 20));
    controller.endStroke();
    controller.setTool(EditorTool.eraser);
    controller.beginStroke(const Offset(20, 20));
    controller.extendStroke(const Offset(180, 180));

    final shown = await _screen(controller, (canvas) {
      for (final layer in controller.document.layers) {
        controller.paintLayer(canvas, layer, viewSpace: true);
      }
    });
    final direct = await _screen(controller, (canvas) {
      for (final layer in controller.document.layers) {
        canvas.saveLayer(
          controller.document.bounds,
          DocumentRenderer.compositePaint(layer),
        );
        for (final stroke in layer.strokes) {
          StrokeRenderer.paint(canvas, stroke);
        }
        if (layer.id == 'top') controller.paintActiveStroke(canvas);
        canvas.restore();
      }
    });
    var worst = 0;
    for (var i = 1; i < shown.length; i++) {
      worst = math.max(worst, (shown[i] - direct[i]).abs());
    }
    expect(worst, lessThanOrEqualTo(3));
  });

  test('export is as sharp as a direct render', () async {
    final document = _document(scenes['heavy']!);
    Future<double> energy(Image image) async {
      final data = (await image.toByteData())!;
      final width = image.width;
      image.dispose();
      return _energy([
        width,
        for (var i = 3; i < data.lengthInBytes; i += 4) data.getUint8(i),
      ]);
    }

    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    for (final stroke in document.layers.single.strokes) {
      StrokeRenderer.paint(canvas, stroke);
    }
    final direct = await energy(
      await recorder.endRecording().toImage(document.width, document.height),
    );
    final exported = await energy(
      await DocumentRenderer.renderToImage(document, includeBackground: false),
    );
    expect(exported / direct, closeTo(1, 0.05));
  });
}
