import 'dart:math' as math;
import 'dart:ui';

import '../models/brush.dart';
import '../models/ids.dart';
import '../models/stroke.dart';

enum ShapeKind { line, rectangle, ellipse, triangle }

/// Turns a drag gesture into ordinary strokes, so shapes need no new document
/// format: they render, erase, export and sync like any other stroke.
///
/// Strokes use the marker engine at full hardness, which draws a single
/// constant-width path. A fill is one back-and-forth stroke (scanlines) plus
/// the contour inset by half its width, whose outer edge is the shape itself.
abstract final class ShapeGeometry {
  /// Drags shorter than this (document px) do not create a shape.
  static const double minExtent = 2;

  static const double _maxFillWidth = 8;

  /// Distance of the helper points that keep corners sharp: the renderer rounds
  /// a path between its neighbouring samples.
  static const double _cornerStep = 0.25;

  /// The effective end point: 45° steps for lines, equal sides otherwise.
  static Offset constrain(ShapeKind kind, Offset start, Offset end) {
    final delta = end - start;
    if (kind == ShapeKind.line) {
      const step = math.pi / 4;
      final angle = (delta.direction / step).round() * step;
      final direction = Offset.fromDirection(angle);
      final length = delta.dx * direction.dx + delta.dy * direction.dy;
      return start + direction * length;
    }
    var width = math.max(delta.dx.abs(), delta.dy.abs());
    var height = width;
    if (kind == ShapeKind.triangle) {
      width = math.max(delta.dx.abs(), delta.dy.abs() * 2 / math.sqrt(3));
      height = width * math.sqrt(3) / 2;
    }
    return start +
        Offset(delta.dx < 0 ? -width : width, delta.dy < 0 ? -height : height);
  }

  /// Strokes in paint order (fill first). Empty for a degenerate drag.
  static List<Stroke> strokes({
    required ShapeKind kind,
    required Offset start,
    required Offset end,
    required Color color,
    required double width,
    Color? fillColor,
  }) {
    if (!(end - start).distance.isFinite ||
        (end - start).distance < minExtent) {
      return const [];
    }
    if (kind == ShapeKind.line) {
      return [
        _stroke(color, width, [start, end]),
      ];
    }

    final rect = Rect.fromPoints(start, end);
    if (rect.width < minExtent || rect.height < minExtent) return const [];

    final fillWidth = (rect.shortestSide / 4).clamp(1.0, _maxFillWidth);
    return [
      if (fillColor != null)
        _stroke(
          fillColor,
          fillWidth,
          _fillPath(_contour(kind, rect, fillWidth / 2), fillWidth / 2),
        ),
      _stroke(color, width, _closed(kind, _contour(kind, rect, 0))),
    ];
  }

  /// Convex contour of the shape, optionally inset by [inset].
  static List<Offset> _contour(ShapeKind kind, Rect rect, double inset) {
    switch (kind) {
      case ShapeKind.line:
        return const [];
      case ShapeKind.rectangle:
        final r = rect.deflate(inset);
        return [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
      case ShapeKind.ellipse:
        final a = rect.width / 2 - inset;
        final b = rect.height / 2 - inset;
        final perimeter = math.pi * (a + b);
        final count = (perimeter / 6).ceil().clamp(32, 360);
        return [
          for (var i = 0; i < count; i++)
            rect.center +
                Offset(
                  a * math.cos(i * 2 * math.pi / count),
                  b * math.sin(i * 2 * math.pi / count),
                ),
        ];
      case ShapeKind.triangle:
        final corners = [rect.topCenter, rect.bottomRight, rect.bottomLeft];
        if (inset <= 0) return corners;
        final left = (corners[0] - corners[2]).distance;
        final right = (corners[0] - corners[1]).distance;
        final base = rect.width;
        final perimeter = left + right + base;
        final incenter =
            (corners[0] * base + corners[1] * left + corners[2] * right) /
            perimeter;
        final inradius = rect.width * rect.height / perimeter;
        final scale = math.max(0.0, 1 - inset / inradius);
        return [
          for (final corner in corners) incenter + (corner - incenter) * scale,
        ];
    }
  }

  static List<Offset> _closed(ShapeKind kind, List<Offset> contour) {
    final loop = [...contour, contour.first];
    return kind == ShapeKind.ellipse ? loop : _sharpen(loop);
  }

  /// Horizontal back-and-forth lines [spacing] apart, then the contour.
  static List<Offset> _fillPath(List<Offset> contour, double spacing) {
    var top = double.infinity;
    var bottom = double.negativeInfinity;
    for (final point in contour) {
      top = math.min(top, point.dy);
      bottom = math.max(bottom, point.dy);
    }
    final count = math.max(1, ((bottom - top) / spacing).ceil());
    final path = <Offset>[];
    for (var row = 0; row <= count; row++) {
      final y = top + (bottom - top) * row / count;
      var left = double.infinity;
      var right = double.negativeInfinity;
      for (var i = 0; i < contour.length; i++) {
        final a = contour[i];
        final b = contour[(i + 1) % contour.length];
        if (y < math.min(a.dy, b.dy) - 1e-6 ||
            y > math.max(a.dy, b.dy) + 1e-6) {
          continue;
        }
        final flat = (b.dy - a.dy).abs() < 1e-6;
        final t = flat ? 0.0 : ((y - a.dy) / (b.dy - a.dy)).clamp(0.0, 1.0);
        final x = a.dx + (b.dx - a.dx) * t;
        left = math.min(left, flat ? math.min(a.dx, b.dx) : x);
        right = math.max(right, flat ? math.max(a.dx, b.dx) : x);
      }
      if (left > right) continue;
      final ends = [Offset(left, y), Offset(right, y)];
      path.addAll(row.isEven ? ends : ends.reversed);
    }
    path
      ..addAll(contour)
      ..add(contour.first);
    return _sharpen(path);
  }

  static List<Offset> _sharpen(List<Offset> corners) {
    final result = <Offset>[corners.first];
    for (var i = 1; i < corners.length; i++) {
      final from = corners[i - 1];
      final to = corners[i];
      final delta = to - from;
      final length = delta.distance;
      if (length > _cornerStep * 3) {
        final step = delta / length * _cornerStep;
        result
          ..add(from + step)
          ..add(to - step);
      }
      result.add(to);
    }
    return result;
  }

  static Stroke _stroke(Color color, double width, List<Offset> positions) {
    return Stroke(
      id: newId(),
      tool: EditorTool.marker,
      color: color,
      size: width.clamp(BrushSpec.minSize, BrushSpec.maxSize).toDouble(),
      opacity: 1,
      hardness: 1,
      smoothing: 0,
      spacing: 0.08,
      pressureEnabled: false,
      tiltEnabled: false,
      seed: 1,
      points: List<StrokePoint>.unmodifiable([
        for (final position in positions)
          StrokePoint(position: position, pressure: 1, tilt: 0),
      ]),
    );
  }
}
