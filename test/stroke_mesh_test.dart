import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/rendering/stroke_renderer.dart';

const _side = 512;

/// Lines that are hard to turn into triangles, within 100 x 100.
final Map<String, List<StrokePoint>> _shapes = {
  'wave': [
    for (var i = 0; i < 80; i++)
      _point(8 + i * 1.05, 50 + math.sin(i * 0.2) * 30, 0.6 + 0.4 * math.sin(i / 9)),
  ],
  'zigzag': [
    for (var i = 0; i < 14; i++)
      for (var s = 0; s < 6; s++)
        _point(
          i.isEven ? 12 + s * 15.0 : 87 - s * 15.0,
          10 + (i * 6 + s).toDouble(),
          1,
        ),
  ],
  'reversal': [
    for (final x in const <double>[15, 50, 85, 85, 50, 15, 60]) _point(x, 50, 1),
  ],
  'tight loops': [
    for (var i = 0; i < 160; i++)
      _point(
        15 + i * 0.42 + math.cos(i * 0.5) * 4,
        50 + math.sin(i * 0.5) * 4,
        0.9,
      ),
  ],
  'taper': [
    for (var i = 0; i < 40; i++)
      _point(12 + i * 1.9, 20 + i * 1.5, i < 20 ? i / 20 : (40 - i) / 20),
  ],
  'dot': [_point(50, 50, 1)],
  'corner': [
    for (final (x, y) in const [(15.0, 15.0), (85.0, 20.0), (20.0, 80.0), (80.0, 82.0)])
      _point(x, y, 0.8),
  ],
};

StrokePoint _point(double x, double y, double pressure) => StrokePoint(
  position: ui.Offset(x, y),
  pressure: pressure.clamp(0.0, 1.0),
  tilt: 0,
);

Stroke _stroke(
  EditorTool tool,
  List<StrokePoint> points, {
  double size = 10,
  double opacity = 1,
  double hardness = 1,
}) => Stroke.fromBrush(
  id: 's',
  brush: BrushSpec.defaults(tool).copyWith(
    size: size,
    opacity: opacity,
    hardness: hardness,
    color: const ui.Color(0xFF000000),
  ),
  seed: 3,
  points: points,
);

/// The alpha channel of [stroke] at [zoom], centred on the 100 x 100 area.
Future<Uint8List> _alpha(
  Stroke stroke,
  double zoom, {
  bool mesh = true,
  bool erase = false,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  if (erase) canvas.drawColor(const ui.Color(0xFF000000), ui.BlendMode.src);
  canvas
    ..translate(_side / 2 - 50 * zoom, _side / 2 - 50 * zoom)
    ..scale(zoom);
  StrokeRenderer.paint(canvas, stroke, pixelScale: mesh ? zoom : null);
  final picture = recorder.endRecording();
  final image = await picture.toImage(_side, _side);
  picture.dispose();
  final data = (await image.toByteData())!;
  image.dispose();
  return Uint8List.fromList([
    for (var i = 3; i < data.lengthInBytes; i += 4) data.getUint8(i),
  ]);
}

/// Signed distance to the outline of [stroke], in document units.
double Function(double x, double y) _distanceTo(Stroke stroke) {
  final coat = StrokeRenderer.coatsFor(
    tool: stroke.tool,
    color: stroke.color,
    size: stroke.size,
    opacity: 1,
    hardness: 1,
    pressureEnabled: stroke.pressureEnabled,
    tilt: 0,
  ).single;
  final points = stroke.points;
  final radii = [
    for (final point in points) math.max(0.15, coat.widthOf!(point) / 2),
  ];
  return (x, y) {
    final p = ui.Offset(x, y);
    var least = double.infinity;
    for (var i = 0; i < points.length; i++) {
      final a = points[i].position;
      least = math.min(least, (p - a).distance - radii[i]);
      if (i + 1 == points.length) break;
      final axis = points[i + 1].position - a;
      final length = axis.distance;
      final narrowing = radii[i] - radii[i + 1];
      if (length <= narrowing.abs()) continue;
      // Between the discs the outline is their common tangent.
      final unit = axis / length;
      final sine = narrowing / length;
      final cosine = math.sqrt(1 - sine * sine);
      final along = (p - a).dx * unit.dx + (p - a).dy * unit.dy;
      final across = ((p - a).dx * unit.dy - (p - a).dy * unit.dx).abs();
      final foot = along * cosine - across * sine;
      if (foot < 0 || foot > length * cosine) continue;
      least = math.min(least, across * cosine + along * sine - radii[i]);
    }
    return least;
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final MapEntry(key: name, value: points) in _shapes.entries) {
    test('zoom 4x: $name has no light seams and no steps at the edges', () async {
      for (final size in [3.0, 10.0, 22.0]) {
        const zoom = 4.0;
        final stroke = _stroke(EditorTool.ink, points, size: size);
        final alpha = await _alpha(stroke, zoom);
        final distance = _distanceTo(stroke);
        var seams = 0;
        var spikes = 0;
        var steps = 0;
        var edge = 0;
        var worst = 0;
        for (var py = 0; py < _side; py += 1) {
          for (var px = 0; px < _side; px += 1) {
            final value = alpha[py * _side + px];
            final d =
                distance(
                  (px + 0.5 - _side / 2) / zoom + 50,
                  (py + 0.5 - _side / 2) / zoom + 50,
                ) *
                zoom;
            if (d < -0.8) {
              if (value < 250) seams++;
            } else if (d > 1) {
              if (value > 6) spikes++;
            } else {
              // A smooth edge fades with the distance to the outline.
              edge++;
              final expected = (0.5 - d).clamp(0.0, 1.0) * 255;
              final off = (value - expected).abs().round();
              worst = math.max(worst, off);
              if (off > 64) steps++;
            }
          }
        }
        // ignore: avoid_print
        print(
          '$name size $size: seams $seams, spikes $spikes, '
          'steps $steps of $edge, worst $worst',
        );
        expect(seams, 0, reason: 'light pixels inside, size $size');
        expect(spikes, 0, reason: 'paint outside, size $size');
        // Where two edges meet, the distance to the nearer one is not enough.
        expect(steps, lessThan(edge * 0.02 + 1), reason: 'size $size');
      }
    });
  }

  test('meshes look like the paths they replace', () async {
    for (final tool in [EditorTool.ink, EditorTool.pencil, EditorTool.eraser]) {
      for (final (opacity, hardness) in [(1.0, 1.0), (0.5, 0.3)]) {
        for (final zoom in [0.4, 1.0, 4.0]) {
          var count = 0;
          var total = 0;
          var worst = 0;
          for (final points in _shapes.values) {
            final stroke = _stroke(
              tool,
              points,
              size: 8,
              opacity: opacity,
              hardness: hardness,
            );
            final erase = tool == EditorTool.eraser;
            final mesh = await _alpha(stroke, zoom, erase: erase);
            final path = await _alpha(stroke, zoom, erase: erase, mesh: false);
            for (var i = 0; i < mesh.length; i++) {
              final off = (mesh[i] - path[i]).abs();
              worst = math.max(worst, off);
              if (off > 8) count++;
            }
            total += mesh.length;
          }
          // ignore: avoid_print
          print(
            '${tool.name} opacity $opacity zoom $zoom: '
            'DIFF ${(count / total * 100).toStringAsFixed(3)} %, worst $worst',
          );
          expect(count / total, lessThan(0.005));
        }
      }
    }
  });

  test('edges of meshes cover pixels more exactly than paths do', () async {
    const zoom = 1.0;
    final random = math.Random(5);
    final strokes = [
      for (var i = 0; i < 40; i++)
        () {
          final x = random.nextDouble() * 400 - 150;
          final y = random.nextDouble() * 400 - 150;
          final angle = random.nextDouble() * math.pi * 2;
          return _stroke(
            i.isEven ? EditorTool.ink : EditorTool.pencil,
            [
              for (var p = 0; p < 40; p++)
                _point(
                  x + math.cos(angle) * p * 5,
                  y + math.sin(angle) * p * 5,
                  0.8,
                ),
            ],
            size: 3 + i / 4,
          );
        }(),
    ];
    var pixels = 0;
    var edge = 0;
    final over = {'mesh': 0, 'path': 0};
    final sum = {'mesh': 0, 'path': 0};
    for (final stroke in strokes) {
      final exact = await _coverage(stroke, zoom);
      final shown = {
        'mesh': await _alpha(stroke, zoom),
        'path': await _alpha(stroke, zoom, mesh: false),
      };
      pixels += exact.length;
      for (var i = 0; i < exact.length; i++) {
        if (exact[i] > 0 && exact[i] < 255) edge++;
        shown.forEach((name, image) {
          final off = (image[i] - exact[i]).abs();
          sum[name] = sum[name]! + off;
          if (off > 8) over[name] = over[name]! + 1;
        });
      }
    }
    for (final name in over.keys) {
      // ignore: avoid_print
      print(
        'DIFF $name to exact coverage: over 8 '
        '${(over[name]! / pixels * 100).toStringAsFixed(3)} % of all, '
        '${(over[name]! / edge * 100).toStringAsFixed(1)} % of edge pixels, '
        'mean at edges ${(sum[name]! / edge).toStringAsFixed(1)}',
      );
    }
    expect(over['mesh']!, lessThan(over['path']! / 2));
    expect(sum['mesh']! / edge, lessThan(8));
  });
}

/// Like [_alpha], averaged from 8 x 8 samples per pixel.
Future<Uint8List> _coverage(Stroke stroke, double zoom) async {
  const samples = 8;
  const size = _side * samples;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)
    ..scale(samples.toDouble())
    ..translate(_side / 2 - 50 * zoom, _side / 2 - 50 * zoom)
    ..scale(zoom);
  StrokeRenderer.paint(canvas, stroke);
  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  picture.dispose();
  final data = (await image.toByteData())!.buffer.asUint8List();
  image.dispose();
  final result = Uint8List(_side * _side);
  for (var y = 0; y < _side; y++) {
    for (var x = 0; x < _side; x++) {
      var sum = 0;
      for (var sy = 0; sy < samples; sy++) {
        var i = ((y * samples + sy) * size + x * samples) * 4 + 3;
        for (var sx = 0; sx < samples; sx++, i += 4) {
          sum += data[i];
        }
      }
      result[y * _side + x] = (sum / (samples * samples)).round();
    }
  }
  return result;
}
