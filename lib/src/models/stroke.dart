import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'brush.dart';
import 'ids.dart';
import 'point_codec.dart';

/// One sample of a stroke in document coordinates.
@immutable
class StrokePoint {
  const StrokePoint({
    required this.position,
    required this.pressure,
    required this.tilt,
  });

  final Offset position;

  /// Normalized 0..1. Mouse/touch produce 1.0, stylus reports real pressure.
  final double pressure;

  /// Tilt in radians from the surface normal, 0 when unsupported.
  final double tilt;

  StrokePoint copyWith({Offset? position, double? pressure, double? tilt}) {
    return StrokePoint(
      position: position ?? this.position,
      pressure: (pressure ?? this.pressure).clamp(0.0, 1.0).toDouble(),
      tilt: (tilt ?? this.tilt).clamp(0.0, 1.5707963267948966).toDouble(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'x': position.dx,
      'y': position.dy,
      'pressure': pressure,
      'tilt': tilt,
    };
  }

  factory StrokePoint.fromJson(Map<String, dynamic> json) {
    final x = json['x'];
    final y = json['y'];
    if (x is! num || y is! num) {
      throw const FormatException('Stroke point coordinates must be numbers');
    }
    return StrokePoint(
      position: Offset(x.toDouble(), y.toDouble()),
      pressure: _double(json['pressure'], 1).clamp(0.0, 1.0).toDouble(),
      tilt: _double(json['tilt'], 0).clamp(0.0, 1.5707963267948966).toDouble(),
    );
  }
}

/// Immutable, self-describing stroke.
///
/// A stroke owns every property needed to render it, including brush
/// parameters. Changing the current brush settings or the built-in defaults
/// never changes old artwork.
final Expando<String> _packedPoints = Expando<String>();
final Expando<Rect> _cachedBounds = Expando<Rect>();

@immutable
class Stroke {
  const Stroke({
    required this.id,
    required this.tool,
    required this.color,
    required this.size,
    required this.opacity,
    required this.hardness,
    required this.smoothing,
    required this.spacing,
    required this.pressureEnabled,
    required this.tiltEnabled,
    required this.seed,
    required this.points,
    this.atop = false,
  });

  final String id;
  final EditorTool tool;
  final Color color;

  /// Diameter in document pixels.
  final double size;
  final double opacity;
  final double hardness;
  final double smoothing;
  final double spacing;
  final bool pressureEnabled;
  final bool tiltEnabled;
  final int seed;
  final List<StrokePoint> points;

  /// Painted only over what the layer already shows (drawn with alpha lock).
  final bool atop;

  /// A copy with the given changes; everything else, identity too, is kept.
  Stroke copyWith({
    String? id,
    double? size,
    List<StrokePoint>? points,
    bool? atop,
  }) {
    return Stroke(
      id: id ?? this.id,
      tool: tool,
      color: color,
      size: size ?? this.size,
      opacity: opacity,
      hardness: hardness,
      smoothing: smoothing,
      spacing: spacing,
      pressureEnabled: pressureEnabled,
      tiltEnabled: tiltEnabled,
      seed: seed,
      points: points ?? this.points,
      atop: atop ?? this.atop,
    );
  }

  bool get isEmpty => points.isEmpty;

  bool get isEraser => tool == EditorTool.eraser;

  /// Bounds in document coordinates, expanded for the brush radius.
  Rect get bounds => _cachedBounds[this] ??= _computeBounds();

  Rect _computeBounds() {
    if (points.isEmpty) return Rect.zero;

    var left = double.infinity;
    var top = double.infinity;
    var right = double.negativeInfinity;
    var bottom = double.negativeInfinity;

    for (final point in points) {
      final position = point.position;
      if (position.dx < left) left = position.dx;
      if (position.dy < top) top = position.dy;
      if (position.dx > right) right = position.dx;
      if (position.dy > bottom) bottom = position.dy;
    }

    final spread = tool == EditorTool.airbrush ? size * 1.2 : size * 1.15;
    return Rect.fromLTRB(
      left - spread - 2,
      top - spread - 2,
      right + spread + 2,
      bottom + spread + 2,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'tool': tool.name,
      'color': color.toARGB32(),
      'size': size,
      'opacity': opacity,
      'hardness': hardness,
      'smoothing': smoothing,
      'spacing': spacing,
      'pressure': pressureEnabled,
      'tilt': tiltEnabled,
      'seed': seed,
      // v3: compact delta/varint encoding. Older files use a `points` list.
      'pq': _packedPoints[this] ??= PointCodec.encode(points),
      if (atop) 'atop': true,
    };
  }

  /// Accepts both the current format and the v1 project format where strokes
  /// had only `tool`, `color`, `width` and `points`.
  factory Stroke.fromJson(Map<String, dynamic> json) {
    final tool = _toolFromLegacy(json['tool'] as String?);
    final defaults = BrushSpec.defaults(tool);
    final rawPoints = json['points'];

    // v1 stored a tool-specific base width and multiplied it while rendering
    // (marker ×3, eraser ×4, pencil ×0.75). Scaling legacy widths keeps
    // imported drawings visually close to the originals.
    final isLegacy = !json.containsKey('size') && json['width'] is num;
    final legacyScale = switch (tool) {
      EditorTool.marker => 3.0,
      EditorTool.eraser => 4.0,
      EditorTool.pencil => 0.75,
      _ => 1.0,
    };

    final points = <StrokePoint>[];
    final packed = json['pq'];
    if (packed is String) {
      points.addAll(PointCodec.decode(packed));
    } else if (rawPoints is List) {
      for (final raw in rawPoints) {
        if (raw is Map) {
          try {
            points.add(StrokePoint.fromJson(Map<String, dynamic>.from(raw)));
          } catch (error) {
            debugPrint('Skipping corrupt stroke point: $error');
          }
        }
      }
    }

    return Stroke(
      id: json['id'] as String? ?? newId(),
      tool: tool,
      color: _color(json['color'], defaults.color),
      size:
          (_double(json['size'] ?? json['width'], defaults.size) *
                  (isLegacy ? legacyScale : 1.0))
              .clamp(BrushSpec.minSize, BrushSpec.maxSize)
              .toDouble(),
      opacity: _double(
        json['opacity'],
        defaults.opacity,
      ).clamp(0.01, 1.0).toDouble(),
      hardness: _double(
        json['hardness'],
        defaults.hardness,
      ).clamp(0.0, 1.0).toDouble(),
      smoothing: _double(
        json['smoothing'],
        defaults.smoothing,
      ).clamp(0.0, 0.95).toDouble(),
      spacing: _double(
        json['spacing'],
        defaults.spacing,
      ).clamp(0.03, 2.0).toDouble(),
      pressureEnabled: json['pressure'] as bool? ?? defaults.pressureEnabled,
      tiltEnabled: json['tilt'] as bool? ?? defaults.tiltEnabled,
      seed: (json['seed'] as num?)?.toInt() ?? _stableSeed(json),
      points: List<StrokePoint>.unmodifiable(points),
      atop: json['atop'] == true,
    );
  }

  /// Builds a committed stroke from an active brush configuration.
  factory Stroke.fromBrush({
    required String id,
    required BrushSpec brush,
    required int seed,
    required List<StrokePoint> points,
  }) {
    return Stroke(
      id: id,
      tool: brush.tool,
      color: brush.color,
      size: brush.size,
      opacity: brush.opacity,
      hardness: brush.hardness,
      smoothing: brush.smoothing,
      spacing: brush.spacing,
      pressureEnabled: brush.pressureEnabled,
      tiltEnabled: brush.tiltEnabled,
      seed: seed,
      points: List<StrokePoint>.unmodifiable(points),
    );
  }
}

EditorTool _toolFromLegacy(String? name) {
  return switch (name) {
    'pen' => EditorTool.ink,
    'pencil' => EditorTool.pencil,
    'ink' => EditorTool.ink,
    'marker' => EditorTool.marker,
    'highlighter' => EditorTool.highlighter,
    'airbrush' => EditorTool.airbrush,
    'pixel' => EditorTool.pixel,
    'eraser' => EditorTool.eraser,
    _ => EditorTool.ink,
  };
}

double _double(Object? value, double fallback) {
  final number = value is num ? value.toDouble() : null;
  return number == null || !number.isFinite ? fallback : number;
}

Color _color(Object? value, Color fallback) {
  if (value is num) return Color(value.toInt());
  return fallback;
}

int _stableSeed(Map<String, dynamic> json) {
  final text = json.toString();
  var hash = 17;
  for (final code in text.codeUnits) {
    hash = 0x1fffffff & (hash * 31 + code);
  }
  return hash == 0 ? 1 : hash;
}

String newStrokeId() => newId();
