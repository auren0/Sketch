import 'dart:math' as math;
import 'dart:ui';

import '../models/stroke.dart';

/// Converts raw pointer samples into stable stroke samples.
///
/// Responsibilities:
/// - pressure/tilt smoothing;
/// - configurable input stabilization (an exponential moving average);
/// - distance-based interpolation so fast pointer movements still produce a
///   continuous width and enough samples for textured brushes.
class StrokeSampler {
  StrokeSampler({
    required this.smoothing,
    required this.spacing,
    required this.size,
    this.maxPoints,
  });

  final double smoothing;
  final double spacing;
  final double size;
  final int? maxPoints;

  final List<StrokePoint> points = [];

  Offset? _smoothedPosition;
  double _smoothedPressure = 1;
  double _smoothedTilt = 0;
  Offset? _lastRaw;
  bool _started = false;

  bool get isEmpty => points.isEmpty;

  double get _smoothingAlpha {
    // 0 -> follow the pointer directly with zero added latency;
    // 1 -> strong weighted moving average stabilization.
    final clamped = smoothing.clamp(0.0, 1.0);
    if (clamped <= 0.0001) return 1.0;
    return (1.0 - clamped * 0.85).clamp(0.10, 1.0).toDouble();
  }

  double get _sampleStep => math.max(0.75, size * spacing * 0.5);

  void begin(Offset position, double pressure, double tilt) {
    points.clear();
    _started = true;
    _smoothedPosition = position;
    _smoothedPressure = pressure.clamp(0.0, 1.0).toDouble();
    _smoothedTilt = tilt.clamp(0.0, math.pi / 2).toDouble();
    _lastRaw = position;
    points.add(
      StrokePoint(
        position: position,
        pressure: _smoothedPressure,
        tilt: _smoothedTilt,
      ),
    );
  }

  void add(Offset position, double pressure, double tilt) {
    if (!_started) {
      begin(position, pressure, tilt);
      return;
    }

    final lastRaw = _lastRaw;
    if (lastRaw != null &&
        (position - lastRaw).distanceSquared < 0.0025 &&
        (pressure - _smoothedPressure).abs() < 0.001) {
      return;
    }
    _lastRaw = position;

    final alpha = _smoothingAlpha;
    if (alpha >= 0.9999) {
      // Zero stabilization: pass raw pointer position through with zero latency.
      _smoothedPosition = position;
    } else {
      _smoothedPosition = Offset.lerp(_smoothedPosition, position, alpha);
    }
    _smoothedPressure =
        _smoothedPressure +
        (pressure.clamp(0.0, 1.0).toDouble() - _smoothedPressure) * 0.55;
    _smoothedTilt =
        _smoothedTilt +
        (tilt.clamp(0.0, math.pi / 2).toDouble() - _smoothedTilt) * 0.35;

    _emitTo(_smoothedPosition ?? position, _smoothedPressure, _smoothedTilt);
  }

  /// Appends a stationary sample for time-based spray emission (e.g. airbrush).
  void addStationary(Offset position, double pressure, double tilt) {
    if (!_started) {
      begin(position, pressure, tilt);
      return;
    }
    if (maxPoints != null && points.length >= maxPoints!) return;
    points.add(
      StrokePoint(
        position: position,
        pressure: pressure.clamp(0.0, 1.0).toDouble(),
        tilt: tilt.clamp(0.0, math.pi / 2).toDouble(),
      ),
    );
  }

  /// Adds the final pointer-up sample. When stabilization is active, smoothly
  /// catches up from the stabilized tail to the exact pointer-up position.
  void finish(Offset position, double pressure, double tilt) {
    if (!_started) {
      begin(position, pressure, tilt);
      return;
    }
    final targetPressure = pressure.clamp(0.0, 1.0).toDouble();
    final targetTilt = tilt.clamp(0.0, math.pi / 2).toDouble();
    final startPos = _smoothedPosition;
    if (smoothing > 0.0001 &&
        startPos != null &&
        (position - startPos).distanceSquared > 0.25) {
      final startPressure = _smoothedPressure;
      final startTilt = _smoothedTilt;
      const catchUpSteps = 3;
      for (var i = 1; i < catchUpSteps; i++) {
        final t = i / catchUpSteps;
        final eased = 1 - (1 - t) * (1 - t);
        _emitTo(
          Offset.lerp(startPos, position, eased)!,
          _lerp(startPressure, targetPressure, eased),
          _lerp(startTilt, targetTilt, eased),
        );
      }
    }
    _smoothedPosition = position;
    _smoothedPressure = targetPressure;
    _smoothedTilt = targetTilt;
    _emitTo(position, _smoothedPressure, _smoothedTilt);
  }

  void _emitTo(Offset target, double pressure, double tilt) {
    final previous = points.isEmpty ? null : points.last.position;
    if (previous == null) {
      points.add(StrokePoint(position: target, pressure: pressure, tilt: tilt));
      return;
    }

    final delta = target - previous;
    final distance = delta.distance;
    if (distance < 0.05) return;

    var step = _sampleStep;
    var steps = math.max(1, (distance / step).ceil());
    if (steps > 400) {
      // Extremely fast movement: increase spacing instead of allocating an
      // unbounded number of intermediate points.
      steps = 400;
      step = distance / steps;
    }

    if (maxPoints != null && points.length >= maxPoints!) return;

    final available = maxPoints != null
        ? math.min(steps, maxPoints! - points.length)
        : steps;
    final startPressure = points.last.pressure;
    final startTilt = points.last.tilt;

    for (var index = 1; index <= available; index++) {
      final t = index / steps;
      points.add(
        StrokePoint(
          position: previous + delta * t,
          pressure: _lerp(
            startPressure,
            pressure,
            t,
          ).clamp(0.0, 1.0).toDouble(),
          tilt: _lerp(startTilt, tilt, t).clamp(0.0, math.pi / 2).toDouble(),
        ),
      );
    }
  }
}

/// Lazy-rope input stabilizer: the pen tip is towed by the pointer on a rope of
/// [radius] document pixels, so jitter shorter than the rope never reaches the
/// path. Applied to raw input before sampling, so preview and committed strokes
/// are the same. The caller finishes at the raw pointer to catch up.
class StrokeStabilizer {
  StrokeStabilizer({required this.radius, required Offset start})
    : _position = start;

  final double radius;
  Offset _position;

  Offset get position => _position;

  Offset follow(Offset pointer) {
    final delta = pointer - _position;
    final distance = delta.distance;
    if (distance > radius) {
      _position += delta * ((distance - radius) / distance);
    }
    return _position;
  }
}

double _lerp(double start, double end, double t) {
  return start + (end - start) * t;
}
