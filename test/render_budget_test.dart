import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/render_budget.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/platform/device_memory.dart';
import 'package:sketch/src/rendering/byte_lru.dart';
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

    test('caches grow with the memory of the device within limits', () {
      const gigabyte = 1024 * 1024 * 1024;
      (int, int) megabytes(bool web, TargetPlatform platform, int memory) {
        final budget = RenderBudget.select(
          web: web,
          platform: platform,
          memoryBytes: memory * gigabyte,
        );
        return (
          budget.maxTileCacheBytes ~/ (1024 * 1024),
          budget.maxGeometryCacheBytes ~/ (1024 * 1024),
        );
      }

      expect(megabytes(false, TargetPlatform.windows, 4), (96, 32));
      expect(megabytes(false, TargetPlatform.windows, 16), (256, 128));
      expect(megabytes(false, TargetPlatform.windows, 128), (384, 128));
      expect(megabytes(false, TargetPlatform.android, 2), (32, 16));
      expect(megabytes(false, TargetPlatform.android, 8), (128, 64));
      expect(megabytes(true, TargetPlatform.windows, 32), (128, 64));
      expect(megabytes(true, TargetPlatform.iOS, 2), (32, 16));
    });

    test('the memory of this computer is found out', () {
      expect(physicalMemoryBytes(), greaterThan(1024 * 1024 * 1024));
    });
  });

  test('a few long strokes are heavy, a few short ones are not', () {
    SketchDocument drawing(int strokes, int points) {
      final blank = SketchDocument.blank(name: 'd');
      return blank.withLayer(
        blank.layers.single.copyWith(
          strokes: [
            for (var i = 0; i < strokes; i++)
              Stroke.fromBrush(
                id: '$i',
                brush: BrushSpec.defaults(EditorTool.pencil),
                seed: i,
                points: [
                  for (var p = 0; p < points; p++)
                    StrokePoint(
                      position: ui.Offset(p * 10.0 % 700, p * 3.0 % 500),
                      pressure: 0.5,
                      tilt: 0,
                    ),
                ],
              ),
          ],
        ),
      );
    }

    expect(DocumentRenderer.isHeavy(drawing(20, 20)), isFalse);
    expect(DocumentRenderer.isHeavy(drawing(20, 250)), isTrue);
    expect(DocumentRenderer.isHeavy(drawing(64, 1)), isTrue);
  });

  test('a cache limited in bytes drops what was used longest ago', () {
    final dropped = <String>[];
    final cache = ByteLru<Object, String>(100, onEvict: dropped.add);
    final keys = [for (var i = 0; i < 4; i++) Object()];
    cache
      ..put(keys[0], 'a', 40)
      ..put(keys[1], 'b', 40);
    expect(cache[keys[0]], 'a');
    cache.put(keys[2], 'c', 40);
    expect(dropped, ['b']);
    expect(cache.bytes, 80);
    cache.put(keys[2], 'd', 50);
    expect(dropped, ['b', 'c']);
    cache.put(keys[3], 'huge', 500);
    expect(dropped, ['b', 'c', 'a', 'd']);
    expect(cache[keys[3]], 'huge');
    cache.clear();
    expect((cache.bytes, cache.length), (0, 0));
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
        triangles: true,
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
