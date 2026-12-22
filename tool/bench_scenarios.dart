// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/render_budget.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';
import 'package:sketch/src/rendering/stroke_renderer.dart';

const ui.Size _viewSize = ui.Size(1280, 800);
const int _docW = 1600;
const int _docH = 1200;

/// Creates [count] strokes overlapping inside a 320x320 region near canvas center.
List<Stroke> _overlappingStrokes(
  int count, {
  required EditorTool Function(int index) toolOf,
  int pointsPerStroke = 40,
  double size = 6.0,
  double? opacityOverride,
  double? hardnessOverride,
  bool spread = false,
}) {
  final rng = math.Random(42);
  final out = <Stroke>[];
  for (var i = 0; i < count; i++) {
    final tool = toolOf(i);
    final baseSpec = BrushSpec.defaults(tool);
    final spec = baseSpec.copyWith(
      size: size,
      opacity: opacityOverride ?? baseSpec.opacity,
      hardness: hardnessOverride ?? baseSpec.hardness,
    );
    final cx = spread ? 100 + rng.nextDouble() * 1400 : 640 + rng.nextDouble() * 320;
    final cy = spread ? 100 + rng.nextDouble() * 1000 : 440 + rng.nextDouble() * 320;
    final angle = rng.nextDouble() * math.pi * 2;
    final len = 120.0 + rng.nextDouble() * 140.0;
    final pts = <StrokePoint>[];
    for (var p = 0; p < pointsPerStroke; p++) {
      final t = p / (pointsPerStroke - 1);
      final x = (cx + math.cos(angle) * (t - 0.5) * len + math.sin(t * 9 + i) * 14)
          .clamp(20.0, _docW - 20.0);
      final y = (cy + math.sin(angle) * (t - 0.5) * len + math.cos(t * 7 + i) * 14)
          .clamp(20.0, _docH - 20.0);
      pts.add(
        StrokePoint(
          position: ui.Offset(x, y),
          pressure: 0.35 + 0.65 * math.sin(t * math.pi).abs(),
          tilt: 0.15,
        ),
      );
    }
    out.add(
      Stroke.fromBrush(
        id: 's-$i',
        brush: spec,
        seed: i + 1,
        points: pts,
      ),
    );
  }
  return out;
}

/// Counts exact discs emitted by StrokeRenderer's variable-width disc-chain algorithm.
int _estimateDiscCount(Stroke stroke) {
  if (stroke.tool != EditorTool.ink &&
      stroke.tool != EditorTool.pencil &&
      stroke.tool != EditorTool.eraser) {
    return 0;
  }
  const discSpacingFactor = 0.3;
  const minDiscSpacing = 0.3;
  const maxDiscsPerSeg = 64;

  var ovals = 2; // start + end
  ui.Offset? prevDir;
  var carried = 0.0;
  final pts = stroke.points;
  for (var i = 0; i < pts.length - 1; i++) {
    final a = pts[i].position;
    final b = pts[i + 1].position;
    final delta = b - a;
    final dist = delta.distance;
    if (dist <= 0.0001) continue;
    final dir = delta / dist;
    final rA = math.max(0.15, stroke.size * (0.25 + 0.75 * pts[i].pressure) / 2);
    final rB = math.max(0.15, stroke.size * (0.25 + 0.75 * pts[i + 1].pressure) / 2);
    if (prevDir != null && prevDir.dx * dir.dx + prevDir.dy * dir.dy < 0.999) {
      ovals++;
      carried = 0;
    }
    prevDir = dir;
    final spacing = math.max(minDiscSpacing, discSpacingFactor * math.min(rA, rB));
    if (dist / spacing > maxDiscsPerSeg) {
      ovals += 2;
      carried = 0;
      continue;
    }
    var along = spacing - carried;
    var emitted = false;
    while (along < dist) {
      ovals++;
      emitted = true;
      along += spacing;
    }
    carried = emitted ? dist - (along - spacing) : carried + dist;
  }
  // Soft halo doubles variable passes when hardness < 0.97
  final hasHalo = (1 - stroke.hardness) > 0.03;
  return hasHalo ? ovals * 2 : ovals;
}

class _TimingSummary {
  _TimingSummary(List<double> values) {
    if (values.isEmpty) {
      avg = p95 = max = 0;
      return;
    }
    final sorted = List<double>.of(values)..sort();
    avg = sorted.reduce((a, b) => a + b) / sorted.length;
    p95 = sorted[((sorted.length - 1) * 0.95).floor()];
    max = sorted.last;
  }

  late final double avg;
  late final double p95;
  late final double max;

  @override
  String toString() =>
      'avg=${avg.toStringAsFixed(2)}ms p95=${p95.toStringAsFixed(2)}ms max=${max.toStringAsFixed(2)}ms';
}

/// Renders one complete editor frame into a real physical-pixel image and
/// returns `(recordMs, rasterMs)`.
({double recordMs, double rasterMs}) _renderEditorFrame(
  DrawingController controller, {
  required double dpr,
}) {
  final swRecord = Stopwatch()..start();
  final viewport = controller.viewport;
  final document = controller.document;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..scale(dpr)
    ..clipRect(ui.Offset.zero & _viewSize)
    ..translate(viewport.origin.dx, viewport.origin.dy)
    ..rotate(viewport.rotation)
    ..scale(viewport.scale)
    ..clipRect(document.bounds);

  if (!document.background.transparent) {
    canvas.drawRect(
      document.bounds,
      ui.Paint()..color = document.background.color,
    );
  }
  final group = DocumentRenderer.isolatesLayers(document);
  if (kDebugMode) controller.debugBeginFrame();
  if (group) canvas.saveLayer(document.bounds, ui.Paint());
  controller.paintDocumentLayers(canvas);
  if (group) canvas.restore();
  final picture = recorder.endRecording();
  swRecord.stop();

  final swRaster = Stopwatch()..start();
  final img = picture.toImageSync(
    (_viewSize.width * dpr).round(),
    (_viewSize.height * dpr).round(),
  );
  swRaster.stop();
  picture.dispose();
  img.dispose();

  return (
    recordMs: swRecord.elapsedMicroseconds / 1000.0,
    rasterMs: swRaster.elapsedMicroseconds / 1000.0,
  );
}

SketchDocument _makeMultiLayerDoc({
  required int layerCount,
  required int totalStrokes,
  bool translucent = false,
}) {
  final perLayer = math.max(1, totalStrokes ~/ layerCount);
  final layers = <SketchLayer>[];
  for (var l = 0; l < layerCount; l++) {
    final strokes = _overlappingStrokes(
      perLayer,
      toolOf: (i) {
        final m = (i + l) % 3;
        return m == 0
            ? EditorTool.pencil
            : m == 1
            ? EditorTool.ink
            : EditorTool.marker;
      },
    );
    layers.add(
      SketchLayer(
        id: 'layer-$l',
        name: 'Layer $l',
        visible: true,
        locked: false,
        opacity: translucent && l > 0 ? 0.75 : 1.0,
        blendMode: translucent && l == layerCount - 1 && layerCount > 1
            ? LayerBlendMode.multiply
            : LayerBlendMode.normal,
        strokes: List<Stroke>.unmodifiable(strokes),
      ),
    );
  }
  return SketchDocument(
    id: 'bench-$layerCount-$totalStrokes',
    name: 'Bench',
    width: _docW,
    height: _docH,
    background: CanvasBackground.solidWhite,
    layers: layers,
    activeLayerId: layers.last.id,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Step 3: Measure stroke geometry, overpainting, zoom, layers, autosave',
    () async {
    print('=== BENCHMARK START (platform=${kIsWeb ? "web" : "vm"}, view=${_viewSize.width.toInt()}x${_viewSize.height.toInt()}) ===');

    // -------------------------------------------------------------------------
    // 1. Stroke Geometry & Rasterization Micro-breakdown (300 strokes)
    // -------------------------------------------------------------------------
    print('\n--- [1] Stroke Geometry & Raster Cost (300 overlapping strokes, 40 pts each) ---');
    final cases = <({String name, EditorTool tool, double? opacity, double? hardness, bool spread})>[
      (name: 'pencil_overlap', tool: EditorTool.pencil, opacity: null, hardness: null, spread: false),
      (name: 'ink_overlap', tool: EditorTool.ink, opacity: null, hardness: null, spread: false),
      (name: 'ink_semi_0.6_saveLayer', tool: EditorTool.ink, opacity: 0.6, hardness: null, spread: false),
      (name: 'ink_hard_noHalo', tool: EditorTool.ink, opacity: 1.0, hardness: 1.0, spread: false),
      (name: 'marker_overlap', tool: EditorTool.marker, opacity: null, hardness: null, spread: false),
      (name: 'pencil_spread', tool: EditorTool.pencil, opacity: null, hardness: null, spread: true),
    ];

    for (final c in cases) {
      final strokes = _overlappingStrokes(
        300,
        toolOf: (_) => c.tool,
        opacityOverride: c.opacity,
        hardnessOverride: c.hardness,
        spread: c.spread,
      );
      var totalOvals = 0;
      var totalGrain = 0;
      for (final s in strokes) {
        totalOvals += _estimateDiscCount(s);
        if (s.tool == EditorTool.pencil) totalGrain += (s.points.length / 2).ceil();
      }

      // Measure Stroke.bounds cost
      final swBounds = Stopwatch()..start();
      for (final s in strokes) {
        s.bounds;
      }
      swBounds.stop();

      // Measure Picture recording (Dart CPU + Path building)
      final swRec = Stopwatch()..start();
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec);
      for (final s in strokes) {
        StrokeRenderer.paint(canvas, s);
      }
      final pic = rec.endRecording();
      swRec.stop();

      // Measure Skia rasterization into 1280x800 (DPR 1) and 2560x1600 (DPR 2)
      final swRas1 = Stopwatch()..start();
      final img1 = pic.toImageSync(1280, 800);
      swRas1.stop();
      img1.dispose();

      final swRas2 = Stopwatch()..start();
      final rec2 = ui.PictureRecorder();
      final c2 = ui.Canvas(rec2)..scale(2.0);
      c2.drawPicture(pic);
      final pic2 = rec2.endRecording();
      final img2 = pic2.toImageSync(2560, 1600);
      swRas2.stop();
      img2.dispose();
      pic2.dispose();
      pic.dispose();

      print(
        'GEO ${c.name.padRight(24)} | ovals/stroke=${(totalOvals / 300).round().toString().padLeft(4)} '
        '(total=$totalOvals, grain=$totalGrain) | '
        'record=${(swRec.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms | '
        'raster@1x=${(swRas1.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms | '
        'raster@2x=${(swRas2.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms | '
        'bounds=${(swBounds.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms',
      );
    }

    // -------------------------------------------------------------------------
    // 2. Scenario (a): Drawing 320 overlapping strokes (Desktop vs Web budget)
    // -------------------------------------------------------------------------
    print('\n--- [2] Scenario (a): Progressive drawing 320 overlapping strokes (pencil/ink/marker) ---');
    for (final mode in kIsWeb
        ? const [
            (label: 'web_dpr1', web: true, dpr: 1.0),
            (label: 'web_dpr2', web: true, dpr: 2.0),
          ]
        : const [
            (label: 'desktop_dpr1', web: false, dpr: 1.0),
            (label: 'desktop_dpr2', web: false, dpr: 2.0),
            (label: 'web_budget_dpr1', web: true, dpr: 1.0),
            (label: 'web_budget_dpr2', web: true, dpr: 2.0),
          ]) {
      final doc = SketchDocument.blank(name: 'Overpaint', width: _docW, height: _docH);
      final ctrl = DrawingController(
        document: doc,
        budget: RenderBudget.select(web: mode.web, platform: TargetPlatform.windows),
      )
        ..devicePixelRatio = mode.dpr
        ..setViewSize(_viewSize);
      ctrl.fitToView();

      final frameRecEarly = <double>[];
      final frameRasEarly = <double>[];
      final frameRecLate = <double>[];
      final frameRasLate = <double>[];
      final commitMs = <double>[];
      final tools = [EditorTool.pencil, EditorTool.ink, EditorTool.marker];

      // Draw 320 overlapping strokes in the same 300x300 area
      for (var s = 0; s < 320; s++) {
        ctrl.setTool(tools[s % 3]);
        final cx = 640.0 + (s * 37 % 260);
        final cy = 440.0 + (s * 53 % 260);
        ctrl.beginStroke(ui.Offset(cx, cy), pressure: 0.7);
        for (var p = 1; p <= 20; p++) {
          final x = cx + p * 7.0;
          final y = cy + math.sin(p * 0.5 + s) * 18.0;
          ctrl.extendStroke(ui.Offset(x, y), pressure: 0.4 + 0.5 * (p / 20));
          // Sample live frames during early (strokes 5..14) and late (strokes 300..319)
          final sampleFrame = (s >= 5 && s < 15 && p % 4 == 0) ||
              (s >= 300 && s < 320 && p % 4 == 0);
          if (sampleFrame) {
            final res = _renderEditorFrame(ctrl, dpr: mode.dpr);
            if (s < 15) {
              frameRecEarly.add(res.recordMs);
              frameRasEarly.add(res.rasterMs);
            } else {
              frameRecLate.add(res.recordMs);
              frameRasLate.add(res.rasterMs);
            }
          }
        }
        final swCommit = Stopwatch()..start();
        ctrl.endStroke(documentPoint: ui.Offset(cx + 145, cy));
        swCommit.stop();
        commitMs.add(swCommit.elapsedMicroseconds / 1000.0);
        // Paint settled/post-commit frame on stroke 319
        if (s == 319) {
          _renderEditorFrame(ctrl, dpr: mode.dpr);
        }
      }

      final snap = ctrl.debugPerfSnapshot();
      final totalLate = [
        for (var i = 0; i < frameRecLate.length; i++) frameRecLate[i] + frameRasLate[i],
      ];
      print(
        'OVERPAINT ${mode.label.padRight(16)} | '
        'earlyRec=${_TimingSummary(frameRecEarly)} | '
        'lateRec=${_TimingSummary(frameRecLate)} | '
        'lateRas=${_TimingSummary(frameRasLate)} | '
        'lateTot=${_TimingSummary(totalLate)} | '
        'commit=${_TimingSummary(commitMs)} | '
        'rebuilds=${ctrl.cacheRebuildCount} bakes=${snap?.bakeCount} '
        'snaps=${snap?.snapshotBuildCount} path=${snap?.renderPath} '
        'cacheMB=${((snap?.totalCacheBytes ?? 0) / (1024 * 1024)).toStringAsFixed(1)}',
      );
      ctrl.dispose();
    }

    // -------------------------------------------------------------------------
    // 3. Scenario (b): Repeated Zoom 1x-4x + Pan on 350 overlapping strokes
    // -------------------------------------------------------------------------
    print('\n--- [3] Scenario (b): Zoom 1x-4x + Pan (350 overlapping strokes) ---');
    for (final mode in kIsWeb
        ? const [
            (label: 'web_dpr1', web: true, dpr: 1.0),
            (label: 'web_dpr2', web: true, dpr: 2.0),
          ]
        : const [
            (label: 'desktop_dpr1', web: false, dpr: 1.0),
            (label: 'desktop_dpr2', web: false, dpr: 2.0),
            (label: 'web_budget_dpr1', web: true, dpr: 1.0),
            (label: 'web_budget_dpr2', web: true, dpr: 2.0),
          ]) {
      final doc = _makeMultiLayerDoc(layerCount: 1, totalStrokes: 350);
      final ctrl = DrawingController(
        document: doc,
        budget: RenderBudget.select(web: mode.web, platform: TargetPlatform.windows),
      )
        ..devicePixelRatio = mode.dpr
        ..setViewSize(_viewSize);
      ctrl.fitToView();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      // Initial warm frame
      _renderEditorFrame(ctrl, dpr: mode.dpr);
      ctrl.resetDebugPerfCounters();

      final recTimes = <double>[];
      final rasTimes = <double>[];
      final totTimes = <double>[];
      final center = _viewSize.center(ui.Offset.zero);

      // 20 frames: zoom 1x -> 4x -> 1x with pan
      for (var f = 0; f < 20; f++) {
        final factor = f < 10 ? 1.1487 : 1 / 1.1487; // ~4x peak
        ctrl.zoomAt(center, factor);
        ctrl.panBy(ui.Offset(f < 10 ? 8 : -8, f < 10 ? 6 : -6));
        final res = _renderEditorFrame(ctrl, dpr: mode.dpr);
        recTimes.add(res.recordMs);
        rasTimes.add(res.rasterMs);
        totTimes.add(res.recordMs + res.rasterMs);
      }

      // Wait for quality refresh timer (350ms) and measure settled frame
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final settled = _renderEditorFrame(ctrl, dpr: mode.dpr);
      final snap = ctrl.debugPerfSnapshot();

      print(
        'ZOOM_PAN ${mode.label.padRight(16)} | '
        'gestureRec=${_TimingSummary(recTimes)} | '
        'gestureRas=${_TimingSummary(rasTimes)} | '
        'gestureTot=${_TimingSummary(totTimes)} | '
        'settled=(rec:${settled.recordMs.toStringAsFixed(2)}ms ras:${settled.rasterMs.toStringAsFixed(2)}ms) | '
        'H/M=${snap?.cacheHits}/${snap?.cacheMisses} path=${snap?.renderPath} '
        'cacheMB=${((snap?.totalCacheBytes ?? 0) / (1024 * 1024)).toStringAsFixed(1)}',
      );
      ctrl.dispose();
    }

    // -------------------------------------------------------------------------
    // 4. Scenario (c): 1, 5, and 10 layers (300 total strokes, opaque & translucent)
    // -------------------------------------------------------------------------
    print('\n--- [4] Scenario (c): 1, 5, 10 layers (300 strokes total) ---');
    for (final web in kIsWeb ? const [true] : const [false, true]) {
      for (final layers in [1, 5, 10]) {
        for (final translucent in [false, true]) {
          if (layers == 1 && translucent) continue;
          final doc = _makeMultiLayerDoc(
            layerCount: layers,
            totalStrokes: 300,
            translucent: translucent,
          );
          const dpr = 2.0;
          final ctrl = DrawingController(
            document: doc,
            budget: RenderBudget.select(web: web, platform: TargetPlatform.windows),
          )
            ..devicePixelRatio = dpr
            ..setViewSize(_viewSize);
          ctrl.fitToView();
          await Future<void>.delayed(const Duration(milliseconds: 400));
          // Warmup
          _renderEditorFrame(ctrl, dpr: dpr);

          // Live drawing (8 frames)
          final drawTot = <double>[];
          ctrl.setTool(EditorTool.ink);
          ctrl.beginStroke(const ui.Offset(700, 500));
          for (var p = 1; p <= 8; p++) {
            ctrl.extendStroke(ui.Offset(700 + p * 12.0, 500 + p * 6.0));
            final r = _renderEditorFrame(ctrl, dpr: dpr);
            drawTot.add(r.recordMs + r.rasterMs);
          }
          ctrl.endStroke();

          // Zoom 1x->3x (8 frames)
          final zoomTot = <double>[];
          final center = _viewSize.center(ui.Offset.zero);
          for (var f = 0; f < 8; f++) {
            ctrl.zoomAt(center, 1.15);
            final r = _renderEditorFrame(ctrl, dpr: dpr);
            zoomTot.add(r.recordMs + r.rasterMs);
          }
          await Future<void>.delayed(const Duration(milliseconds: 400));
          final settle = _renderEditorFrame(ctrl, dpr: dpr);
          final snap = ctrl.debugPerfSnapshot();

          final tag = '${web ? "web" : "desk"}_${layers}L_${translucent ? "blend" : "norm"}';
          print(
            'LAYERS ${tag.padRight(16)} | '
            'drawTot=${_TimingSummary(drawTot)} | '
            'zoomTot=${_TimingSummary(zoomTot)} | '
            'settle=${(settle.recordMs + settle.rasterMs).toStringAsFixed(2)}ms | '
            'path=${snap?.renderPath} '
            'cacheMB=${((snap?.totalCacheBytes ?? 0) / (1024 * 1024)).toStringAsFixed(1)} '
            'H/M=${snap?.cacheHits}/${snap?.cacheMisses}',
          );
          ctrl.dispose();
        }
      }
    }

    // -------------------------------------------------------------------------
    // 5. Autosave serialization cost on UI thread
    // -------------------------------------------------------------------------
    print('\n--- [5] Autosave serialization cost (toJson + jsonEncode) ---');
    for (final count in [300, 600, 1000]) {
      final doc = _makeMultiLayerDoc(layerCount: 5, totalStrokes: count);
      final swToJson1 = Stopwatch()..start();
      final map1 = doc.toJson();
      swToJson1.stop();

      // Second call uses Expando _packedPoints cache
      final swToJson2 = Stopwatch()..start();
      final map2 = doc.toJson();
      swToJson2.stop();

      final swEncode = Stopwatch()..start();
      final jsonStr = jsonEncode(map2);
      swEncode.stop();

      print(
        'AUTOSAVE strokes=${count.toString().padLeft(4)} (${count * 40} pts) | '
        'toJson(cold)=${(swToJson1.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms | '
        'toJson(warm)=${(swToJson2.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms | '
        'jsonEncode=${(swEncode.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms | '
        'sizeKB=${(jsonStr.length / 1024).toStringAsFixed(1)}KB '
        '(mapKeys=${map1.length})',
      );
    }

    print('\n=== BENCHMARK COMPLETE ===');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
