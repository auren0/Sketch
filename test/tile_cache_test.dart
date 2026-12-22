import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/debug_perf_metrics.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/render_budget.dart';
import 'package:sketch/src/editor/tile_cache.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

Future<Uint8List> _pixels(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TileCacheManager enforces LRU memory limit', () {
    final manager = TileCacheManager();
    final state = manager.stateFor('layer-1');
    final grid = manager.ensureCurrentGrid(
      state,
      scale: 1,
      rotation: 0,
      dpr: 1,
      origin: ui.Offset.zero,
    );
    const maxBytes = 3 * 1024 * 1024; // 3 tiles max (512x512x4 = 1MB each)
    const bounds = ui.Rect.fromLTWH(0, 0, 4096, 4096);

    for (var tx = 0; tx < 6; tx++) {
      manager.beginFrame();
      manager.bakeTile(
        state,
        grid,
        TileCoord(tx, 0),
        const [],
        docBounds: bounds,
        maxBytes: maxBytes,
      );
      expect(manager.totalBytes, lessThanOrEqualTo(maxBytes));
      expect(manager.tileCount, lessThanOrEqualTo(3));
    }

    // Oldest tiles (0, 1, 2) evicted; newest (3, 4, 5) remain.
    expect(manager.getTile(grid, const TileCoord(0, 0)), isNull);
    expect(manager.getTile(grid, const TileCoord(5, 0)), isNotNull);
    manager.clearAll();
    expect(manager.totalBytes, 0);
  });

  test('a full cache keeps the tiles on screen while panning', () {
    final manager = TileCacheManager();
    const bounds = ui.Rect.fromLTWH(0, 0, 4096, 4096);
    TileGrid gridOf(String id) => manager.ensureCurrentGrid(
      manager.stateFor(id),
      scale: 1,
      rotation: 0,
      dpr: 1,
      origin: ui.Offset.zero,
    );
    bool bake(String id, int tx) =>
        manager.bakeTile(
          manager.stateFor(id),
          gridOf(id),
          TileCoord(tx, 0),
          const [],
          docBounds: bounds,
          maxBytes: 3 * 1024 * 1024,
          keepRecent: true,
        ) !=
        null;

    manager.beginFrame();
    expect(bake('a', 0), isTrue);
    expect(bake('b', 0), isTrue);
    expect(bake('c', 0), isTrue);
    // The next frame reaches layer d before a, b and c were touched again.
    manager.beginFrame();
    expect(bake('d', 0), isFalse);
    expect(manager.getTile(gridOf('a'), const TileCoord(0, 0)), isNotNull);

    // Tiles that left the screen make room.
    for (var i = 0; i < 6; i++) {
      manager.beginFrame();
      manager.getTile(gridOf('a'), const TileCoord(0, 0));
    }
    expect(bake('d', 0), isTrue);
    expect(manager.getTile(gridOf('a'), const TileCoord(0, 0)), isNotNull);
    manager.clearAll();
  });

  test('dirty-tile incremental commit matches vector export (ink, eraser, alphaLock)', () async {
    final doc = SketchDocument.blank(name: 'TileFidelity', width: 300, height: 300);
    final controller = DrawingController(
      document: doc,
      budget: RenderBudget.select(web: true, platform: TargetPlatform.windows),
    )
      ..devicePixelRatio = 1.0
      ..setViewSize(const ui.Size(300, 300));
    addTearDown(controller.dispose);
    controller.resetZoom();

    Future<Uint8List> renderView() async {
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec);
      final vp = controller.viewport;
      canvas
        ..translate(vp.origin.dx, vp.origin.dy)
        ..scale(vp.scale);
      controller.paintLayer(
        canvas,
        controller.document.layers.single,
        viewSpace: true,
      );
      return _pixels(rec.endRecording().toImageSync(300, 300));
    }

    // Seed tiles on initial empty paint.
    await renderView();
    final initialRebuilds = controller.cacheRebuildCount;

    controller.setTool(EditorTool.ink);
    controller.setBrushSize(12);
    controller.setColor(const ui.Color(0xFF1F4E79));
    for (var i = 0; i < 6; i++) {
      final y = 30.0 + i * 40.0;
      controller.beginStroke(ui.Offset(20, y));
      controller.extendStroke(ui.Offset(150, y + 15));
      controller.endStroke(documentPoint: ui.Offset(280, y));
    }

    // Eraser stroke across the middle.
    controller.setTool(EditorTool.eraser);
    controller.setBrushSize(20);
    controller.beginStroke(const ui.Offset(150, 20));
    controller.extendStroke(const ui.Offset(150, 150));
    controller.endStroke(documentPoint: const ui.Offset(150, 280));

    // Alpha-lock stroke (atop) painted over existing ink.
    controller.toggleAlphaLock(controller.document.layers.single.id);
    controller.setTool(EditorTool.ink);
    controller.setBrushSize(24);
    controller.setColor(const ui.Color(0xFFE53935));
    controller.beginStroke(const ui.Offset(40, 40));
    controller.extendStroke(const ui.Offset(160, 160));
    controller.endStroke(documentPoint: const ui.Offset(260, 260));

    final actual = await renderView();
    final expected = await _pixels(
      await DocumentRenderer.renderToImage(
        controller.document,
        includeBackground: false,
      ),
    );
    expect(controller.cacheRebuildCount, initialRebuilds);

    var differing = 0;
    for (var i = 0; i < expected.length; i += 4) {
      final diffA = (actual[i + 3] - expected[i + 3]).abs();
      final diffR = (actual[i] - expected[i]).abs();
      if (diffA > 8 || (expected[i + 3] > 20 && diffR > 12)) {
        differing++;
      }
    }
    expect(differing, lessThan(300 * 300 * 0.005));
  });

  test('progressive zoom re-bake converges to crisp new-scale tiles', () async {
    final strokes = List.generate(
      70,
      (i) => Stroke.fromBrush(
        id: 's-$i',
        brush: BrushSpec.defaults(EditorTool.ink).copyWith(size: 3),
        seed: i + 1,
        points: [
          StrokePoint(position: ui.Offset(20, 20.0 + i * 3), pressure: 1, tilt: 0),
          StrokePoint(position: ui.Offset(380, 40.0 + i * 3), pressure: 1, tilt: 0),
        ],
      ),
    );
    final blank = SketchDocument.blank(name: 'ZoomTiles', width: 400, height: 300);
    final doc = blank.withLayer(blank.layers.single.copyWith(strokes: strokes));

    final controller = DrawingController(document: doc)
      ..devicePixelRatio = 2.0
      ..setViewSize(const ui.Size(400, 300));
    addTearDown(controller.dispose);
    controller.resetZoom();
    await Future<void>.delayed(const Duration(milliseconds: 450));

    void paintOnce() {
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec);
      final vp = controller.viewport;
      canvas
        ..scale(controller.devicePixelRatio)
        ..translate(vp.origin.dx, vp.origin.dy)
        ..scale(vp.scale);
      controller.paintLayer(canvas, controller.document.layers.single, viewSpace: true);
      rec.endRecording().dispose();
    }

    paintOnce();
    final bytesBeforeZoom = controller.tileCacheBytes;
    expect(bytesBeforeZoom, greaterThan(0));

    controller.zoomAt(const ui.Offset(200, 150), 2.5);
    // Mid-gesture paints fallback without crashing or baking full new set.
    paintOnce();

    // After settle, progressive re-bake completes and releases fallback tiles.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    paintOnce();
    expect(controller.tileCacheCount, greaterThan(0));
    expect(controller.tileCacheBytes, lessThanOrEqualTo(controller.renderBudget.maxTileCacheBytes));
  });

  test('multi-layer paintDocumentLayers with group buffers matches DocumentRenderer', () async {
    final layers = List.generate(5, (l) {
      final strokes = List.generate(
        20,
        (i) => Stroke.fromBrush(
          id: 'm-$l-$i',
          brush: BrushSpec.defaults(EditorTool.ink).copyWith(
            size: 6,
            color: ui.Color.fromARGB(255, (l * 45) % 255, (i * 11) % 255, 160),
          ),
          seed: l * 100 + i,
          points: [
            StrokePoint(position: ui.Offset(20, 20.0 + i * 10 + l * 3), pressure: 1, tilt: 0),
            StrokePoint(position: ui.Offset(280, 40.0 + i * 10 + l * 3), pressure: 1, tilt: 0),
          ],
        ),
      );
      if (l == 2) {
        strokes.add(
          Stroke.fromBrush(
            id: 'm-eraser',
            brush: BrushSpec.defaults(EditorTool.eraser).copyWith(size: 24),
            seed: 999,
            points: const [
              StrokePoint(position: ui.Offset(150, 20), pressure: 1, tilt: 0),
              StrokePoint(position: ui.Offset(150, 260), pressure: 1, tilt: 0),
            ],
          ),
        );
      }
      return SketchLayer(
        id: 'layer-$l',
        name: 'Layer $l',
        visible: true,
        locked: false,
        opacity: l == 3 ? 0.65 : 1.0,
        blendMode: l == 4 ? LayerBlendMode.multiply : LayerBlendMode.normal,
        strokes: strokes,
      );
    });
    final doc = SketchDocument(
      id: 'multi',
      name: 'Multi',
      width: 300,
      height: 300,
      background: CanvasBackground.solidWhite,
      layers: layers,
      activeLayerId: layers[2].id,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );
    final controller = DrawingController(
      document: doc,
      budget: RenderBudget.select(web: true, platform: TargetPlatform.windows),
    )
      ..devicePixelRatio = 1.0
      ..setViewSize(const ui.Size(300, 300));
    addTearDown(controller.dispose);
    controller.resetZoom();
    await Future<void>.delayed(const Duration(milliseconds: 450));

    Future<Uint8List> paintGrouped() async {
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec);
      final vp = controller.viewport;
      canvas.drawRect(doc.bounds, ui.Paint()..color = doc.background.color);
      canvas
        ..translate(vp.origin.dx, vp.origin.dy)
        ..scale(vp.scale);
      controller.paintDocumentLayers(canvas);
      return _pixels(rec.endRecording().toImageSync(300, 300));
    }

    // First pass warms per-layer tiles; second pass builds and draws group buffers.
    await paintGrouped();
    final actual = await paintGrouped();
    final expected = await _pixels(
      await DocumentRenderer.renderToImage(doc, includeBackground: true),
    );

    var worst = 0;
    var overTol = 0;
    for (var i = 0; i < expected.length; i++) {
      final d = (actual[i] - expected[i]).abs();
      if (d > worst) worst = d;
      if (d > 3) overTol++;
    }
    expect(worst, lessThanOrEqualTo(10));
    expect(overTol, lessThan(300 * 300 * 4 * 0.005));
  });

  test('panning bakes the tiles that scroll into view only once', () async {
    final blank = SketchDocument.blank(name: 'Pan', width: 2000, height: 400);
    final doc = blank.withLayer(
      blank.layers.single.copyWith(
        strokes: [
          for (var i = 0; i < 80; i++)
            Stroke.fromBrush(
              id: 'p-$i',
              brush: BrushSpec.defaults(EditorTool.ink),
              seed: i + 1,
              points: [
                for (final x in const [10.0, 1000.0, 1990.0])
                  StrokePoint(
                    position: ui.Offset(x, 10.0 + i * 4),
                    pressure: 1,
                    tilt: 0,
                  ),
              ],
            ),
        ],
      ),
    );
    final controller = DrawingController(document: doc)
      ..setViewSize(const ui.Size(500, 400));
    addTearDown(controller.dispose);
    controller
      ..resetZoom()
      ..panBy(ui.Offset(-controller.viewport.origin.dx, 0));
    await Future<void>.delayed(const Duration(milliseconds: 450));

    Future<Uint8List> paint() {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)
        ..translate(controller.viewport.origin.dx, controller.viewport.origin.dy)
        ..scale(controller.viewport.scale);
      controller.paintDocumentLayers(canvas);
      return _pixels(recorder.endRecording().toImageSync(500, 400));
    }

    await paint();
    controller.panBy(const ui.Offset(-600, 0));
    final moving = await paint();
    RenderCounters.reset();
    controller.panBy(const ui.Offset(-1, 0));
    await paint();
    controller.panBy(const ui.Offset(1, 0));
    final again = await paint();
    expect(RenderCounters.strokes, 0, reason: 'tiles must be reused');
    expect(again, moving);

    // Tiles baked mid-gesture are the ones a settled view shows.
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(await paint(), moving);
  });
}
