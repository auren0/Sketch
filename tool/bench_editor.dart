// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'package:sketch/src/editor/drawing_controller.dart';
import 'package:sketch/src/models/brush.dart';
import 'package:sketch/src/models/document.dart';
import 'package:sketch/src/models/layer.dart';
import 'package:sketch/src/models/stroke.dart';

const String _scenario = String.fromEnvironment(
  'SCENARIO',
  defaultValue: 'pencil_empty',
);
const int _frames = int.fromEnvironment('FRAMES', defaultValue: 300);

BrushSpec _activeBrush() {
  switch (_scenario) {
    case 'marker_empty':
    case 'marker_1000':
      return BrushSpec.defaults(EditorTool.marker);
    case 'airbrush_empty':
    case 'airbrush_300':
      return BrushSpec.defaults(EditorTool.airbrush);
    case 'eraser_empty':
      return BrushSpec.defaults(EditorTool.eraser);
    case 'pencil_empty':
    case 'pencil_100':
    case 'pencil_1000':
    default:
      return BrushSpec.defaults(EditorTool.pencil);
  }
}

int _staticStrokeCount() {
  if (_scenario.endsWith('_100')) return 100;
  if (_scenario.endsWith('_1000')) return 1000;
  if (_scenario.endsWith('_300')) return 300;
  return 0;
}

int _layerCount() {
  if (_scenario == 'multilayer_1000' || _scenario == 'multilayer_solid_1000') {
    return 3;
  }
  return 1;
}

Stroke _makeStroke(int index, int total, EditorTool tool, math.Random random) {
  final points = <StrokePoint>[];
  final startX = 40 + random.nextDouble() * 1400;
  final startY = 40 + random.nextDouble() * 1100;
  for (var point = 0; point < 28; point++) {
    points.add(
      StrokePoint(
        position: Offset(
          (startX + point * 3.0 + random.nextDouble() * 6).clamp(0, 1599),
          (startY + math.sin(point * 0.5 + index) * 18).clamp(0, 1199),
        ),
        pressure: 0.35 + random.nextDouble() * 0.65,
        tilt: random.nextDouble() * 0.4,
      ),
    );
  }
  final spec = BrushSpec.defaults(tool).copyWith(
    size: 2 + random.nextDouble() * 10,
    opacity: tool == EditorTool.eraser ? 1 : 0.6 + random.nextDouble() * 0.4,
    hardness: 0.3 + random.nextDouble() * 0.7,
  );
  return Stroke.fromBrush(
    id: 'stroke-$index',
    brush: spec,
    seed: index + 1,
    points: points,
  );
}

SketchDocument _document() {
  final count = _staticStrokeCount();
  final layerCount = _layerCount();
  final random = math.Random(7);
  final layers = <SketchLayer>[];

  for (var layerIndex = 0; layerIndex < layerCount; layerIndex++) {
    final strokes = <Stroke>[];
    for (var index = 0; index < count; index++) {
      final selector = (index + layerIndex) % 10;
      final tool = selector < 5
          ? EditorTool.ink
          : selector < 7
          ? EditorTool.pencil
          : selector < 9
          ? EditorTool.marker
          : EditorTool.eraser;
      strokes.add(_makeStroke(index, count, tool, random));
    }
    layers.add(
      SketchLayer(
        id: 'layer-$layerIndex',
        name: 'Layer $layerIndex',
        visible: true,
        locked: false,
        opacity: layerCount > 1 ? 0.5 : 1,
        strokes: List<Stroke>.unmodifiable(strokes),
      ),
    );
  }

  return SketchDocument(
    id: 'bench',
    name: 'Benchmark',
    width: 1600,
    height: 1200,
    background: _scenario == 'multilayer_1000'
        ? CanvasBackground.transparentBackground
        : CanvasBackground.solidWhite,
    layers: layers,
    activeLayerId: layers.last.id,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final document = _document();
  final brush = _activeBrush();
  final controller = DrawingController(document: document)
    ..setTool(brush.tool)
    ..setBrushSize(brush.size)
    ..setBrushOpacity(brush.opacity)
    ..setBrushHardness(brush.hardness)
    ..setViewSize(const Size(1200, 800));
  controller.fitToView();

  final timings = <FrameTiming>[];
  var collecting = false;
  SchedulerBinding.instance.addTimingsCallback((values) {
    if (collecting) timings.addAll(values);
  });

  runApp(
    MaterialApp(
      home: Scaffold(
        body: RepaintBoundary(
          child: CustomPaint(
            painter: _BenchPainter(controller),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    ),
  );

  final startRss = ProcessInfo.currentRss;
  var frame = 0;
  var warmup = 0;
  late final void Function(Duration) ticker;
  ticker = (_) {
    if (warmup < 20) {
      warmup++;
      SchedulerBinding.instance.scheduleFrame();
      SchedulerBinding.instance.addPostFrameCallback(ticker);
      return;
    }
    if (!collecting) {
      collecting = true;
      print(
        'RESULT_START scenario=$_scenario strokes=${_staticStrokeCount()} '
        'layers=${_layerCount()} frames=$_frames',
      );
    }
    if (frame >= _frames) {
      controller.endStroke(documentPoint: const Offset(100, 100), pressure: 1);
      collecting = false;
      _printResults(
        scenario: _scenario,
        timings: timings,
        startRss: startRss,
        frames: frame,
        staticStrokes: _staticStrokeCount(),
        layers: _layerCount(),
      );
      Timer(const Duration(milliseconds: 1500), () => exit(0));
      return;
    }

    final t = frame / math.max(1, _frames - 1);
    final x = 80 + t * 1440;
    final y = 600 + math.sin(t * math.pi * 8) * 260;
    final documentPoint = Offset(x, y);

    if (_scenario == 'zoom_pan_1000' || _scenario == 'zoom_pan_100') {
      controller.panBy(Offset(math.sin(t * 20) * 2, math.cos(t * 17) * 2));
      if (frame % 60 == 0) controller.zoomAt(const Offset(600, 400), 1.08);
      if (frame % 120 == 0) controller.zoomAt(const Offset(600, 400), 0.92);
    } else {
      if (frame == 0) {
        controller.beginStroke(documentPoint, pressure: 0.6);
      } else {
        controller.extendStroke(
          documentPoint,
          pressure: 0.5 + 0.5 * math.sin(t * math.pi * 3).abs(),
        );
      }
    }
    frame++;
    SchedulerBinding.instance.scheduleFrame();
    SchedulerBinding.instance.addPostFrameCallback(ticker);
  };

  SchedulerBinding.instance.addPostFrameCallback(ticker);
}

class _BenchPainter extends CustomPainter {
  _BenchPainter(this.controller) : super(repaint: controller.canvasTick);

  final DrawingController controller;
  static int _paints = 0;

  @override
  void paint(Canvas canvas, Size size) {
    _paints++;
    final viewport = controller.viewport;
    final document = controller.document;
    final docRect = viewport.documentScreenRect;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFEBEBE8),
    );
    canvas.save();
    canvas.clipRect(docRect);
    if (document.background.transparent) {
      canvas.drawRect(docRect, Paint()..color = const Color(0xFFE7E7E2));
    } else {
      canvas.drawRect(docRect, Paint()..color = document.background.color);
    }
    canvas.save();
    canvas.translate(viewport.origin.dx, viewport.origin.dy);
    canvas.scale(viewport.scale);
    for (final layer in document.layers) {
      controller.paintLayer(canvas, layer);
    }
    canvas.restore();
    canvas.restore();
    if (_paints == 1) {
      print('BENCH paint calls started');
    }
  }

  @override
  bool shouldRepaint(covariant _BenchPainter oldDelegate) => false;
}

void _printResults({
  required String scenario,
  required List<FrameTiming> timings,
  required int startRss,
  required int frames,
  required int staticStrokes,
  required int layers,
}) {
  if (timings.isEmpty) {
    print(
      'RESULT scenario=$scenario frames=$frames buildAvg=NA rasterAvg=NA '
      'totalAvg=NA p95=NA over16=NA over33=NA rssStart=${startRss ~/ (1024 * 1024)}MB '
      'rssEnd=${ProcessInfo.currentRss ~/ (1024 * 1024)}MB',
    );
    return;
  }
  final build = timings
      .map((t) => t.buildDuration.inMicroseconds / 1000)
      .toList();
  final raster = timings
      .map((t) => t.rasterDuration.inMicroseconds / 1000)
      .toList();
  final total = timings.map((t) => t.totalSpan.inMicroseconds / 1000).toList();
  build.sort();
  raster.sort();
  total.sort();
  double avg(List<double> values) =>
      values.reduce((a, b) => a + b) / values.length;
  final p95 = total[(total.length * 0.95).floor().clamp(0, total.length - 1)];
  final over16 = total.where((value) => value > 16.7).length;
  final over33 = total.where((value) => value > 33.3).length;
  print(
    'RESULT scenario=$scenario frames=$frames layers=$layers staticStrokes=$staticStrokes '
    'samples=${timings.length} buildAvg=${avg(build).toStringAsFixed(2)} '
    'rasterAvg=${avg(raster).toStringAsFixed(2)} '
    'totalAvg=${avg(total).toStringAsFixed(2)} '
    'totalP95=${p95.toStringAsFixed(2)} over16=$over16 over33=$over33 '
    'rssStart=${startRss ~/ (1024 * 1024)}MB '
    'rssEnd=${ProcessInfo.currentRss ~/ (1024 * 1024)}MB',
  );
}
