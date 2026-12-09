import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/editor/stroke_input.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/document_renderer.dart';

const _w = 160, _h = 120;

/// Ground truth: union of discs along the densely re-sampled polyline.
Future<ui.Image> _reference(
  List<StrokePoint> pts,
  double Function(StrokePoint) radiusOf,
  double grow,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final paint = ui.Paint()
    ..isAntiAlias = true
    ..color = const ui.Color(0xFF000000);
  for (var i = 0; i < pts.length - 1; i++) {
    final a = pts[i], b = pts[i + 1];
    final d = (b.position - a.position).distance;
    final n = math.max(1, (d / 0.2).ceil());
    for (var k = 0; k <= n; k++) {
      final t = k / n;
      final r = radiusOf(a) + (radiusOf(b) - radiusOf(a)) * t;
      canvas.drawCircle(
        ui.Offset.lerp(a.position, b.position, t)!,
        r + grow,
        paint,
      );
    }
  }
  final pic = recorder.endRecording();
  final img = await pic.toImage(_w, _h);
  pic.dispose();
  return img;
}

Future<ui.Image> _render(List<StrokePoint> pts, BrushSpec brush) {
  final stroke = Stroke.fromBrush(
    id: 's',
    brush: brush,
    seed: 11,
    points: pts,
  );
  final doc = SketchDocument(
    id: 'd',
    name: 'z',
    width: _w,
    height: _h,
    background: CanvasBackground.transparentBackground,
    layers: [
      SketchLayer(
        id: 'l',
        name: 'l',
        visible: true,
        locked: false,
        opacity: 1,
        strokes: [stroke],
      ),
    ],
    activeLayerId: 'l',
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
  return DocumentRenderer.renderToImage(doc, includeBackground: false);
}

List<StrokePoint> _zigzag(BrushSpec brush, int seed, double smoothing) {
  final rnd = math.Random(seed);
  final sampler = StrokeSampler(
    smoothing: smoothing,
    spacing: brush.spacing,
    size: brush.size,
  );
  var x = 20.0, y = 30.0;
  var dir = 1.0;
  sampler.begin(ui.Offset(x, y), 0.6, 0);
  for (var i = 0; i < 40; i++) {
    // Rapid back-and-forth: short strokes with near-180 degree reversals.
    final len = 6 + rnd.nextDouble() * 50;
    final steps = 1 + rnd.nextInt(4);
    for (var s = 1; s <= steps; s++) {
      x += dir * len / steps;
      y += (rnd.nextDouble() - 0.5) * 1.5 + 0.9;
      x = x.clamp(15.0, 145.0);
      sampler.add(ui.Offset(x, y), 0.15 + 0.85 * rnd.nextDouble(), 0);
    }
    dir = -dir;
  }
  sampler.finish(ui.Offset(x, y), 0.5, 0);
  return sampler.points;
}

List<StrokePoint> _sparse() {
  const xy = [
    [20.0, 20.0, 0.9],
    [140.0, 30.0, 0.3],
    [25.0, 38.0, 1.0],
    [138.0, 52.0, 0.2],
    [30.0, 60.0, 0.8],
    [135.0, 62.0, 0.5],
  ];
  return [
    for (final e in xy)
      StrokePoint(position: ui.Offset(e[0], e[1]), pressure: e[2], tilt: 0),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cases = <String, (EditorTool, double Function(double size, double p))>{
    'pencil': (EditorTool.pencil, (s, p) => s * (0.3 + 0.7 * p)),
    'ink': (EditorTool.ink, (s, p) => s * (0.22 + 0.78 * p)),
    'marker': (EditorTool.marker, (s, p) => s),
    'highlighter': (EditorTool.highlighter, (s, p) => s),
  };

  for (final entry in cases.entries) {
    for (final smoothing in [0.0, 0.5, -1.0]) {
      test('${entry.key} zigzag smoothing=$smoothing has no spikes or gaps', () async {
        final (tool, widthFn) = entry.value;
        final brush = BrushSpec.defaults(tool).copyWith(
          size: 14,
          opacity: 1,
          hardness: 1,
          pressureEnabled: tool == EditorTool.pencil || tool == EditorTool.ink,
          tiltEnabled: false,
          color: const ui.Color(0xFF000000),
        );
        final pts = smoothing < 0
            ? _sparse() // imported/very fast input: long segments, no resampling
            : _zigzag(brush, 5, smoothing);
        double radiusOf(StrokePoint p) => widthFn(
              brush.size,
              brush.pressureEnabled ? p.pressure : 1,
            ) /
            2;

        final out = await _render(pts, brush);
        final inner = await _reference(pts, radiusOf, -1.0); // must be covered
        final outer = await _reference(pts, radiusOf, 1.5); // nothing beyond
        final o = (await out.toByteData())!;
        final i = (await inner.toByteData())!;
        final u = (await outer.toByteData())!;
        var gaps = 0, spikes = 0;
        for (var k = 3; k < _w * _h * 4; k += 4) {
          final oa = o.getUint8(k);
          if (i.getUint8(k) > 250 && oa < 160) gaps++;
          if (oa > 120 && u.getUint8(k) < 40) spikes++;
        }
        out.dispose();
        inner.dispose();
        outer.dispose();
        expect(gaps, 0, reason: 'uncovered pixels (gaps/pinches)');
        expect(spikes, 0, reason: 'pixels outside the stroke envelope (spikes)');
      });
    }
  }
}
