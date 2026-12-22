import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../editor/debug_perf_metrics.dart';
import '../../editor/drawing_controller.dart';
import '../../editor/perf_report_sink.dart';
import '../../editor/perf_stress.dart';

/// Performance diagnostics overlay for debug and profile builds.
///
/// Compiled out / unreachable in release builds (`kPerfDiagnostics`).
/// Reuses Flutter's `FrameTiming` callback and updates at a throttled interval
/// inside a [RepaintBoundary], ignoring its own HUD-only frame so idle canvases
/// do not spin continuously.
class DebugPerfOverlay extends StatefulWidget {
  const DebugPerfOverlay({
    super.key,
    required this.controller,
    required this.onClose,
    this.stressPage,
  });

  final DrawingController controller;
  final VoidCallback onClose;

  /// Builds an editor on a throwaway document for the stress test and hands
  /// over its controller; without it the test is not offered.
  final Widget Function(ValueChanged<DrawingController> onReady)? stressPage;

  @override
  State<DebugPerfOverlay> createState() => _DebugPerfOverlayState();
}

class _DebugPerfOverlayState extends State<DebugPerfOverlay> {
  static const int _maxWindowFrames = 120;
  static const double _jankThresholdMs = 16.67;

  final List<double> _buildMsWindow = [];
  final List<double> _rasterMsWindow = [];
  int _fpsWindowFrames = 0;
  int _fpsWindowStartMs = 0;
  int _lastUiUpdateMs = 0;
  bool _ignoreNextHudTiming = false;

  int _fps = 0;
  int _jankCount = 0;
  _Stats _buildStats = const _Stats.zero();
  _Stats _rasterStats = const _Stats.zero();
  DebugRenderSnapshot? _snapshot;
  String? _stressStatus;

  @override
  void initState() {
    super.initState();
    if (!kPerfDiagnostics) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _fpsWindowStartMs = now;
    _lastUiUpdateMs = now;
    _snapshot = widget.controller.debugPerfSnapshot();
    WidgetsBinding.instance.addTimingsCallback(_onTimings);
  }

  @override
  void dispose() {
    if (kPerfDiagnostics) {
      WidgetsBinding.instance.removeTimingsCallback(_onTimings);
    }
    super.dispose();
  }

  void _onTimings(List<FrameTiming> timings) {
    if (!mounted || !kPerfDiagnostics) return;
    if (_ignoreNextHudTiming && timings.length == 1) {
      _ignoreNextHudTiming = false;
      return;
    }
    _ignoreNextHudTiming = false;

    for (final t in timings) {
      final buildMs = t.buildDuration.inMicroseconds / 1000.0;
      final rasterMs = t.rasterDuration.inMicroseconds / 1000.0;
      final totalMs = t.totalSpan.inMicroseconds / 1000.0;
      _buildMsWindow.add(buildMs);
      _rasterMsWindow.add(rasterMs);
      if (totalMs > _jankThresholdMs || (buildMs + rasterMs) > _jankThresholdMs) {
        _jankCount++;
      }
    }
    while (_buildMsWindow.length > _maxWindowFrames) {
      _buildMsWindow.removeAt(0);
    }
    while (_rasterMsWindow.length > _maxWindowFrames) {
      _rasterMsWindow.removeAt(0);
    }
    _fpsWindowFrames += timings.length;

    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastUiUpdateMs < 400) return;

    final elapsedMs = math.max(1, now - _fpsWindowStartMs);
    final fps = ((_fpsWindowFrames * 1000.0) / elapsedMs).round().clamp(0, 999);
    _fpsWindowFrames = 0;
    _fpsWindowStartMs = now;
    _lastUiUpdateMs = now;
    _ignoreNextHudTiming = true;

    setState(() {
      _fps = fps;
      _buildStats = _Stats.from(_buildMsWindow);
      _rasterStats = _Stats.from(_rasterMsWindow);
      _snapshot = widget.controller.debugPerfSnapshot();
    });
  }

  void _reset() {
    _buildMsWindow.clear();
    _rasterMsWindow.clear();
    _fpsWindowFrames = 0;
    _fpsWindowStartMs = DateTime.now().millisecondsSinceEpoch;
    _jankCount = 0;
    _fps = 0;
    _buildStats = const _Stats.zero();
    _rasterStats = const _Stats.zero();
    widget.controller.resetDebugPerfCounters();
    _ignoreNextHudTiming = true;
    setState(() {
      _snapshot = widget.controller.debugPerfSnapshot();
    });
  }

  Future<void> _runStressTest() async {
    final stressPage = widget.stressPage;
    if (stressPage == null) return;
    final navigator = Navigator.of(context);
    StressRunner? runner;
    String? status;
    late final Route<void> route;
    Future<void> run(DrawingController controller) async {
      final active = runner = StressRunner(controller);
      final report = await active.run();
      if (report == null) return;
      try {
        final now = DateTime.now().millisecondsSinceEpoch;
        status = 'Stress report: ${await savePerfReport('sketch_stress_$now.txt', report)}';
      } catch (error) {
        status = 'Stress report is in the console only: $error';
      }
      debugPrint(status);
      if (route.isActive) navigator.removeRoute(route);
    }

    route = MaterialPageRoute<void>(
      builder: (_) => stressPage((controller) => unawaited(run(controller))),
    );
    await navigator.push(route);
    // Leaving the page early stops the test before its controller is gone.
    runner?.cancel();
    if (mounted) setState(() => _stressStatus = status ?? 'Stress test stopped');
  }

  void _logToConsole() {
    final snap = widget.controller.debugPerfSnapshot();
    if (snap == null) return;
    debugPrint(
      snap.formatSummary(
        fps: _fps,
        jankCount: _jankCount,
        buildAvgMs: _buildStats.avg,
        buildP95Ms: _buildStats.p95,
        buildMaxMs: _buildStats.max,
        rasterAvgMs: _rasterStats.avg,
        rasterP95Ms: _rasterStats.p95,
        rasterMaxMs: _rasterStats.max,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!kPerfDiagnostics) return const SizedBox.shrink();
    final snap = _snapshot ?? widget.controller.debugPerfSnapshot();
    if (snap == null) return const SizedBox.shrink();

    const style = TextStyle(
      color: Colors.white,
      fontSize: 11,
      height: 1.32,
      fontFamily: 'monospace',
      decoration: TextDecoration.none,
    );
    final dimStyle = style.copyWith(color: Colors.white.withValues(alpha: 0.78));
    final totalMb = snap.totalCacheBytes / (1024 * 1024);
    final docMb = snap.documentCacheBytes / (1024 * 1024);
    final scrMb = snap.screenCacheBytes / (1024 * 1024);
    final tileMb = snap.tileCacheBytes / (1024 * 1024);

    return RepaintBoundary(
      child: SafeArea(
        child: Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 12, bottom: 56),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 380),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.84),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.2),
                  width: 0.8,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Text(
                        'DEBUG PERF',
                        style: TextStyle(
                          color: Color(0xFF64D2FF),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                          decoration: TextDecoration.none,
                        ),
                      ),
                      _MiniAction(label: 'Log', onTap: _logToConsole),
                      _MiniAction(label: 'Reset', onTap: _reset),
                      if (widget.stressPage != null)
                        _MiniAction(
                          label: 'Stress test',
                          onTap: () => unawaited(_runStressTest()),
                        ),
                      _MiniAction(label: 'x', onTap: widget.onClose),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text('FPS: $_fps  |  Jank: $_jankCount', style: style),
                  Text(
                    'Build:  ${_buildStats.format()} ms',
                    style: dimStyle,
                  ),
                  Text(
                    'Raster: ${_rasterStats.format()} ms',
                    style: dimStyle,
                  ),
                  Text(
                    'Doc: ${snap.layers}L (${snap.visibleLayers} vis) | '
                    '${snap.strokes} str | ${snap.rasterItems} img',
                    style: dimStyle,
                  ),
                  Text(
                    'Viewport: ${snap.visibleStrokes} str / '
                    '${snap.visiblePoints} pts',
                    style: dimStyle,
                  ),
                  Text(
                    'Active: ${snap.activeStrokePoints} pts '
                    '(${snap.lastActiveStrokeMs.toStringAsFixed(2)} ms)',
                    style: dimStyle,
                  ),
                  Text(
                    'Cache: ${totalMb.toStringAsFixed(1)} MB '
                    '(doc ${docMb.toStringAsFixed(1)}, scr ${scrMb.toStringAsFixed(1)}, '
                    'tile ${tileMb.toStringAsFixed(1)}/${snap.tileCount}) '
                    '| H/M ${snap.cacheHits}/${snap.cacheMisses}',
                    style: dimStyle,
                  ),
                  Text(
                    'Bake: ${snap.lastBakeMs.toStringAsFixed(2)}ms (x${snap.bakeCount}) | '
                    'Reb: ${snap.lastRebuildMs.toStringAsFixed(2)}ms (x${snap.rebuildCount}) | '
                    'Snap: ${snap.lastSnapshotBuildMs.toStringAsFixed(2)}ms (x${snap.snapshotBuildCount})',
                    style: dimStyle,
                  ),
                  Text(
                    'View: ${snap.zoom.toStringAsFixed(2)}x | '
                    'DPR ${snap.dpr.toStringAsFixed(1)} | '
                    '${snap.rotationDeg.toStringAsFixed(1)}deg',
                    style: dimStyle,
                  ),
                  Text(
                    'Path: ${snap.renderPath}',
                    style: style.copyWith(color: const Color(0xFF34C759)),
                  ),
                  if (_stressStatus case final status?)
                    Text(status, style: dimStyle),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontFamily: 'monospace',
            decoration: TextDecoration.none,
          ),
        ),
      ),
    );
  }
}

@immutable
class _Stats {
  const _Stats({required this.avg, required this.p95, required this.max});

  const _Stats.zero() : avg = 0, p95 = 0, max = 0;

  factory _Stats.from(List<double> samples) {
    if (samples.isEmpty) return const _Stats.zero();
    final sorted = List<double>.of(samples)..sort();
    var sum = 0.0;
    for (final v in sorted) {
      sum += v;
    }
    final p95Index = ((sorted.length - 1) * 0.95).floor();
    return _Stats(
      avg: sum / sorted.length,
      p95: sorted[p95Index],
      max: sorted.last,
    );
  }

  final double avg;
  final double p95;
  final double max;

  String format() =>
      'avg ${avg.toStringAsFixed(1)} / p95 ${p95.toStringAsFixed(1)} / max ${max.toStringAsFixed(1)}';
}
