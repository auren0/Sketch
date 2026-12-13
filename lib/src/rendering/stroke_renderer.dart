import 'dart:math' as math;
import 'dart:ui';

import '../models/brush.dart';
import '../models/raster.dart';
import '../models/stroke.dart';
import '../models/text_item.dart';
import 'raster_images.dart';

/// Renders every brush engine from self-describing stroke data.
///
/// Brushes fall into two families:
/// - continuous brushes (pencil, ink, marker, highlighter, eraser) draw a
///   smoothed, optionally variable-width path;
/// - textured brushes (airbrush) scatter deterministic particles along the
///   path; the pixel brush draws aliased snapped segments.
///
/// Stroke opacity is applied to a whole group, never to each segment, so a
/// semi-transparent stroke does not get darker at every joint.
const double _kDiscSpacingFactor = 0.3;
const double _kMinDiscSpacing = 0.3;
const int _kMaxDiscsPerSegment = 64;

abstract final class StrokeRenderer {
  static void paint(
    Canvas canvas,
    Stroke stroke, {
    double? previewScale,
    RasterImageCache? images,
  }) {
    if (stroke is RasterItem) {
      _paintRaster(canvas, stroke, images ?? RasterImageCache.main);
      return;
    }
    if (stroke.atop) {
      // The whole stroke is combined, so its own parts overlap as usual.
      canvas.saveLayer(
        stroke.bounds.inflate(stroke.size),
        Paint()..blendMode = BlendMode.srcATop,
      );
    }
    if (stroke is TextItem) {
      _paintText(canvas, stroke);
    } else {
      _paint(
        canvas,
        tool: stroke.tool,
        color: stroke.color,
        size: stroke.size,
        opacity: stroke.opacity,
        hardness: stroke.hardness,
        spacing: stroke.spacing,
        pressureEnabled: stroke.pressureEnabled,
        tiltEnabled: stroke.tiltEnabled,
        seed: stroke.seed,
        points: stroke.points,
        previewScale: previewScale,
      );
    }
    if (stroke.atop) canvas.restore();
  }

  /// Glyphs are drawn through the item transform, so they stay vector sharp.
  static void _paintText(Canvas canvas, TextItem item) {
    final size = item.boxSize;
    canvas.save();
    canvas.translate(item.center.dx, item.center.dy);
    canvas.rotate(item.rotation);
    canvas.scale(item.scaleX, item.scaleY);
    if (item.look.fakeItalic) canvas.skew(-0.2, 0);
    item.painter.paint(canvas, Offset(-size.width / 2, -size.height / 2));
    canvas.restore();
  }

  static void _paintRaster(
    Canvas canvas,
    RasterItem item,
    RasterImageCache images,
  ) {
    final image = images[item.asset.hash];
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..blendMode = item.atop
          ? BlendMode.srcATop
          : item.behind
          ? BlendMode.dstOver
          : BlendMode.srcOver;
    final target = Rect.fromCenter(
      center: Offset.zero,
      width: item.width.toDouble(),
      height: item.height.toDouble(),
    );
    canvas.save();
    canvas.translate(item.center.dx, item.center.dy);
    canvas.rotate(item.rotation);
    canvas.scale(item.scaleX, item.scaleY);
    if (image != null) {
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        target,
        paint,
      );
    } else if (images.hasFailed(item.asset.hash)) {
      // Keep the missing image visible instead of silently dropping it.
      canvas.drawRect(target, paint..color = const Color(0x66808080));
    }
    canvas.restore();
  }

  static void paintLive(
    Canvas canvas, {
    required BrushSpec brush,
    required List<StrokePoint> points,
    required int seed,
  }) {
    _paint(
      canvas,
      tool: brush.tool,
      color: brush.color,
      size: brush.size,
      opacity: brush.opacity,
      hardness: brush.hardness,
      spacing: brush.spacing,
      pressureEnabled: brush.pressureEnabled,
      tiltEnabled: brush.tiltEnabled,
      seed: seed,
      points: points,
    );
  }

  static Rect boundsFor({
    required EditorTool tool,
    required double size,
    required List<StrokePoint> points,
  }) {
    if (points.isEmpty) return Rect.zero;
    var left = double.infinity;
    var top = double.infinity;
    var right = double.negativeInfinity;
    var bottom = double.negativeInfinity;

    for (final point in points) {
      final position = point.position;
      left = math.min(left, position.dx);
      top = math.min(top, position.dy);
      right = math.max(right, position.dx);
      bottom = math.max(bottom, position.dy);
    }

    // Soft haloes can extend beyond the nominal stroke radius. Keep group
    // opacity layer bounds large enough not to clip their fringe.
    final spread = tool == EditorTool.airbrush ? size * 1.2 : size * 1.15;
    return Rect.fromLTRB(
      left - spread - 2,
      top - spread - 2,
      right + spread + 2,
      bottom + spread + 2,
    );
  }

  static void _paint(
    Canvas canvas, {
    required EditorTool tool,
    required Color color,
    required double size,
    required double opacity,
    required double hardness,
    required double spacing,
    required bool pressureEnabled,
    required bool tiltEnabled,
    required int seed,
    required List<StrokePoint> points,
    double? previewScale,
  }) {
    if (points.isEmpty) return;
    if (size <= 0 || !size.isFinite) return;

    final bounds = boundsFor(tool: tool, size: size, points: points);
    if (!bounds.isFinite) return;

    if (tool == EditorTool.eraser) {
      _paintEraser(
        canvas,
        points: points,
        size: size,
        opacity: opacity.clamp(0.01, 1.0).toDouble(),
        hardness: hardness,
        pressureEnabled: pressureEnabled,
        tiltEnabled: tiltEnabled,
      );
      return;
    }

    final normalizedOpacity = opacity.clamp(0.01, 1.0).toDouble();

    // Impeller 3.47 fails to apply inherited group opacity to a mask-blurred
    // marker path: the internal mask-blur contents does not accept opacity and
    // logs `Contents::SetInheritedOpacity...`. Marker is rendered without a
    // MaskFilter (see `_paintMarker`), and marker/highlighter each draw one
    // constant-width path, so multiplying the paint alpha is mathematically
    // equivalent to a group layer. Brushes that draw many overlapping segments
    // still need the group layer to avoid darkening at joints.
    final appliesOpacityToPaint =
        tool == EditorTool.marker || tool == EditorTool.highlighter;
    final grouped = normalizedOpacity < 0.999 && !appliesOpacityToPaint;
    if (grouped) {
      canvas.saveLayer(
        bounds,
        Paint()..color = Color.fromRGBO(255, 255, 255, normalizedOpacity),
      );
    }

    switch (tool) {
      case EditorTool.pencil:
        _paintPencil(
          canvas,
          color: color,
          size: size,
          hardness: hardness,
          pressureEnabled: pressureEnabled,
          tiltEnabled: tiltEnabled,
          seed: seed,
          points: points,
        );
      case EditorTool.ink:
        _paintInk(
          canvas,
          color: color,
          size: size,
          hardness: hardness,
          pressureEnabled: pressureEnabled,
          tiltEnabled: tiltEnabled,
          points: points,
        );
      case EditorTool.marker:
        _paintMarker(
          canvas,
          color: color,
          size: size,
          hardness: hardness,
          opacity: normalizedOpacity,
          points: points,
        );
      case EditorTool.highlighter:
        _paintHighlighter(
          canvas,
          color: color,
          size: size,
          opacity: normalizedOpacity,
          points: points,
        );
      case EditorTool.airbrush:
        _paintAirbrush(
          canvas,
          color: color,
          size: size,
          hardness: hardness,
          spacing: spacing,
          pressureEnabled: pressureEnabled,
          tiltEnabled: tiltEnabled,
          seed: seed,
          points: points,
          previewScale: previewScale,
        );
      case EditorTool.pixel:
        _paintPixel(canvas, color: color, size: size, points: points);
      case EditorTool.eraser:
      case EditorTool.eyedropper:
        break;
    }

    if (grouped) canvas.restore();
  }

  static void _paintInk(
    Canvas canvas, {
    required Color color,
    required double size,
    required double hardness,
    required bool pressureEnabled,
    required bool tiltEnabled,
    required List<StrokePoint> points,
  }) {
    final tilt = tiltEnabled ? _averageTilt(points) : 0.0;
    final tiltBoost = 1 + tilt * 0.18;
    double widthOf(StrokePoint point) {
      final pressure = pressureEnabled ? point.pressure : 1.0;
      return size * (0.22 + 0.78 * pressure) * tiltBoost;
    }

    _paintSoftHalo(
      canvas,
      points: points,
      color: color,
      hardness: hardness,
      widthOf: widthOf,
    );

    final paint = _basePaint(color);
    _paintVariable(canvas, points, paint, widthOf);
  }

  static void _paintPencil(
    Canvas canvas, {
    required Color color,
    required double size,
    required double hardness,
    required bool pressureEnabled,
    required bool tiltEnabled,
    required int seed,
    required List<StrokePoint> points,
  }) {
    final tilt = tiltEnabled ? _averageTilt(points) : 0.0;
    final tiltBoost = 1 + tilt * 0.25;
    double widthOf(StrokePoint point) {
      final pressure = pressureEnabled ? point.pressure : 1.0;
      return size * (0.3 + 0.7 * pressure) * tiltBoost;
    }

    _paintSoftHalo(
      canvas,
      points: points,
      color: color,
      hardness: hardness,
      widthOf: widthOf,
    );

    final paint = _basePaint(color.withValues(alpha: 0.92));
    _paintVariable(canvas, points, paint, widthOf);

    // Sparse graphite grain. Deterministic and bounded so long strokes stay
    // cheap.
    final random = StrokeRandom(seed ^ 0x51ed270b);
    final grainPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.fill
      ..color = color.withValues(alpha: 0.13);
    final limit = math.min(points.length, 1600);
    for (var index = 0; index < limit; index += 2) {
      final point = points[index];
      final radius = size * random.range(0.08, 0.22);
      final spread = size * 0.34;
      final offsets = Offset(
        random.signed() * spread,
        random.signed() * spread,
      );
      canvas.drawCircle(
        point.position + offsets,
        math.max(0.2, radius),
        grainPaint,
      );
    }
  }

  static void _paintMarker(
    Canvas canvas, {
    required Color color,
    required double size,
    required double hardness,
    required double opacity,
    required List<StrokePoint> points,
  }) {
    // Do not use MaskFilter here. Impeller 3.47 represents a blurred marker
    // path as mask-blur contents, which do not accept the inherited opacity of
    // a parent layer/stroke group and log an ImpellerValidationBreak. Layered
    // constant-width passes are mask-free: they preserve alpha compositing,
    // respect layer opacity, and approximate the same soft edge.
    final effectiveColor = color.withValues(alpha: color.a * opacity);
    final paint = _basePaint(effectiveColor);
    final softness = (1 - hardness).clamp(0.0, 1.0).toDouble();

    if (softness <= 0.03) {
      _paintConstantPath(canvas, points, paint, size);
      return;
    }

    const widthFactors = [0.60, 0.40, 0.20];
    const haloAlphaFactors = [0.06, 0.12, 0.22];
    final targetAlpha = effectiveColor.a;

    var haloTransparency = 1.0;
    for (final factor in haloAlphaFactors) {
      haloTransparency *= 1 - targetAlpha * factor;
    }
    final haloAlpha = 1 - haloTransparency;
    final coreAlpha = haloAlpha >= 0.999
        ? targetAlpha
        : ((targetAlpha - haloAlpha) / (1 - haloAlpha))
              .clamp(0.0, 1.0)
              .toDouble();

    for (var pass = 0; pass < widthFactors.length; pass++) {
      paint.color = effectiveColor.withValues(
        alpha: targetAlpha * haloAlphaFactors[pass],
      );
      _paintConstantPath(
        canvas,
        points,
        paint,
        size * (1 + softness * widthFactors[pass]),
      );
    }

    // The wide halo passes also cover the centre. Compensate the core alpha so
    // the final centre opacity matches the requested marker opacity instead of
    // accumulating to a darker value.
    paint.color = effectiveColor.withValues(alpha: coreAlpha);
    _paintConstantPath(canvas, points, paint, size);
  }

  static void _paintHighlighter(
    Canvas canvas, {
    required Color color,
    required double size,
    required double opacity,
    required List<StrokePoint> points,
  }) {
    final paint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color.withValues(alpha: color.a * opacity);
    _paintConstantPath(canvas, points, paint, size);
  }

  static void _paintAirbrush(
    Canvas canvas, {
    required Color color,
    required double size,
    required double hardness,
    required double spacing,
    required bool pressureEnabled,
    required bool tiltEnabled,
    required int seed,
    required List<StrokePoint> points,
    double? previewScale,
  }) {
    final random = StrokeRandom(seed);
    final minStepOverride = previewScale != null && previewScale > 0
        ? 1.5 / previewScale
        : null;
    paintAirbrushChunk(
      canvas,
      color: color,
      size: size,
      hardness: hardness,
      spacing: spacing,
      pressureEnabled: pressureEnabled,
      tiltEnabled: tiltEnabled,
      random: random,
      points: points,
      maxSamples: previewScale != null ? 1200 : null,
      minStepOverride: minStepOverride,
    );
  }

  static double paintAirbrushChunk(
    Canvas canvas, {
    required Color color,
    required double size,
    required double hardness,
    required double spacing,
    required bool pressureEnabled,
    required bool tiltEnabled,
    required StrokeRandom random,
    required List<StrokePoint> points,
    int? maxSamples,
    double? minStepOverride,
    double? initialRemaining,
    bool includeFirstPoint = true,
    bool includeLastPoint = true,
  }) {
    final baseStep = math.max(0.75, size * math.max(0.03, spacing) * 1.2);
    final effectiveStep = minStepOverride != null
        ? math.max(baseStep, minStepOverride)
        : baseStep;
    final result = _samplePath(
      points,
      step: effectiveStep,
      maxSamples: maxSamples,
      initialRemaining: initialRemaining,
      includeFirstPoint: includeFirstPoint,
      includeLastPoint: includeLastPoint,
    );
    final sampled = result.samples;

    final tilt = tiltEnabled ? _averageTilt(points) : 0.0;
    final tiltSpread = 1 + tilt * 0.9;
    final softness = (1 - hardness).clamp(0.0, 1.0).toDouble();
    final dotPaint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.fill;

    for (final sample in sampled) {
      final pressure = pressureEnabled ? sample.pressure : 1.0;
      final spread =
          size * (0.24 + 0.24 * pressure) * (1 + softness * 0.6) * tiltSpread;
      final burst = 3 + (size / 24).clamp(0, 3).toInt();
      dotPaint.color = color.withValues(
        alpha: (0.11 + 0.1 * random.next()).clamp(0.04, 0.3).toDouble(),
      );

      for (var index = 0; index < burst; index++) {
        final angle = random.next() * math.pi * 2;
        final distance = spread * math.sqrt(random.next());
        final offset = Offset(
          math.cos(angle) * distance,
          math.sin(angle) * distance,
        );
        final radius = math.max(
          0.25,
          size *
              random.range(0.035, 0.085) *
              (0.55 + 0.45 * pressure) *
              (1 + softness * 0.75),
        );
        canvas.drawCircle(sample.position + offset, radius, dotPaint);
      }
    }
    return result.remaining;
  }

  static void _paintPixel(
    Canvas canvas, {
    required Color color,
    required double size,
    required List<StrokePoint> points,
  }) {
    final width = math.max(1.0, size.roundToDouble());
    final paint = Paint()
      ..isAntiAlias = false
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square
      ..strokeJoin = StrokeJoin.miter
      ..strokeWidth = width
      ..color = color;

    Offset snap(Offset value) =>
        Offset(value.dx.roundToDouble(), value.dy.roundToDouble());

    if (points.length == 1) {
      final center = snap(points.first.position);
      canvas.drawRect(
        Rect.fromCenter(center: center, width: width, height: width),
        paint..style = PaintingStyle.fill,
      );
      return;
    }

    var previous = snap(points.first.position);
    for (var index = 1; index < points.length; index++) {
      final next = snap(points[index].position);
      if (next == previous) continue;
      canvas.drawLine(previous, next, paint);
      previous = next;
    }
  }

  static void _paintEraser(
    Canvas canvas, {
    required List<StrokePoint> points,
    required double size,
    required double opacity,
    required double hardness,
    required bool pressureEnabled,
    required bool tiltEnabled,
  }) {
    final tilt = tiltEnabled ? _averageTilt(points) : 0.0;
    double widthOf(StrokePoint point) {
      final pressure = pressureEnabled ? point.pressure : 1.0;
      return size * (0.45 + 0.55 * pressure) * (1 + tilt * 0.2);
    }

    final softness = (1 - hardness).clamp(0.0, 1.0).toDouble();
    if (softness > 0.03) {
      const haloFactors = [0.12, 0.06];
      var haloAlpha = 0.0;
      for (final factor in haloFactors) {
        haloAlpha = 1 - (1 - haloAlpha) * (1 - opacity * factor);
      }
      final coreAlpha = haloAlpha >= 0.999
          ? opacity
          : (1 - (1 - opacity) / (1 - haloAlpha)).clamp(0.0, 1.0).toDouble();

      for (final factor in haloFactors) {
        final paint = Paint()
          ..isAntiAlias = true
          ..blendMode = BlendMode.dstOut
          ..color = Color.fromRGBO(0, 0, 0, opacity * factor);
        _paintVariable(
          canvas,
          points,
          paint,
          (point) => widthOf(point) * (1 + softness * factor * 2.2),
        );
      }

      final core = Paint()
        ..isAntiAlias = true
        ..blendMode = BlendMode.dstOut
        ..color = Color.fromRGBO(0, 0, 0, coreAlpha);
      _paintVariable(canvas, points, core, widthOf);
      return;
    }

    final paint = Paint()
      ..isAntiAlias = true
      ..blendMode = BlendMode.dstOut
      ..color = Color.fromRGBO(0, 0, 0, opacity);
    _paintVariable(canvas, points, paint, widthOf);
  }

  static Paint _basePaint(Color color, {bool antiAlias = true}) {
    return Paint()
      ..isAntiAlias = antiAlias
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
  }

  /// Soft edge without MaskFilter. Impeller allocates mask-blur resources per
  /// entity; applying it to every segment of a long stroke caused hundreds of
  /// MB and hundreds of milliseconds per frame. One wide, low-alpha path gives
  /// the visual fringe at a fraction of the cost.
  static void _paintSoftHalo(
    Canvas canvas, {
    required List<StrokePoint> points,
    required Color color,
    required double hardness,
    required double Function(StrokePoint point) widthOf,
  }) {
    final softness = (1 - hardness).clamp(0.0, 1.0).toDouble();
    if (softness <= 0.03) return;
    final halo = _basePaint(color.withValues(alpha: color.a * 0.12 * softness));
    _paintVariable(
      canvas,
      points,
      halo,
      (point) => widthOf(point) * (1 + softness * 0.55),
    );
  }

  /// Draws a variable-width stroke as one filled capsule-chain [Path].
  ///
  /// Each non-degenerate segment emits a convex trapezoid aligned to its own
  /// segment normal, and every bend/reversal vertex plus both endpoints receive
  /// a round join/cap oval inside the same [PathFillType.nonZero] path. This
  /// eliminates bowtie pinches, gaps, and normal spikes on sharp ~180-degree
  /// direction reversals while keeping one single draw command per stroke.
  static void _paintVariable(
    Canvas canvas,
    List<StrokePoint> points,
    Paint paint,
    double Function(StrokePoint point) widthOf,
  ) {
    if (points.isEmpty) return;

    // Collapse consecutive duplicate / near-zero-length points while preserving
    // the largest half-width at the collapsed position.
    final positions = <Offset>[];
    final halfWidths = <double>[];
    for (final point in points) {
      final pos = point.position;
      final hw = math.max(0.15, widthOf(point) / 2);
      if (positions.isNotEmpty &&
          (pos - positions.last).distanceSquared < 0.0001) {
        if (hw > halfWidths.last) halfWidths[halfWidths.length - 1] = hw;
        continue;
      }
      positions.add(pos);
      halfWidths.add(hw);
    }

    paint.style = PaintingStyle.fill;

    if (positions.length == 1) {
      canvas.drawCircle(positions.first, halfWidths.first, paint);
      return;
    }

    final outline = Path()..fillType = PathFillType.nonZero;
    outline.addOval(
      Rect.fromCircle(center: positions.first, radius: halfWidths.first),
    );

    // The ribbon is a chain of discs (nonZero union). Disc spacing is bounded
    // by a fraction of the radius, so the outline deviates from the exact
    // envelope by well under a pixel. Tangent trapezoids that share edges with
    // these discs were removed: Skia's analytic AA under-covers pixels where a
    // trapezoid edge runs tangent to an overlapping disc, which produced
    // visible gaps in dense zigzag strokes.
    Offset? prevDir;
    var carried = 0.0; // distance travelled since the last disc was emitted
    for (var i = 0; i < positions.length - 1; i++) {
      final a = positions[i];
      final b = positions[i + 1];
      final delta = b - a;
      final dist = delta.distance;
      if (dist <= 0.0001) continue;

      final dir = delta / dist;
      final rA = halfWidths[i];
      final rB = halfWidths[i + 1];

      // Disc exactly on every bend/reversal vertex keeps turnarounds round
      // and precisely placed.
      if (prevDir != null &&
          prevDir.dx * dir.dx + prevDir.dy * dir.dy < 0.999) {
        outline.addOval(Rect.fromCircle(center: a, radius: rA));
        carried = 0;
      }
      prevDir = dir;

      final spacing = math.max(
        _kMinDiscSpacing,
        _kDiscSpacingFactor * math.min(rA, rB),
      );
      if (dist / spacing > _kMaxDiscsPerSegment) {
        _addTangentQuad(outline, a, b, rA, rB, dir, dist);
        outline
          ..addOval(Rect.fromCircle(center: a, radius: rA))
          ..addOval(Rect.fromCircle(center: b, radius: rB));
        carried = 0;
        continue;
      }

      var along = spacing - carried;
      var emitted = false;
      while (along < dist) {
        final t = along / dist;
        outline.addOval(
          Rect.fromCircle(
            center: Offset.lerp(a, b, t)!,
            radius: rA + (rB - rA) * t,
          ),
        );
        emitted = true;
        along += spacing;
      }
      carried = emitted ? dist - (along - spacing) : carried + dist;
    }

    outline.addOval(
      Rect.fromCircle(center: positions.last, radius: halfWidths.last),
    );

    canvas.drawPath(outline, paint);
  }

  /// Convex hull of two circles as a quad (external tangents). Only used for
  /// very long segments where a disc chain would be too expensive.
  static void _addTangentQuad(
    Path outline,
    Offset a,
    Offset b,
    double rA,
    double rB,
    Offset dir,
    double dist,
  ) {
    final sinA = ((rA - rB) / dist).clamp(-0.999, 0.999).toDouble();
    final cosA = math.sqrt(1.0 - sinA * sinA);
    final normal = Offset(-dir.dy, dir.dx);
    final leftNx = dir.dx * sinA - normal.dx * cosA;
    final leftNy = dir.dy * sinA - normal.dy * cosA;
    final rightNx = dir.dx * sinA + normal.dx * cosA;
    final rightNy = dir.dy * sinA + normal.dy * cosA;
    // Clockwise, like Path.addOval, so overlaps never cancel under nonZero.
    outline
      ..moveTo(a.dx + leftNx * rA, a.dy + leftNy * rA)
      ..lineTo(b.dx + leftNx * rB, b.dy + leftNy * rB)
      ..lineTo(b.dx + rightNx * rB, b.dy + rightNy * rB)
      ..lineTo(a.dx + rightNx * rA, a.dy + rightNy * rA)
      ..close();
  }

  static void _paintConstantPath(
    Canvas canvas,
    List<StrokePoint> points,
    Paint paint,
    double width,
  ) {
    if (points.isEmpty) return;

    // Collapse consecutive duplicate / near-zero-length points to avoid
    // degenerate zero-length quadratic Bezier cusps.
    final positions = <Offset>[];
    for (final point in points) {
      final pos = point.position;
      if (positions.isNotEmpty &&
          (pos - positions.last).distanceSquared < 0.0001) {
        continue;
      }
      positions.add(pos);
    }

    if (positions.length == 1) {
      canvas.drawCircle(
        positions.first,
        width / 2,
        paint
          ..style = PaintingStyle.fill
          ..strokeWidth = width,
      );
      return;
    }

    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    final path = Path()..moveTo(positions.first.dx, positions.first.dy);

    if (positions.length == 2) {
      path.lineTo(positions.last.dx, positions.last.dy);
      canvas.drawPath(path, paint);
      return;
    }

    for (var index = 1; index < positions.length; index++) {
      final previous = positions[index - 1];
      final current = positions[index];
      final mid = Offset.lerp(previous, current, 0.5)!;
      if (index >= 2) {
        final before = positions[index - 2];
        final v1 = previous - before;
        final v2 = current - previous;
        // Preserve sharp direction reversals so fast back-and-forth strokes
        // reach their turnaround vertex cleanly with StrokeJoin.round instead
        // of cutting the corner short.
        if (v1.dx * v2.dx + v1.dy * v2.dy < 0) {
          path
            ..lineTo(previous.dx, previous.dy)
            ..lineTo(mid.dx, mid.dy);
          continue;
        }
      }
      path.quadraticBezierTo(previous.dx, previous.dy, mid.dx, mid.dy);
    }

    path.lineTo(positions.last.dx, positions.last.dy);
    canvas.drawPath(path, paint);
  }

  static ({List<StrokePoint> samples, double remaining}) _samplePath(
    List<StrokePoint> points, {
    required double step,
    int? maxSamples,
    double? initialRemaining,
    bool includeFirstPoint = true,
    bool includeLastPoint = true,
  }) {
    if (points.isEmpty) return (samples: const [], remaining: step);
    final samples = <StrokePoint>[];
    if (includeFirstPoint) {
      samples.add(points.first);
    }
    var remaining = initialRemaining ?? step;
    var total = samples.length;

    for (var index = 1; index < points.length; index++) {
      final a = points[index - 1];
      final b = points[index];
      final delta = b.position - a.position;
      final distance = delta.distance;
      if (distance <= 0.0001) {
        samples.add(b);
        total++;
        if (maxSamples != null && total >= maxSamples) {
          return (samples: samples, remaining: step);
        }
        remaining = step;
        continue;
      }

      var travelled = 0.0;
      while (travelled + remaining <= distance) {
        travelled += remaining;
        final t = travelled / distance;
        samples.add(
          StrokePoint(
            position: Offset.lerp(a.position, b.position, t)!,
            pressure: a.pressure + (b.pressure - a.pressure) * t,
            tilt: a.tilt + (b.tilt - a.tilt) * t,
          ),
        );
        total++;
        if (maxSamples != null && total >= maxSamples) {
          return (samples: samples, remaining: step);
        }
        remaining = step;
      }
      remaining -= distance - travelled;
      if (remaining <= 0) remaining = step;
    }

    if (includeLastPoint &&
        (samples.isEmpty || samples.last.position != points.last.position)) {
      samples.add(points.last);
    }
    return (samples: samples, remaining: remaining);
  }

  static double _averageTilt(List<StrokePoint> points) {
    if (points.isEmpty) return 0;
    var sum = 0.0;
    for (final point in points) {
      sum += point.tilt;
    }
    return (sum / points.length) / (math.pi / 2);
  }
}
