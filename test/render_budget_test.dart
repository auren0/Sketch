import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/render_budget.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

Future<Uint8List> _pixels(ui.Image image) async {
  final data = await image.toByteData();
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RenderBudget.select', () {
    test('native desktop keeps the full-quality path', () {
      final budget = RenderBudget.select(
        web: false,
        platform: TargetPlatform.windows,
      );
      expect(budget.cachedCompositing, isFalse);
      expect(budget.maxScreenCacheBytes, 256 * 1024 * 1024);
      expect(budget.maxTileCacheBytes, 192 * 1024 * 1024);
      expect(budget.maxPendingStrokes, 64);
    });

    test('web and mobile budgets cap tile memory safely without lowering DPR', () {
      final webDesktop = RenderBudget.select(
        web: true,
        platform: TargetPlatform.windows,
      );
      expect(webDesktop.cachedCompositing, isTrue);
      expect(webDesktop.maxTileCacheBytes, 96 * 1024 * 1024);

      final webIos = RenderBudget.select(
        web: true,
        platform: TargetPlatform.iOS,
      );
      expect(webIos.cachedCompositing, isTrue);
      expect(webIos.maxScreenCacheBytes, 96 * 1024 * 1024);
      expect(webIos.maxTileCacheBytes, 48 * 1024 * 1024);

      final mobile = RenderBudget.select(
        web: false,
        platform: TargetPlatform.android,
      );
      expect(mobile.maxTileCacheBytes, 64 * 1024 * 1024);
    });
  });

  test('baked strokes look like the full vector replay', () async {
    final controller = DrawingController(
      document: SketchDocument.blank(name: 'Bake', width: 200, height: 200),
      budget: RenderBudget.select(web: true, platform: TargetPlatform.iOS),
    );
    addTearDown(controller.dispose);
    controller.setViewSize(const ui.Size(200, 200));
    controller.resetZoom();

    Future<Uint8List> composited() async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      controller.paintLayer(
        canvas,
        controller.document.layers.single,
        viewSpace: true,
      );
      return _pixels(recorder.endRecording().toImageSync(200, 200));
    }

    await composited(); // Creates the layer cache the strokes are added to.
    final rebuilds = controller.cacheRebuildCount;
    for (var i = 0; i < 15; i++) {
      final y = 10.0 + i * 12;
      controller.beginStroke(ui.Offset(10, y));
      controller.extendStroke(ui.Offset(100, y + 8));
      controller.endStroke(documentPoint: ui.Offset(190, y));
    }

    final actual = await composited();
    final expected = await _pixels(
      await DocumentRenderer.renderToImage(
        controller.document,
        includeBackground: false,
      ),
    );
    expect(controller.cacheRebuildCount, rebuilds, reason: 'no full replay');
    var differing = 0;
    for (var i = 3; i < expected.length; i += 4) {
      if ((actual[i] - expected[i]).abs() > 24) differing++;
    }
    expect(differing, lessThan(200 * 200 * 0.005));
  });
}
