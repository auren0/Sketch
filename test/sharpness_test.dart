// These tests render many supersampled images and wait in real time for the
// editor to settle, far past the default 30 s under a loaded full run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/debug_perf_metrics.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/render_budget.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';
import 'package:sketch/src/rendering/stroke_renderer.dart';
import 'package:sketch/src/storage/project_store.dart';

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
///
/// With [samples] every pixel is the average of that many squared.
Future<List<int>> _screen(
  DrawingController controller,
  void Function(Canvas) content, {
  int samples = 1,
}) async {
  final dpr = controller.devicePixelRatio * samples;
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
  final width = image.width ~/ samples;
  final height = image.height ~/ samples;
  image.dispose();
  // The red channel, with the row length in front.
  final result = [width];
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      var sum = 0;
      for (var sy = 0; sy < samples; sy++) {
        final row = (y * samples + sy) * width * samples;
        for (var sx = 0; sx < samples; sx++) {
          sum += data.getUint8((row + x * samples + sx) * 4);
        }
      }
      result.add((sum / (samples * samples)).round());
    }
  }
  return result;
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

/// Lets the editor finish the tiles it bakes between the frames.
Future<void> _bake(DrawingController controller) async {
  for (var frame = 0; frame < 2000; frame++) {
    await _screen(controller, (canvas) {
      for (final layer in controller.document.layers) {
        controller.paintLayer(canvas, layer, viewSpace: true);
      }
    });
    if (controller.isViewSettled) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('the view does not settle');
}

Future<double> _sharpness(DrawingController controller) async {
  final shown = await _screen(controller, (canvas) {
    for (final layer in controller.document.layers) {
      controller.paintLayer(canvas, layer, viewSpace: true);
    }
  });
  return _energy(shown) / await _exactEnergy(controller);
}

(Object, double)? _lastExact;

/// Sharpness of the vectors with edges of exact coverage. At one sample per
/// pixel the paths themselves are too heavy, which passes for sharpness.
Future<double> _exactEnergy(DrawingController controller) async {
  final viewport = controller.viewport;
  final view = (
    controller.document,
    controller.devicePixelRatio,
    viewport.origin,
    viewport.scale,
    viewport.rotation,
  );
  final last = _lastExact;
  if (last != null && last.$1 == view) return last.$2;
  final direct = await _screen(
    controller,
    samples: controller.devicePixelRatio > 2 ? 3 : 4,
    (canvas) {
      for (final layer in controller.document.layers) {
        canvas.saveLayer(controller.document.bounds, Paint());
        for (final stroke in layer.strokes) {
          StrokeRenderer.paint(canvas, stroke);
        }
        canvas.restore();
      }
    },
  );
  final energy = _energy(direct);
  _lastExact = (view, energy);
  return energy;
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
  setUp(() => _lastExact = null);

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
            await _bake(controller);
            results['settled $key'] = await _sharpness(controller);
            _startStroke(controller);
            results['drawing $key'] = await _sharpness(controller);
            controller.cancelStroke();
            await _settle();
            await _bake(controller);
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

  test('a panned drawing stays sharp at any pixel ratio', () async {
    final lines = _lines(70, 20);
    for (final dpr in [1.0, 1.25, 1.5, 1.75, 2.0]) {
      for (final zoom in [1.0, 2.0]) {
        final controller = _open(lines, dpr: dpr, zoom: zoom);
        await _settle();
        await _bake(controller);
        for (final pan in const [
          Offset(1, 1),
          Offset(2, 2),
          Offset(3.3, 1.7),
          Offset(-0.4, 0.3),
        ]) {
          controller.panBy(pan);
          expect(
            await _sharpness(controller),
            greaterThan(0.95),
            reason: 'moving, dpr $dpr zoom $zoom pan $pan',
          );
          await _settle();
          await _bake(controller);
          expect(
            await _sharpness(controller),
            greaterThan(0.95),
            reason: 'dpr $dpr zoom $zoom pan $pan',
          );
        }
      }
    }
  });

  test('aligning to pixels loses nothing of slow panning', () async {
    final controller = _open(_lines(70, 20), dpr: 1.25, zoom: 1);
    await _settle();
    await _bake(controller);
    final start = controller.viewport.origin;
    for (var i = 0; i < 100; i++) {
      controller.panBy(const Offset(0.13, -0.07));
    }
    final moved = controller.viewport.origin - start;
    expect((moved - const Offset(13, -7)).distance, lessThan(0.6));

    // The point under the pen is the one that is drawn there.
    const point = Offset(70, 90);
    final viewport = controller.viewport;
    expect(
      (viewport.toScreen(viewport.toDocument(point)) - point).distance,
      lessThan(1e-9),
    );
    // Zooming holds on to the point that is seen under the fingers.
    final held = viewport.toDocument(point);
    controller.zoomAt(point, 1.3);
    expect((viewport.toDocument(point) - held).distance, lessThan(1e-9));
  });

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

  test('a small tiled drawing is exact in the middle of a zoom', () async {
    final blank = _document(_lines(8, 20));
    final under = blank.layers.single;
    final eraser = Stroke.fromBrush(
      id: 'eraser',
      brush: BrushSpec.defaults(EditorTool.eraser).copyWith(size: 20),
      seed: 1,
      points: const [
        StrokePoint(position: Offset(20, 20), pressure: 1, tilt: 0),
        StrokePoint(position: Offset(180, 180), pressure: 1, tilt: 0),
      ],
    );
    final document = blank.withLayers([
      under,
      under.copyWith(
        id: 'top',
        strokes: [..._lines(5, 20), eraser],
        blendMode: LayerBlendMode.multiply,
        opacity: 0.6,
      ),
    ], active: 'top');
    // The web budget draws every drawing from tiles.
    final controller = DrawingController(
      document: document,
      budget: RenderBudget.select(web: true),
    )
      ..devicePixelRatio = 2
      ..setViewSize(_view);
    addTearDown(controller.dispose);

    Future<List<int>> shown() => _screen(controller, (canvas) {
      canvas.saveLayer(controller.document.bounds, Paint());
      controller.paintDocumentLayers(canvas);
      canvas.restore();
    });
    Future<void> settle() async {
      await _settle();
      for (var frame = 0; frame < 2000; frame++) {
        await shown();
        if (controller.isViewSettled) return;
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      fail('the view does not settle');
    }

    await settle();
    final center = _view.center(Offset.zero);
    for (final factor in [2.3, 0.6]) {
      controller.zoomAt(center, factor);
      RenderCounters.reset();
      final moving = await shown();
      expect(RenderCounters.softDraws, 0);
      await settle();
      final settled = await shown();
      var sum = 0;
      for (var i = 1; i < moving.length; i++) {
        sum += (moving[i] - settled[i]).abs();
      }
      expect(sum / (moving.length - 1), lessThan(1), reason: 'zoom $factor');
      expect(_energy(moving) / _energy(settled), greaterThan(0.95));
    }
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

  test('reopened project stays as sharp as fresh project when zooming', () async {
    final tempDir = await Directory.systemTemp.createTemp('sketch_sharpness_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final store = ProjectStore(directory: tempDir);

    // (a) Freshly created project drawn in memory.
    final blank = SketchDocument.blank(name: 'fresh', width: 200, height: 220);
    final fresh = DrawingController(document: blank)
      ..devicePixelRatio = 3.0
      ..setViewSize(_view);
    addTearDown(fresh.dispose);

    // Render empty canvas once as the editor does before drawing.
    await _screen(fresh, (canvas) {
      for (final layer in fresh.document.layers) {
        fresh.paintLayer(canvas, layer, viewSpace: true);
      }
    });

    fresh.setTool(EditorTool.ink);
    fresh.setBrushSize(1.5);
    fresh.setColor(const Color(0xFF101010));
    for (var i = 0; i < 12; i++) {
      final y0 = 15.0 + i * 14.0;
      expect(fresh.beginStroke(Offset(15, y0)), isTrue);
      for (var p = 1; p < 12; p++) {
        fresh.extendStroke(Offset(15 + 170 * p / 11, y0 + 24 * p / 11));
      }
      fresh.endStroke();
    }

    // (b) Save and reload the same document from storage, plus a 40-stroke
    // cached-threshold document.
    await store.save(fresh.document);
    final reloadedDoc = await store.loadOne(fresh.document.id);
    expect(reloadedDoc, isNotNull);

    final cachedDoc = _document(_lines(40, 20));
    await store.save(cachedDoc);
    final reloadedCachedDoc = await store.loadOne(cachedDoc.id);
    expect(reloadedCachedDoc, isNotNull);

    final freshResults = <String, double>{};
    final reloadedResults = <String, double>{};
    final cachedReloadedResults = <String, double>{};

    for (final dpr in [1.0, 2.0, 3.0]) {
      for (final zoom in [0.9, 1.0, 2.0, 3.0]) {
        final key = 'dpr$dpr zoom$zoom';
        final center = _view.center(Offset.zero);

        // Fresh controller: zoom in/out (during gesture and after settle).
        fresh.devicePixelRatio = dpr;
        fresh.zoomAt(center, zoom / fresh.viewport.scale);
        freshResults['zooming $key'] = await _sharpness(fresh);
        await _settle();
        freshResults['settled $key'] = await _sharpness(fresh);

        // Reopened controller: open from storage, zoom in/out (during and after).
        final reopened = DrawingController(document: reloadedDoc!)
          ..devicePixelRatio = dpr
          ..setViewSize(_view);
        addTearDown(reopened.dispose);
        // Initial paint at rest before zooming, matching real editor lifecycle.
        await _sharpness(reopened);
        reopened.zoomAt(center, zoom / reopened.viewport.scale);
        reloadedResults['zooming $key'] = await _sharpness(reopened);
        await _settle();
        reloadedResults['settled $key'] = await _sharpness(reopened);

        // Reopened 40-stroke cached-threshold document.
        final reopenedCached = DrawingController(document: reloadedCachedDoc!)
          ..devicePixelRatio = dpr
          ..setViewSize(_view);
        addTearDown(reopenedCached.dispose);
        await _sharpness(reopenedCached);
        reopenedCached.zoomAt(center, zoom / reopenedCached.viewport.scale);
        cachedReloadedResults['zooming $key'] = await _sharpness(
          reopenedCached,
        );
        await _settle();
        cachedReloadedResults['settled $key'] = await _sharpness(
          reopenedCached,
        );
      }
    }

    for (final label in ['zooming', 'settled']) {
      final fVals = freshResults.entries.where((e) => e.key.startsWith(label));
      final rVals = reloadedResults.entries.where(
        (e) => e.key.startsWith(label),
      );
      final cVals = cachedReloadedResults.entries.where(
        (e) => e.key.startsWith(label),
      );
      final fWorst = fVals.reduce((a, b) => a.value < b.value ? a : b);
      final rWorst = rVals.reduce((a, b) => a.value < b.value ? a : b);
      final cWorst = cVals.reduce((a, b) => a.value < b.value ? a : b);
      // ignore: avoid_print
      print(
        'fresh $label worst ${fWorst.value.toStringAsFixed(2)} (${fWorst.key}), '
        'reloaded $label worst ${rWorst.value.toStringAsFixed(2)} (${rWorst.key}), '
        'reloaded-cached $label worst ${cWorst.value.toStringAsFixed(2)} (${cWorst.key})',
      );
    }

    expect(
      freshResults.entries.where((e) => e.value < 0.95).map((e) => e.key),
      isEmpty,
      reason: 'Fresh project should stay sharp during and after zoom',
    );
    expect(
      reloadedResults.entries.where((e) => e.value < 0.95).map((e) => e.key),
      isEmpty,
      reason: 'Reopened project should stay sharp during and after zoom',
    );
    expect(
      cachedReloadedResults.entries
          .where((e) => e.value < 0.95)
          .map((e) => e.key),
      isEmpty,
      reason: 'Reopened cached project should stay sharp during and after zoom',
    );
  });
}
