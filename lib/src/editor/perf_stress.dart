import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../models/brush.dart';
import '../models/document.dart';
import '../models/layer.dart';
import '../models/layer_mask.dart';
import '../models/stroke.dart';
import 'debug_perf_metrics.dart';
import 'drawing_controller.dart';
import 'perf_report_sink.dart';

/// How much work the stress test does. The defaults take a few minutes on a
/// slow renderer; every value can be overridden with `--dart-define`.
class StressConfig {
  const StressConfig({
    this.strokes = const int.fromEnvironment(
      'STRESS_STROKES',
      defaultValue: 300,
    ),
    this.documentStrokes = const int.fromEnvironment(
      'STRESS_DOC_STROKES',
      defaultValue: 1500,
    ),
    this.layerCounts = const [1, 5, 10],
    this.gestureFrames = 120,
    this.longStrokeFrames = 480,
    this.phaseLimit = const Duration(seconds: 45),
    this.brushPhases = true,
    this.groups = const bool.fromEnvironment('STRESS_GROUPS'),
  });

  /// Whether the layers above the lowest are in a group with opacity and masks.
  final bool groups;

  /// Whether the brush tests run before those of zooming and panning.
  final bool brushPhases;

  /// Strokes drawn over the same spot with each brush.
  final int strokes;

  /// Strokes of the drawing that is zoomed and panned, over all layers.
  final int documentStrokes;
  final List<int> layerCounts;
  final int gestureFrames;

  /// Frames of the stroke that is drawn without lifting the pen.
  final int longStrokeFrames;

  /// A phase that takes longer is cut short and marked in the report.
  final Duration phaseLimit;
}

/// Frame times of one phase, in milliseconds.
class _Phase {
  _Phase(this.name);

  final String name;
  final List<double> build = [];

  /// From the end of the build to the start of rasterization. `toImageSync`
  /// images are rasterized in between, so their cost shows up here.
  final List<double> queue = [];
  final List<double> raster = [];

  /// Between two presented frames: what the user sees.
  final List<double> interval = [];
  int? _lastRasterFinish;
  String details = '';
  bool cut = false;

  /// Frames the phase drove itself; null takes every remaining one.
  int? frames;

  void add(ui.FrameTiming timing) {
    final buildEnd = timing.timestampInMicroseconds(ui.FramePhase.buildFinish);
    final start = timing.timestampInMicroseconds(ui.FramePhase.rasterStart);
    final end = timing.timestampInMicroseconds(ui.FramePhase.rasterFinish);
    build.add(timing.buildDuration.inMicroseconds / 1000);
    queue.add((start - buildEnd) / 1000);
    raster.add(timing.rasterDuration.inMicroseconds / 1000);
    final last = _lastRasterFinish;
    if (last != null) interval.add((end - last) / 1000);
    _lastRasterFinish = end;
    // The wait for the previous report precedes the first frame of a gesture.
    if (build.length == 2 && !_continues) interval.clear();
  }

  bool _continues = false;

  void startAfter(ui.FrameTiming previous) {
    _continues = true;
    _lastRasterFinish = previous.timestampInMicroseconds(
      ui.FramePhase.rasterFinish,
    );
  }

  static String _stats(List<double> values) {
    if (values.isEmpty) return '-';
    final sorted = List.of(values)..sort();
    final avg = sorted.reduce((a, b) => a + b) / sorted.length;
    final p95 = sorted[((sorted.length - 1) * 0.95).floor()];
    return '${avg.toStringAsFixed(1)}/${p95.toStringAsFixed(1)}/'
        '${sorted.last.toStringAsFixed(1)}';
  }

  /// How long the phase took.
  Duration length = Duration.zero;

  String format() {
    // Timings of the phase before may arrive late, and then the wait between
    // the two is among the intervals.
    interval.removeWhere((ms) => ms > length.inMilliseconds + 1);
    final jank = interval.where((ms) => ms > 1000 / 60 + 0.5).length;
    final bad = interval.where((ms) => ms > 50).length;
    return '${name.padRight(26)} n=${build.length} '
        'frame=${_stats(interval)} build=${_stats(build)} '
        'queue=${_stats(queue)} raster=${_stats(raster)} '
        'jank>16=$jank >50=$bad$details${cut ? ' CUT' : ''}';
  }
}

/// Deterministic load on the real editor: overpaints one spot with each brush,
/// draws one very long stroke, then zooms and pans drawings of 1/5/10 layers.
class StressRunner {
  StressRunner(this.controller, {this.config = const StressConfig()});

  final DrawingController controller;
  final StressConfig config;

  /// Mouse and pen report several moves per displayed frame.
  static const int _movesPerFrame = 4;
  static const int _framesPerStroke = 6;
  static const ui.Size _documentSize = ui.Size(1920, 1080);
  static const List<EditorTool> _brushes = [
    EditorTool.pencil,
    EditorTool.ink,
    EditorTool.marker,
    EditorTool.airbrush,
  ];

  final List<ui.FrameTiming> _timings = [];

  /// Finished phases whose frame timings have not arrived yet, in order.
  final List<_Phase> _pending = [];
  final StringBuffer _report = StringBuffer();
  bool _cancelled = false;

  void cancel() => _cancelled = true;

  /// Runs everything and returns the report, or null when cancelled.
  Future<String?> run() async {
    if (!kPerfDiagnostics) return null;
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    try {
      _line('SKETCH STRESS ${kProfileMode ? 'profile' : 'DEBUG (slow!)'}');
      _line(describePerfPlatform());
      final view = ui.PlatformDispatcher.instance.views.first;
      _line(
        'impeller=${ui.ImageFilter.isShaderFilterSupported} '
        'view=${controller.viewport.viewSize.width.round()}x'
        '${controller.viewport.viewSize.height.round()} '
        'dpr=${view.devicePixelRatio} hz=${view.display.refreshRate.round()}',
      );
      _line(
        'ms avg/p95/max; frame=between presented frames, '
        'queue=build end to raster start',
      );
      for (final tool in config.brushPhases ? _brushes : const <EditorTool>[]) {
        await _overpaint(tool);
        await _longStroke(tool);
      }
      for (final layers in config.layerCounts) {
        await _navigate(layers);
      }
      return _cancelled ? null : _report.toString();
    } finally {
      SchedulerBinding.instance.removeTimingsCallback(_timings.addAll);
    }
  }

  void _line(String text) {
    _report.writeln(text);
    // The report has to reach the browser console too.
    // ignore: avoid_print
    print('[Stress] $text');
  }

  // --- Phases ---------------------------------------------------------------

  Future<void> _overpaint(EditorTool tool) async {
    await _load(_document(layers: 1, strokes: 0), tool);
    const frames = _framesPerStroke;
    final half = config.strokes ~/ 2;
    // Growth over the phase shows a cost that depends on the stroke count.
    for (final (part, firstStroke) in [('first', 0), ('last', half)]) {
      await _phase('${tool.name} overpaint $part', half * frames, (i) {
        _drawStep(firstStroke + i ~/ frames, i % frames);
      });
    }
    await _settle('${tool.name} overpaint settle');
  }

  /// One frame of a short stroke; the last one commits it.
  void _drawStep(int stroke, int step) {
    for (var move = 0; move < _movesPerFrame; move++) {
      final point = _scribble(step * _movesPerFrame + move, stroke);
      final pressure = 0.55 + 0.4 * math.sin((stroke + step) * 0.9);
      if (step == 0 && move == 0) {
        controller.beginStroke(point, pressure: pressure);
      } else {
        controller.extendStroke(point, pressure: pressure);
      }
    }
    if (step == _framesPerStroke - 1) controller.endStroke();
  }

  Future<void> _longStroke(EditorTool tool) async {
    await _load(_document(layers: 1, strokes: 0), tool);
    if (_cancelled) return;
    final half = config.longStrokeFrames ~/ 2;
    controller.beginStroke(_scribble(0, 0), pressure: 0.6);
    for (final (part, from) in [('first', 0), ('last', half)]) {
      await _phase('${tool.name} long stroke $part', half, (i) {
        for (var move = 0; move < _movesPerFrame; move++) {
          final n = (from + i) * _movesPerFrame + move;
          controller.extendStroke(
            _scribble(n, n ~/ 40),
            pressure: 0.6 + 0.3 * math.sin(n * 0.05),
          );
        }
      });
    }
    if (_cancelled) return;
    controller.endStroke();
    await _settle('${tool.name} long stroke commit');
  }

  Future<void> _navigate(int layers) async {
    final tag = '${layers}L/${config.documentStrokes}str';
    await _load(
      _document(
        layers: layers,
        strokes: config.documentStrokes,
        grouped: config.groups,
      ),
      EditorTool.ink,
      settleName: '$tag open',
    );
    final size = controller.viewport.viewSize;
    final center = ui.Offset(size.width / 2, size.height / 2);
    final frames = config.gestureFrames;
    final zoomStep = math.pow(4, 1 / frames).toDouble();

    await _phase('$tag zoom 1-4x', frames, (_) {
      controller.zoomAt(center, zoomStep);
    });
    await _settle('$tag settle at 4x');
    // Panning bakes tiles that help a later zoom, so measure one without it.
    await _phase('$tag zoom out directly', frames, (_) {
      controller.zoomAt(center, 1 / zoomStep);
    });
    await _settle('$tag settle at 1x direct');
    if (_cancelled) return;
    controller.zoomAt(center, 4);
    await _settle(null);
    await _phase('$tag pan at 4x', frames, (i) {
      controller.panBy(ui.Offset(i < frames / 2 ? 14 : -14, 5));
    });
    await _settle('$tag settle after pan');
    await _phase('$tag zoom out after pan', frames, (_) {
      controller.zoomAt(center, 1 / zoomStep);
    });
    await _settle('$tag settle at 1x');

    const strokes = 20;
    await _phase('$tag draw on top', strokes * _framesPerStroke, (i) {
      _drawStep(i ~/ _framesPerStroke, i % _framesPerStroke);
    });
    await _settle('$tag draw settle');
    if (_cancelled) return;
    await _measureAutosave(tag);
  }

  /// Autosave encodes on the UI thread in browsers.
  Future<void> _measureAutosave(String tag) async {
    final watch = Stopwatch()..start();
    final json = jsonEncode(
      await controller.document.toPortableJson(requireAll: false),
    );
    final first = watch.elapsedMicroseconds / 1000;
    watch.reset();
    jsonEncode(await controller.document.toPortableJson(requireAll: false));
    final next = watch.elapsedMicroseconds / 1000;
    _line(
      '$tag autosave encode ${json.length ~/ 1024}KB '
      'first=${first.toStringAsFixed(1)}ms next=${next.toStringAsFixed(1)}ms',
    );
  }

  // --- Machinery ------------------------------------------------------------

  Future<void> _load(
    SketchDocument document,
    EditorTool tool, {
    String? settleName,
  }) async {
    if (_cancelled) return;
    controller
      ..cancelStroke()
      ..loadDocument(document)
      ..setTool(tool)
      ..applyBrushSpec(BrushSpec.defaults(tool))
      ..setStabilization(0)
      ..resetZoom();
    await _settle(settleName);
  }

  /// Performs [step] once per frame and reports the frames it caused.
  Future<void> _phase(
    String name,
    int frames,
    void Function(int index) step,
  ) async {
    if (_cancelled) return;
    final phase = _start(name);
    final clock = Stopwatch()..start();
    var done = 0;
    for (; done < frames && !_cancelled; done++) {
      if (clock.elapsed > config.phaseLimit) {
        phase.cut = true;
        break;
      }
      step(done);
      SchedulerBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame;
    }
    phase
      ..length = clock.elapsed
      ..details = ' wall=${clock.elapsedMilliseconds}ms';
    _finish(phase..frames = done);
  }

  /// Waits until every visible tile is sharp again.
  Future<void> _settle(String? name) async {
    if (_cancelled) return;
    final phase = _start(name ?? '');
    final clock = Stopwatch()..start();
    var ready = false;
    while (clock.elapsed < config.phaseLimit) {
      await Future<void>.delayed(const Duration(milliseconds: 4));
      if (_cancelled) return;
      final settled = controller.isViewSettled;
      if (settled && ready) break;
      ready = settled;
    }
    // The last bake is only queued by then; this frame comes after it.
    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;
    phase
      ..length = clock.elapsed
      ..details = ' ready=${clock.elapsedMilliseconds}ms';
    _finish(phase);
    await _flush(silent: name == null);
  }

  _Phase _start(String name) {
    RenderCounters.reset();
    return _Phase(name);
  }

  /// Notes the work of [phase]. The settling that follows a gesture starts at
  /// once, so its frame timings are collected later by [_flush].
  void _finish(_Phase phase) {
    if (_cancelled) return;
    final painted = RenderCounters.strokes - RenderCounters.tileStrokes;
    final snapshot = controller.debugPerfSnapshot();
    final memory = perfResidentBytes() ~/ (1024 * 1024);
    phase.details +=
        ' | strokes=$painted '
        'tiles=${RenderCounters.tilesBaked}(${RenderCounters.tileStrokes}str) '
        'tiles+=${RenderCounters.tilesIncremental} '
        'saveLayers=${RenderCounters.strokeSaveLayers} '
        'soft=${RenderCounters.softDraws} '
        'cache=${(snapshot?.totalCacheBytes ?? 0) ~/ (1024 * 1024)}MB'
        '${memory > 0 ? ' rss=${memory}MB' : ''} '
        'path=${snapshot?.renderPath}';
    _pending.add(phase);
  }

  /// Waits for the late batches of frame timings and prints [_pending].
  Future<void> _flush({bool silent = false}) async {
    final expected = _pending.fold(
      0,
      (sum, phase) => sum + (phase.frames ?? 1),
    );
    final clock = Stopwatch()..start();
    while (!_cancelled &&
        clock.elapsedMilliseconds < 5000 &&
        (clock.elapsedMilliseconds < 1100 || _timings.length < expected)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    var next = 0;
    for (final phase in _pending) {
      final end = math.min(
        _timings.length,
        phase.frames == null ? _timings.length : next + phase.frames!,
      );
      // The gap to the previous phase's last frame counts as well.
      if (next > 0) phase.startAfter(_timings[next - 1]);
      _timings.getRange(next, end).forEach(phase.add);
      next = end;
      if (!silent && !_cancelled) _line(phase.format());
    }
    _pending.clear();
    _timings.clear();
  }

  /// A point of a back-and-forth scribble over one 420x140 spot.
  static ui.Offset _scribble(int index, int seed) {
    const width = 420.0;
    const speed = 30.0;
    final travelled = (index * speed) % (width * 2);
    final x = travelled < width ? travelled : width * 2 - travelled;
    return ui.Offset(
      750 + x,
      470 + (seed * 13 % 90) + math.sin(index * 0.7) * 25,
    );
  }

  static SketchDocument _document({
    required int layers,
    required int strokes,
    bool grouped = false,
  }) {
    final random = math.Random(7);
    final now = DateTime.utc(2026);
    final items = [
      for (var layer = 0; layer < layers; layer++)
        SketchLayer(
          id: 'stress-$layer',
          name: 'Layer $layer',
          visible: true,
          locked: false,
          opacity: layer.isOdd ? 0.8 : 1,
          parentId: grouped && layer > 0 ? 'group' : null,
          mask: grouped && layer > 0 ? _mask(layer, random) : null,
          strokes: List<Stroke>.unmodifiable([
            for (var i = 0; i < strokes ~/ layers; i++)
              _stroke('stress-$layer-$i', i, random),
          ]),
        ),
      if (grouped)
        SketchLayer(
          id: 'group',
          name: 'Group',
          visible: true,
          locked: false,
          opacity: 0.9,
          strokes: const [],
          isGroup: true,
          mask: _mask(layers, random),
        ),
    ];
    return SketchDocument(
      id: 'stress',
      name: 'Stress',
      width: _documentSize.width.round(),
      height: _documentSize.height.round(),
      background: CanvasBackground.solidWhite,
      layers: items,
      activeLayerId: items[layers ~/ 2].id,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// A mask that some strokes were painted on.
  static LayerMask _mask(int layer, math.Random random) =>
      LayerMask.revealAll.copyWith(
        strokes: [
          for (var i = 0; i < 40; i++) _stroke('mask-$layer-$i', i, random),
        ],
      );

  static Stroke _stroke(String id, int index, math.Random random) {
    // Eight in ten are lines, as in a sketch; the rest is shading.
    final tool = switch (index % 10) {
      < 5 => EditorTool.ink,
      < 8 => EditorTool.pencil,
      8 => EditorTool.marker,
      _ => EditorTool.airbrush,
    };
    final start = ui.Offset(
      40 + random.nextDouble() * 1600,
      40 + random.nextDouble() * 1000,
    );
    final angle = random.nextDouble() * math.pi * 2;
    final direction = ui.Offset(math.cos(angle), math.sin(angle));
    final normal = ui.Offset(-direction.dy, direction.dx);
    return Stroke.fromBrush(
      id: id,
      brush: BrushSpec.defaults(tool)
          .copyWith(color: ui.Color(0xFF000000 | random.nextInt(0xFFFFFF))),
      seed: index + 1,
      points: [
        for (var i = 0; i < 80; i++)
          StrokePoint(
            position:
                start +
                direction * (i * 3.0) +
                normal * (math.sin(i * 0.25 + index) * 14),
            pressure: 0.55 + 0.4 * math.sin(i * 0.12 + index),
            tilt: 0,
          ),
      ],
    );
  }
}
