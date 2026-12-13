import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../models/stroke.dart';

enum SymmetryMode { off, vertical, horizontal, quad, radial }

/// Drawing symmetry. An editor preference: never stored in a document, the
/// copies it produces are ordinary strokes.
@immutable
class SymmetrySettings {
  const SymmetrySettings({
    this.mode = SymmetryMode.off,
    this.segments = 6,
    this.mirror = false,
    this.center,
  });

  static const int minSegments = 2;

  /// Upper bound of strokes one gesture may produce, the original included.
  static const int maxCopies = 12;

  final SymmetryMode mode;

  /// Requested radial segments; see [effectiveSegments].
  final int segments;

  /// Radial mode only: every segment is also mirrored.
  final bool mirror;

  /// Axis crossing in document coordinates; null follows the document center.
  final Offset? center;

  bool get isActive => mode != SymmetryMode.off;

  static int maxSegmentsFor(bool mirror) => mirror ? maxCopies ~/ 2 : maxCopies;

  int get effectiveSegments =>
      segments.clamp(minSegments, maxSegmentsFor(mirror));

  /// A stored center that falls outside this document is ignored.
  Offset centerFor(Size document) {
    final custom = center;
    if (custom != null && (Offset.zero & document).contains(custom)) {
      return custom;
    }
    return document.center(Offset.zero);
  }

  /// Transforms of the additional copies (the identity is not included).
  List<SymmetryTransform> transforms(Size document) {
    final c = centerFor(document);
    SymmetryTransform linear(double a, double b, double cc, double d) =>
        SymmetryTransform(
          a,
          b,
          cc,
          d,
          c.dx - (a * c.dx + b * c.dy),
          c.dy - (cc * c.dx + d * c.dy),
        );

    switch (mode) {
      case SymmetryMode.off:
        return const [];
      case SymmetryMode.vertical:
        return [linear(-1, 0, 0, 1)];
      case SymmetryMode.horizontal:
        return [linear(1, 0, 0, -1)];
      case SymmetryMode.quad:
        return [linear(-1, 0, 0, 1), linear(1, 0, 0, -1), linear(-1, 0, 0, -1)];
      case SymmetryMode.radial:
        final count = effectiveSegments;
        return [
          for (var i = 0; i < count; i++) ...[
            if (i > 0)
              linear(
                math.cos(2 * math.pi * i / count),
                -math.sin(2 * math.pi * i / count),
                math.sin(2 * math.pi * i / count),
                math.cos(2 * math.pi * i / count),
              ),
            // Rotation applied after a left-right mirror.
            if (mirror)
              linear(
                -math.cos(2 * math.pi * i / count),
                -math.sin(2 * math.pi * i / count),
                -math.sin(2 * math.pi * i / count),
                math.cos(2 * math.pi * i / count),
              ),
          ],
        ];
    }
  }

  SymmetrySettings copyWith({
    SymmetryMode? mode,
    int? segments,
    bool? mirror,
    Offset? center,
  }) => SymmetrySettings(
    mode: mode ?? this.mode,
    segments: segments ?? this.segments,
    mirror: mirror ?? this.mirror,
    center: center ?? this.center,
  );

  SymmetrySettings resetCenter() =>
      SymmetrySettings(mode: mode, segments: segments, mirror: mirror);

  String encode() => jsonEncode({
    'mode': mode.name,
    'segments': segments,
    'mirror': mirror,
    if (center != null) 'x': center!.dx,
    if (center != null) 'y': center!.dy,
  });

  static SymmetrySettings decode(String? text) {
    if (text == null) return const SymmetrySettings();
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      final x = json['x'];
      final y = json['y'];
      return SymmetrySettings(
        mode: SymmetryMode.values.firstWhere(
          (value) => value.name == json['mode'],
          orElse: () => SymmetryMode.off,
        ),
        segments: ((json['segments'] as num?)?.toInt() ?? 6).clamp(
          minSegments,
          maxCopies,
        ),
        mirror: json['mirror'] == true,
        center: x is num && y is num
            ? Offset(x.toDouble(), y.toDouble())
            : null,
      );
    } on Object catch (error) {
      debugPrint('Could not read symmetry settings: $error');
      return const SymmetrySettings();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SymmetrySettings &&
      other.mode == mode &&
      other.segments == segments &&
      other.mirror == mirror &&
      other.center == center;

  @override
  int get hashCode => Object.hash(mode, segments, mirror, center);
}

/// An isometry of the document plane: `(a b; c d) p + (tx, ty)`.
@immutable
class SymmetryTransform {
  const SymmetryTransform(this.a, this.b, this.c, this.d, this.tx, this.ty);

  final double a, b, c, d, tx, ty;

  Offset apply(Offset p) =>
      Offset(a * p.dx + b * p.dy + tx, c * p.dx + d * p.dy + ty);

  StrokePoint applyPoint(StrokePoint point) => StrokePoint(
    position: apply(point.position),
    pressure: point.pressure,
    tilt: point.tilt,
  );
}
