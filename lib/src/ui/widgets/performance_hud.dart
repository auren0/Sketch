import 'dart:ui';

import 'package:flutter/material.dart';

/// Lightweight non-intrusive performance HUD.
///
/// Registers a `FrameTiming` listener and displays actual presented FPS, UI
/// thread latency, and rasterizer thread latency. Updates at a throttled
/// interval (400ms) inside a [RepaintBoundary] and ignores its own HUD-only
/// frame so idle screens schedule zero continuous frames.
class PerformanceHud extends StatefulWidget {
  const PerformanceHud({super.key});

  @override
  State<PerformanceHud> createState() => _PerformanceHudState();
}

class _PerformanceHudState extends State<PerformanceHud> {
  int _fps = 0;
  double _uiMs = 0.0;
  double _rasterMs = 0.0;
  int _windowStartMs = 0;
  bool _ignoreNextHudTiming = false;
  final List<FrameTiming> _recentTimings = [];

  @override
  void initState() {
    super.initState();
    _windowStartMs = DateTime.now().millisecondsSinceEpoch;
    WidgetsBinding.instance.addTimingsCallback(_onTimings);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeTimingsCallback(_onTimings);
    super.dispose();
  }

  void _onTimings(List<FrameTiming> timings) {
    if (!mounted) return;
    if (_ignoreNextHudTiming && timings.length == 1) {
      _ignoreNextHudTiming = false;
      return;
    }
    _ignoreNextHudTiming = false;
    _recentTimings.addAll(timings);

    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsedMs = now - _windowStartMs;
    if (elapsedMs < 400 || _recentTimings.isEmpty) return;

    double totalUi = 0;
    double totalRaster = 0;
    for (final t in _recentTimings) {
      totalUi += t.buildDuration.inMicroseconds / 1000.0;
      totalRaster += t.rasterDuration.inMicroseconds / 1000.0;
    }
    final count = _recentTimings.length;
    final calculatedFps = ((count * 1000.0) / elapsedMs).round();

    _recentTimings.clear();
    _windowStartMs = now;
    _ignoreNextHudTiming = true;
    setState(() {
      _fps = calculatedFps.clamp(0, 1000);
      _uiMs = totalUi / count;
      _rasterMs = totalRaster / count;
    });
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: IgnorePointer(
        child: SafeArea(
          child: Align(
            alignment: Alignment.topRight,
            child: Padding(
              padding: const EdgeInsets.only(top: 8, right: 12),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.18),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _fps >= 55
                            ? const Color(0xFF34C759)
                            : const Color(0xFFFF9500),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '$_fps FPS',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        fontFamily: 'monospace',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'UI: ${_uiMs.toStringAsFixed(1)}ms',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Raster: ${_rasterMs.toStringAsFixed(1)}ms',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
