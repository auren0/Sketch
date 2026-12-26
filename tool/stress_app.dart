// ignore_for_file: avoid_print

/// Runs the editor stress test on its own, without touching saved projects:
///
///     flutter run --profile -d windows -t tool/stress_app.dart
///     flutter build web --profile --wasm -t tool/stress_app.dart
///
/// It first times single GPU operations (tile bakes per brush, candidate
/// primitives), then runs the same test as the "Stress test" button of the
/// PERF overlay. `--dart-define=STRESS_MICRO=false` skips the first part,
/// `--dart-define=STRESS_MEMORY_STROKES=0` the check that hundreds of long
/// strokes fit into memory and `--dart-define=STRESS_EDITOR=false` the last.
/// `STRESS_NAV` replaces the last part by zoom and pan tests of given sizes.
/// `STRESS_GROUPS=true` puts the layers of those into a group with masks.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/editor/perf_report_sink.dart';
import 'package:sketch/src/editor/perf_stress.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/stroke.dart';
import 'package:sketch/src/platform/device_memory.dart';
import 'package:sketch/src/rendering/document_renderer.dart';
import 'package:sketch/src/rendering/stroke_renderer.dart';
import 'package:sketch/src/ui/drawing_page.dart';

const bool _micro = bool.fromEnvironment('STRESS_MICRO', defaultValue: true);

/// Strokes per tile.
const int _microMax = int.fromEnvironment(
  'STRESS_MICRO_MAX',
  defaultValue: 300,
);

/// Long pencil strokes of the memory test. As paths they take some 2.7 MB each
/// of the 2 GB that skwasm can use.
const int _memoryStrokes = int.fromEnvironment(
  'STRESS_MEMORY_STROKES',
  defaultValue: 700,
);
const bool _editor = bool.fromEnvironment('STRESS_EDITOR', defaultValue: true);

/// Times only zooming and panning, for drawings of these many strokes, as in
/// `--dart-define=STRESS_NAV=40,200,1500`.
const String _navigationSizes = String.fromEnvironment('STRESS_NAV');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    MaterialApp(
      home: DrawingPage(
        project: SketchDocument.blank(name: 'Stress'),
        onChanged: (_) async {},
        onDiagnosticsReady: (controller) => unawaited(_run(controller)),
      ),
    ),
  );
}

Future<void> _run(DrawingController controller) async {
  await Future<void>.delayed(const Duration(seconds: 1));
  final report = StringBuffer();
  void line(String text) {
    report.writeln(text);
    print('[Stress] $text');
  }

  try {
    if (_micro) await _runMicro(line);
    StrokeRenderer.maxCacheBytes =
        controller.renderBudget.maxGeometryCacheBytes;
    if (_memoryStrokes > 0) await _runMemory(controller, line);
    if (_navigationSizes.isNotEmpty) {
      for (final size in _navigationSizes.split(',')) {
        final config = StressConfig(
          documentStrokes: int.parse(size),
          layerCounts: const [3],
          brushPhases: false,
        );
        report.write(await StressRunner(controller, config: config).run());
      }
    } else if (_editor) {
      report.write(await StressRunner(controller).run());
    }
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final path = await savePerfReport('sketch_stress_$stamp.txt', '$report');
    print('[Stress] saved $path');
  } catch (error, stack) {
    print('[Stress] failed: $error\n$stack');
  }
  print('[Stress] DONE');
}

/// Opens, exports, samples and previews a drawing of many long strokes.
Future<void> _runMemory(
  DrawingController controller,
  void Function(String) line,
) async {
  final blank = SketchDocument.blank(name: 'Memory', width: 1920, height: 1080);
  final document = blank.withLayer(
    blank.layers.single.copyWith(
      strokes: [
        for (var i = 0; i < _memoryStrokes; i++) _stroke(EditorTool.pencil, i),
      ],
    ),
  );
  final clock = Stopwatch()..start();
  final times = <String>[];
  void lap(String name) {
    times.add('$name=${clock.elapsedMilliseconds}ms');
    clock.reset();
  }

  controller
    ..loadDocument(document)
    ..resetZoom();
  do {
    await Future<void>.delayed(const Duration(milliseconds: 4));
  } while (!controller.isViewSettled);
  lap('open');
  final image = await DocumentRenderer.renderToImage(document, pixelRatio: 2);
  await image.toByteData();
  image.dispose();
  lap('export 2x');
  await DocumentRenderer.samplePixel(document, const Offset(200, 200));
  lap('eyedropper');
  final recorder = ui.PictureRecorder();
  DocumentRenderer.paintPreview(
    ui.Canvas(recorder),
    document,
    const Size(480, 270),
  );
  final picture = recorder.endRecording();
  final preview = await picture.toImage(480, 270);
  picture.dispose();
  preview.dispose();
  lap('preview');
  line(
    'MEMORY $_memoryStrokes long pencil strokes: ${times.join(' ')} '
    'shapes=${StrokeRenderer.cacheBytes ~/ (1024 * 1024)}MB '
    'tiles=${(controller.debugPerfSnapshot()?.totalCacheBytes ?? 0) ~/ (1024 * 1024)}MB '
    'rss=${perfResidentBytes() ~/ (1024 * 1024)}MB '
    'device=${(physicalMemoryBytes() ?? 0) ~/ (1024 * 1024)}MB',
  );
}

const int _tile = 512;

/// Time to record [paint] and to get its 512x512 image off the GPU, which
/// forces the deferred rasterization to finish. Median of [runs].
Future<(double, double)> _measure(
  void Function(ui.Canvas canvas) paint, {
  int runs = 7,
}) async {
  final record = <double>[];
  final raster = <double>[];
  for (var i = 0; i < runs; i++) {
    final watch = Stopwatch()..start();
    final recorder = ui.PictureRecorder();
    paint(ui.Canvas(recorder));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(_tile, _tile);
    record.add(watch.elapsedMicroseconds / 1000);
    watch.reset();
    await image.toByteData();
    raster.add(watch.elapsedMicroseconds / 1000);
    image.dispose();
    picture.dispose();
    // Impeller only gives its buffers back once a frame is presented.
    WidgetsBinding.instance.scheduleFrame();
    await WidgetsBinding.instance.endOfFrame;
  }
  record.sort();
  raster.sort();
  return (record[runs ~/ 2], raster[runs ~/ 2]);
}

/// Compares the edges of triangles and paths on this renderer with each other
/// and with the average of 8x8 samples per pixel.
Future<void> _reportEdges(void Function(String) line) async {
  const side = 256;
  const samples = 8;
  Future<Uint8List> draw(
    List<Stroke> strokes, {
    double? pixelScale,
    int factor = 1,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)..scale(factor.toDouble());
    canvas.drawColor(const Color(0xFFFFFFFF), ui.BlendMode.src);
    for (final stroke in strokes) {
      StrokeRenderer.paint(canvas, stroke, pixelScale: pixelScale);
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(side * factor, side * factor);
    picture.dispose();
    final data = (await image.toByteData())!.buffer.asUint8List();
    image.dispose();
    return data;
  }

  String compare(Uint8List a, Uint8List b) {
    var over = 0;
    var sum = 0;
    for (var i = 0; i < a.length; i += 4) {
      final off = math.max(
        (a[i] - b[i]).abs(),
        math.max((a[i + 1] - b[i + 1]).abs(), (a[i + 2] - b[i + 2]).abs()),
      );
      sum += off;
      if (off > 8) over++;
    }
    final pixels = a.length / 4;
    return '${(over / pixels * 100).toStringAsFixed(2)}% '
        'mean=${(sum / pixels).toStringAsFixed(2)}';
  }

  for (final tool in [EditorTool.ink, EditorTool.pencil]) {
    for (final count in [1, 10]) {
      final strokes = [
        for (var i = 0; i < count; i++) _stroke(tool, i, opacity: 1),
      ];
      final mesh = await draw(strokes, pixelScale: 1);
      final path = await draw(strokes);
      final fine = await draw(strokes, factor: samples);
      final exact = Uint8List(side * side * 4);
      for (var i = 0; i < exact.length; i++) {
        final x = i ~/ 4 % side;
        final y = i ~/ 4 ~/ side;
        var sum = 0;
        for (var s = 0; s < samples * samples; s++) {
          final row = y * samples + s ~/ samples;
          final column = x * samples + s % samples;
          sum += fine[(row * side * samples + column) * 4 + i % 4];
        }
        exact[i] = (sum / (samples * samples)).round();
      }
      line(
        'EDGES ${tool.name} x$count pixels off by >8/255: '
        'mesh-path ${compare(mesh, path)}, '
        'mesh-exact ${compare(mesh, exact)}, '
        'path-exact ${compare(path, exact)}',
      );
    }
  }
}

Stroke _stroke(EditorTool tool, int index, {double? opacity}) {
  return Stroke.fromBrush(
    id: 'm$index',
    brush: BrushSpec.defaults(tool).copyWith(opacity: opacity),
    seed: index + 1,
    points: [
      for (var i = 0; i < 160; i++)
        StrokePoint(
          position: Offset(
            40 + 430 * (0.5 - 0.5 * math.cos(i * math.pi / 40)),
            60 + (index * 37 % 380) + math.sin(i * 0.3 + index) * 20,
          ),
          pressure: 0.55 + 0.4 * math.sin(i * 0.12 + index),
          tilt: 0,
        ),
    ],
  );
}

Future<void> _runMicro(void Function(String) line) async {
  await _measure((_) {});
  final (_, empty) = await _measure((_) {});
  line('MICRO 512x512 tile, ms; readback of an empty tile=$empty (subtracted)');
  Future<void> report(
    String name,
    void Function(ui.Canvas) paint, {
    int runs = 5,
  }) async {
    final (record, raster) = await _measure(paint, runs: runs);
    line(
      '${name.padRight(34)} ui=${record.toStringAsFixed(2)} '
      'raster=${(raster - empty).toStringAsFixed(2)} '
      'rss=${perfResidentBytes() ~/ (1024 * 1024)}MB',
    );
  }

  await _reportEdges(line);
  // Building paths again and again would measure something else and leave
  // gigabytes behind for the garbage collector.
  StrokeRenderer.maxCacheBytes = 1 << 32;

  // Tiles are painted at a pixel scale, exports and thumbnails without one.
  for (final (tool, pixelScale) in [
    (EditorTool.pencil, 1.0),
    (EditorTool.pencil, null),
    (EditorTool.ink, 1.0),
    (EditorTool.ink, null),
    (EditorTool.marker, 1.0),
    (EditorTool.airbrush, 1.0),
    (EditorTool.eraser, 1.0),
  ]) {
    // Hundreds of paths in one picture take a browser close to its limit.
    final most = kIsWeb && pixelScale == null ? 30 : _microMax;
    for (final count in [1, 30, if (most >= 300) 300]) {
      final strokes = [
        for (var i = 0; i < count; i++) _stroke(tool, i),
      ];
      final watch = Stopwatch()..start();
      final recorder = ui.PictureRecorder();
      StrokeRenderer.paint(
        ui.Canvas(recorder),
        strokes.first,
        pixelScale: pixelScale,
      );
      recorder.endRecording().dispose();
      final cold = watch.elapsedMicroseconds / 1000;
      final suffix = pixelScale == null ? ' as path' : '';
      await report(
        '${tool.name}$suffix x$count'
        '${count == 1 ? ' (cold geometry ${cold.toStringAsFixed(2)})' : ''}',
        (canvas) {
          for (final stroke in strokes) {
            StrokeRenderer.paint(canvas, stroke, pixelScale: pixelScale);
          }
        },
        runs: count == 300 ? 3 : 7,
      );
    }
    StrokeRenderer.clearCache();
  }

  // Candidate primitives with the geometry of 30 ink strokes.
  final chains = [
    for (var s = 0; s < 30; s++) _discs(_stroke(EditorTool.ink, s)),
  ];
  final discs = chains.fold<int>(0, (sum, c) => sum + c.length ~/ 3);
  final color = ui.Paint()..color = const Color(0xFF1E5AA8);
  line('PRIMITIVES 30 ink strokes, $discs discs, one draw call per stroke');

  final paths = [for (final c in chains) _discPath(c)];
  await report('path of discs (current)', (canvas) {
    for (final path in paths) {
      canvas.drawPath(path, color);
    }
  });
  final meshes = [for (final c in chains) _ribbon(c)];
  await report('drawVertices ribbon + feather', (canvas) {
    for (final mesh in meshes) {
      canvas.drawVertices(mesh, ui.BlendMode.dst, color);
    }
  });
  final dab = await _dabImage();
  final source = Rect.fromLTWH(0, 0, 64, 64);
  await report('drawRawAtlas discs', (canvas) {
    for (final c in chains) {
      final count = c.length ~/ 3;
      final transforms = Float32List(count * 4);
      final rects = Float32List(count * 4);
      for (var i = 0; i < count; i++) {
        final scale = c[i * 3 + 2] / 31;
        transforms[i * 4] = scale;
        transforms[i * 4 + 2] = c[i * 3] - 32 * scale;
        transforms[i * 4 + 3] = c[i * 3 + 1] - 32 * scale;
        rects[i * 4 + 2] = source.right;
        rects[i * 4 + 3] = source.bottom;
      }
      canvas.drawRawAtlas(
        dab,
        transforms,
        rects,
        null,
        null,
        null,
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      );
    }
  });
  await report('stroked polyline (constant width)', (canvas) {
    final paint = ui.Paint()
      ..color = color.color
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = ui.StrokeCap.round
      ..strokeJoin = ui.StrokeJoin.round;
    for (final c in chains) {
      canvas.drawRawPoints(ui.PointMode.polygon, _centers(c), paint);
    }
  });
  await report('30 full-tile saveLayers', (canvas) {
    for (var i = 0; i < 30; i++) {
      canvas
        ..saveLayer(null, ui.Paint()..color = const Color(0x80FFFFFF))
        ..drawRect(const Rect.fromLTWH(10, 10, 20, 20), color)
        ..restore();
    }
  });
}

/// The disc chain `StrokeRenderer` builds: `[x, y, r, ...]`.
Float32List _discs(Stroke stroke) {
  final out = <double>[];
  for (var i = 0; i + 1 < stroke.points.length; i++) {
    final a = stroke.points[i];
    final b = stroke.points[i + 1];
    double radius(StrokePoint p) => 5 * (0.22 + 0.78 * p.pressure) / 2;
    final distance = (b.position - a.position).distance;
    final step = math.max(0.3, 0.3 * math.min(radius(a), radius(b)));
    final count = math.max(1, (distance / step).ceil());
    for (var k = 0; k < count; k++) {
      final t = k / count;
      final p = Offset.lerp(a.position, b.position, t)!;
      out.addAll([p.dx, p.dy, radius(a) + (radius(b) - radius(a)) * t]);
    }
  }
  return Float32List.fromList(out);
}

Float32List _centers(Float32List discs) => Float32List.fromList([
  for (var i = 0; i < discs.length; i += 3) ...[discs[i], discs[i + 1]],
]);

ui.Path _discPath(Float32List discs) {
  final path = ui.Path();
  for (var i = 0; i < discs.length; i += 3) {
    path.addOval(
      Rect.fromCircle(
        center: Offset(discs[i], discs[i + 1]),
        radius: discs[i + 2],
      ),
    );
  }
  return path;
}

/// Core strip plus two half-pixel feather strips, joints every ~3 discs. Only
/// the cost matters here, not the exact outline.
ui.Vertices _ribbon(Float32List discs) {
  final count = discs.length ~/ 3;
  final positions = <double>[];
  final colors = <int>[];
  final indices = <int>[];
  for (var i = 0; i < count; i += 3) {
    final j = math.min(count - 1, i + 3);
    final from = i == j ? math.max(0, i - 3) : i;
    var dx = discs[j * 3] - discs[from * 3];
    var dy = discs[j * 3 + 1] - discs[from * 3 + 1];
    final length = math.max(1e-6, math.sqrt(dx * dx + dy * dy));
    dx /= length;
    dy /= length;
    final x = discs[i * 3];
    final y = discs[i * 3 + 1];
    final r = discs[i * 3 + 2];
    final base = positions.length ~/ 2;
    for (final side in [-r - 0.5, -r + 0.5, r - 0.5, r + 0.5]) {
      positions
        ..add(x - dy * side)
        ..add(y + dx * side);
    }
    colors.addAll([0x001E5AA8, 0xFF1E5AA8, 0xFF1E5AA8, 0x001E5AA8]);
    if (base == 0) continue;
    for (var k = 0; k < 3; k++) {
      indices.addAll([
        base - 4 + k, base - 3 + k, base + k, //
        base - 3 + k, base + k, base + 1 + k,
      ]);
    }
  }
  return ui.Vertices.raw(
    ui.VertexMode.triangles,
    Float32List.fromList(positions),
    colors: Int32List.fromList(colors),
    indices: Uint16List.fromList(indices),
  );
}

Future<ui.Image> _dabImage() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawCircle(
    const Offset(32, 32),
    31,
    ui.Paint()..color = const Color(0xFF1E5AA8),
  );
  return recorder.endRecording().toImage(64, 64);
}
