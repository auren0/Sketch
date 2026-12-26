import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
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


const _view = ui.Size(640, 480);
const _white = ui.Color(0xFFFFFFFF);

SketchLayer _layer(
  int index, {
  int strokes = 120,
  double opacity = 1,
  LayerBlendMode blendMode = LayerBlendMode.normal,
}) {
  final random = math.Random(index);
  return SketchLayer(
    id: 'layer-$index',
    name: 'Layer $index',
    visible: true,
    locked: false,
    opacity: opacity,
    blendMode: blendMode,
    strokes: List<Stroke>.unmodifiable([
      for (var i = 0; i < strokes; i++)
        () {
          final start = ui.Offset(
            random.nextDouble() * 1500,
            random.nextDouble() * 900,
          );
          final angle = random.nextDouble() * math.pi * 2;
          return Stroke.fromBrush(
            id: '$index-$i',
            brush: BrushSpec.defaults(
              i % 9 == 8 ? EditorTool.eraser : EditorTool.ink,
            ).copyWith(
              size: 14,
              color: ui.Color(0xFF000000 | random.nextInt(0xFFFFFF)),
            ),
            seed: i,
            points: [
              for (var p = 0; p < 40; p++)
                StrokePoint(
                  position:
                      start + ui.Offset(math.cos(angle), math.sin(angle)) * (p * 5.0),
                  pressure: 0.8,
                  tilt: 0,
                ),
            ],
          );
        }(),
    ]),
  );
}

SketchDocument _document(List<SketchLayer> layers, {int active = 0}) =>
    SketchDocument(
      id: 'doc',
      name: 'Doc',
      width: 1600,
      height: 1000,
      background: CanvasBackground.solidWhite,
      layers: layers,
      activeLayerId: layers[active].id,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );

Future<Uint8List> _render(
  DrawingController controller,
  void Function(ui.Canvas canvas) content,
) async {
  final viewport = controller.viewport;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..drawColor(_white, ui.BlendMode.src)
    ..translate(viewport.origin.dx, viewport.origin.dy)
    ..rotate(viewport.rotation)
    ..scale(viewport.scale)
    ..clipRect(controller.document.bounds);
  content(canvas);
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    _view.width.round(),
    _view.height.round(),
  );
  picture.dispose();
  final data = await image.toByteData();
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<Uint8List> _shown(DrawingController controller) =>
    _render(controller, controller.paintDocumentLayers);

Future<Uint8List> _direct(DrawingController controller) => _render(
  controller,
  (canvas) => DocumentRenderer.paintDocument(
    canvas,
    controller.document,
    // The way tiles are painted, but all at once and without tiles.
    paintLayerContent: DocumentRenderer.strokePainter(
      controller.viewport.scale,
    ),
  ),
);

/// Share of colour components that are off by more than 8.
double _difference(Uint8List a, Uint8List b) {
  var count = 0;
  for (var i = 0; i < a.length; i++) {
    if ((a[i] - b[i]).abs() > 8) count++;
  }
  return count / a.length;
}

/// The largest difference between the mean colours of 32 px blocks. Blurred
/// edges of a block pass, missing or doubled content does not.
double _blockDifference(Uint8List a, Uint8List b) {
  final width = _view.width.round();
  final height = _view.height.round();
  var worst = 0.0;
  for (var top = 0; top < height; top += 32) {
    for (var left = 0; left < width; left += 32) {
      for (var channel = 0; channel < 3; channel++) {
        var sum = 0;
        for (var y = top; y < top + 32; y++) {
          for (var x = left; x < left + 32; x++) {
            final i = (y * width + x) * 4 + channel;
            sum += a[i] - b[i];
          }
        }
        worst = math.max(worst, sum.abs() / (32 * 32));
      }
    }
  }
  return worst;
}

/// Paints frames until every visible tile is sharp.
Future<void> _settle(DrawingController controller) async {
  final clock = Stopwatch()..start();
  while (!controller.isViewSettled) {
    expect(clock.elapsed, lessThan(const Duration(seconds: 20)));
    await _shown(controller);
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
}

DrawingController _open(SketchDocument document, {RenderBudget? budget}) {
  final controller = DrawingController(document: document, budget: budget)
    ..setViewSize(_view);
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final centre = _view.center(ui.Offset.zero);

  test('zooming out shows the whole drawing without replaying strokes', () async {
    final controller = _open(
      _document([
        _layer(0),
        _layer(1, opacity: 0.6),
        _layer(2),
        _layer(3, blendMode: LayerBlendMode.multiply),
        _layer(4, opacity: 0.8),
      ], active: 1),
    );
    await _settle(controller);
    controller.zoomAt(centre, 4 / controller.viewport.scale);
    await _settle(controller);
    // The overview is finished once nothing is baked any more.
    var baked = -1;
    while (baked != RenderCounters.tilesBaked) {
      baked = RenderCounters.tilesBaked;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    // Counts only the frame itself, not what is baked until the next one.
    var replayed = 0;
    Future<Uint8List> frame() => _render(controller, (canvas) {
      RenderCounters.reset();
      controller.paintDocumentLayers(canvas);
      replayed = RenderCounters.strokes;
    });
    for (var i = 0; i < 12; i++) {
      controller.zoomAt(centre, 0.85);
      if (i == 6) controller.rotateAt(centre, 0.4);
      final shown = await frame();
      // Zoomed in, the few strokes on screen are drawn to stay sharp. A frame
      // never replays much of the drawing of 600.
      expect(replayed, lessThan(200), reason: 'frame $i');
      expect(
        _blockDifference(shown, await _direct(controller)),
        lessThan(30),
        reason: 'frame $i',
      );
    }
    // The whole drawing is on screen by now, which is too much to replay. The
    // gesture has to go on: comparing pictures may take so long that the view
    // comes to rest, and then a frame bakes missing tiles.
    controller.zoomAt(centre, 0.99);
    await frame();
    expect(replayed, 0);
    await _settle(controller);
    expect(
      _difference(await _shown(controller), await _direct(controller)),
      lessThan(0.005),
    );
  });

  test('tiles follow every kind of edit', () async {
    final controller = _open(
      _document([
        _layer(0, blendMode: LayerBlendMode.multiply),
        _layer(1, opacity: 0.6),
        _layer(2),
        _layer(3),
        _layer(4, opacity: 0.8),
        _layer(5, blendMode: LayerBlendMode.screen),
      ], active: 3),
    );
    Future<void> check(String step) async {
      await _settle(controller);
      final difference = _difference(
        await _shown(controller),
        await _direct(controller),
      );
      expect(difference, lessThan(0.005), reason: step);
    }

    void line(double y) {
      controller.beginStroke(ui.Offset(100, y));
      for (var x = 200.0; x < 1500; x += 100) {
        controller.extendStroke(ui.Offset(x, y + x / 10));
      }
      controller.endStroke();
    }

    await check('open');
    controller
      ..setTool(EditorTool.ink)
      ..setBrushSize(30);
    line(200);
    await check('stroke');
    controller.setActiveLayer('layer-1');
    await check('other layer');
    line(500);
    await check('stroke below others');
    controller.undo();
    await check('undo');
    controller.redo();
    await check('redo');
    controller.setLayerOpacity('layer-4', 0.3, recordHistory: false);
    await check('opacity');
    controller.toggleLayerVisibility('layer-2');
    await check('hidden');
    controller.clearLayer('layer-3');
    await check('cleared');
    controller.addLayer();
    line(700);
    await check('new layer');
    controller.moveLayer('layer-0', 1);
    await check('reordered');
    controller.setLayerBlendMode('layer-4', LayerBlendMode.multiply);
    await check('blend mode');
    controller.deleteLayer('layer-0');
    await check('deleted');
    controller.setBackground(
      const CanvasBackground(color: ui.Color(0xFF203040), transparent: false),
    );
    controller.zoomAt(centre, 1.7);
    // Compared on white here, which only the bottom group would hide.
    controller.setBackground(CanvasBackground.solidWhite);
    await check('zoomed');
  });

  test('little memory costs speed, never what is shown', () async {
    final controller = _open(
      _document([
        for (var i = 0; i < 6; i++) _layer(i, strokes: 60),
      ], active: 3),
      budget: RenderBudget.select(
        web: false,
        platform: TargetPlatform.android,
        memoryBytes: 1 << 30,
      ),
    );
    controller.devicePixelRatio = 3;
    controller.zoomAt(centre, 4 / controller.viewport.scale);
    Future<void> finish() async {
      await _settle(controller);
      var baked = -1;
      while (baked != RenderCounters.tilesBaked) {
        baked = RenderCounters.tilesBaked;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    await finish();
    int held() => controller.debugPerfSnapshot()!.totalCacheBytes;
    for (var i = 0; i < 6; i++) {
      controller.panBy(const ui.Offset(-500, -300));
      await finish();
    }
    final before = held();
    controller.releaseMemory();
    expect(held(), lessThanOrEqualTo(before));
    expect(StrokeRenderer.cacheBytes, 0);
    expect(controller.isViewSettled, isTrue);

    // The whole drawing is still there for zooming out.
    controller.zoomAt(centre, 0.3);
    final shown = await _shown(controller);
    expect(_blockDifference(shown, await _direct(controller)), lessThan(30));
  });

  test('an old state is shown until new tiles are ready', () async {
    final controller = _open(
      _document([for (var i = 0; i < 4; i++) _layer(i, strokes: 400)]),
    );
    await _settle(controller);
    final before = await _shown(controller);
    controller.setActiveLayer('layer-2');
    final after = await _shown(controller);
    expect(_blockDifference(before, after), lessThan(3));
    await _settle(controller);
    expect(_blockDifference(before, await _shown(controller)), lessThan(3));
  });
}
