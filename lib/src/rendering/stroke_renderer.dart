import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../editor/debug_perf_metrics.dart';
import '../models/brush.dart';
import '../models/raster.dart';
import '../models/stroke.dart';
import '../models/text_item.dart';
import 'byte_lru.dart';
import 'raster_images.dart';
import 'stroke_mesh.dart';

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

/// Memory a renderer needs for one disc of a path, measured with skwasm, whose
/// heap ends at 2 GB.
const int _kDiscBytes = 250;

class _VariableShape {
  const _VariableShape({
    this.path,
    this.discs = 0,
    this.singleCenter,
    this.singleRadius = 0,
  });

  final Path? path;
  final int discs;
  final Offset? singleCenter;
  final double singleRadius;

  void draw(Canvas canvas, Paint paint) {
    if (singleCenter != null) {
      canvas.drawCircle(singleCenter!, singleRadius, paint);
    } else if (path != null) {
      canvas.drawPath(path!, paint);
    }
  }
}

class _ConstantShape {
  const _ConstantShape({this.path, this.singleCenter});

  final Path? path;
  final Offset? singleCenter;

  void draw(Canvas canvas, Paint paint, double width) {
    if (singleCenter != null) {
      canvas.drawCircle(
        singleCenter!,
        width / 2,
        paint
          ..style = PaintingStyle.fill
          ..strokeWidth = width,
      );
    } else if (path != null) {
      canvas.drawPath(
        path!,
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = width,
      );
    }
  }
}

/// One coat of paint of a brush: a solid shape put down with one opacity.
///
/// Overlapping parts of a coat do not add up, so it can be painted in pieces
/// as long as the opacity is applied to all of them together.
class StrokeCoat {
  const StrokeCoat(
    this.color, {
    this.widthOf,
    this.width,
    this.blendMode = BlendMode.srcOver,
  });

  /// Its alpha is the opacity of the coat.
  final Color color;
  final double Function(StrokePoint point)? widthOf;

  /// Set instead of [widthOf] for brushes of constant width.
  final double? width;
  final BlendMode blendMode;

  /// The shape of the points [from]..[to], both included.
  ///
  /// Consecutive ranges that share a point add up to the whole stroke.
  void Function(Canvas canvas, Paint paint) shape(
    List<StrokePoint> points, [
    int from = 0,
    int? to,
  ]) {
    final last = to ?? points.length - 1;
    final constant = width;
    if (constant == null) {
      final shape = StrokeRenderer._buildVariableShape(
        from == 0 && last == points.length - 1
            ? points
            : points.sublist(from, last + 1),
        widthOf!,
      );
      return (canvas, paint) => shape.draw(canvas, paint);
    }
    // The curve depends on the point before the range as well.
    final shape = StrokeRenderer._buildConstantShape(
      points.sublist(math.max(0, from - 1), last + 1),
      continues: from > 0,
      goesOn: last < points.length - 1,
    );
    return (canvas, paint) => shape.draw(canvas, paint, constant);
  }
}

class _CachedStrokeGeometry {
  const _CachedStrokeGeometry({
    this.variablePasses,
    this.grainData,
    this.constantShape,
  });

  final List<_VariableShape>? variablePasses;

  /// Packed `[x0, y0, r0, x1, y1, r1, ...]` for pencil graphite grain.
  final Float32List? grainData;
  final _ConstantShape? constantShape;

  int bytesFor(int points) {
    var discs = 0;
    for (final shape in variablePasses ?? const <_VariableShape>[]) {
      discs += shape.discs;
    }
    return 500 +
        discs * _kDiscBytes +
        (grainData?.lengthInBytes ?? 0) +
        (constantShape == null ? 0 : points * 64);
  }
}

const int _kDefaultCacheBytes = 64 * 1024 * 1024;

final ByteLru<Stroke, _CachedStrokeGeometry> _geometryCache = ByteLru(
  _kDefaultCacheBytes,
);

/// Triangles of all coats of a stroke, and its grain, for one resolution.
class _StrokeMeshes {
  _StrokeMeshes(this.pixelScale, this.meshes);

  final double pixelScale;
  final List<StrokeMesh> meshes;

  int get bytes => meshes.fold(0, (sum, mesh) => sum + mesh.bytes);

  static void release(_StrokeMeshes meshes) {
    for (final mesh in meshes.meshes) {
      mesh.dispose();
    }
  }
}

final ByteLru<Stroke, List<_StrokeMeshes>> _meshCache = ByteLru(
  _kDefaultCacheBytes,
  onEvict: (scales) => scales.forEach(_StrokeMeshes.release),
);

abstract final class StrokeRenderer {
  /// Limits the shapes of strokes kept for painting them again: the paths and
  /// the triangles may take [bytes] each.
  static set maxCacheBytes(int bytes) {
    _geometryCache.maxBytes = bytes;
    _meshCache.maxBytes = bytes;
  }

  static int get cacheBytes => _geometryCache.bytes + _meshCache.bytes;

  static void clearCache() {
    _geometryCache.clear();
    _meshCache.clear();
  }
  /// Paints a finished stroke.
  ///
  /// With [pixelScale], the pixels per document unit of an image that is going
  /// to be kept, brushes of variable width are drawn as triangles made for just
  /// that resolution.
  static void paint(
    Canvas canvas,
    Stroke stroke, {
    double? previewScale,
    double? pixelScale,
    RasterImageCache? images,
  }) {
    if (kPerfDiagnostics) RenderCounters.strokes++;
    if (stroke is RasterItem) {
      _paintRaster(canvas, stroke, images ?? RasterImageCache.main);
      return;
    }
    if (stroke.atop) {
      // The whole stroke is combined, so its own parts overlap as usual.
      if (kPerfDiagnostics) RenderCounters.strokeSaveLayers++;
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
        pixelScale: pixelScale,
        cacheKey: stroke,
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
    double? pixelScale,
    Stroke? cacheKey,
  }) {
    if (points.isEmpty) return;
    if (size <= 0 || !size.isFinite) return;

    final bounds = cacheKey != null
        ? cacheKey.bounds
        : boundsFor(tool: tool, size: size, points: points);
    if (!bounds.isFinite) return;

    // Marker and highlighter draw constant-width paths, and an eraser removes
    // paint, so their opacity goes into the coats. Brushes that draw many
    // overlapping segments need a group layer to avoid darkening at joints.
    final group = groupOpacity(tool, opacity);
    final grouped = group < 0.999;
    if (grouped) {
      if (kPerfDiagnostics) RenderCounters.strokeSaveLayers++;
      canvas.saveLayer(
        bounds,
        Paint()..color = Color.fromRGBO(255, 255, 255, group),
      );
    }

    switch (tool) {
      case EditorTool.pencil:
      case EditorTool.ink:
      case EditorTool.marker:
      case EditorTool.highlighter:
      case EditorTool.eraser:
        final coats = coatsFor(
          tool: tool,
          color: color,
          size: size,
          opacity: opacity,
          hardness: hardness,
          pressureEnabled: pressureEnabled,
          tilt: tiltEnabled ? _averageTilt(points) : 0,
        );
        if (pixelScale != null &&
            cacheKey != null &&
            coats.first.width == null) {
          _paintMeshes(
            canvas,
            coats: coats,
            hasGrain: tool == EditorTool.pencil,
            color: color,
            size: size,
            seed: seed,
            points: points,
            bounds: bounds,
            pixelScale: pixelScale,
            cacheKey: cacheKey,
          );
          break;
        }
        _paintCoats(
          canvas,
          coats: coats,
          tool: tool,
          color: color,
          size: size,
          seed: seed,
          points: points,
          cacheKey: cacheKey,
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
        paintPixel(canvas, color: color, size: size, points: points);
      case EditorTool.eyedropper:
        break;
    }

    if (grouped) canvas.restore();
  }

  /// Opacity a brush gives to all of its coats together.
  static double groupOpacity(EditorTool tool, double opacity) =>
      tool == EditorTool.pencil ||
          tool == EditorTool.ink ||
          tool == EditorTool.pixel ||
          tool == EditorTool.airbrush
      ? opacity.clamp(0.01, 1.0).toDouble()
      : 1;

  /// The coats of a continuous brush from the bottom up.
  static List<StrokeCoat> coatsFor({
    required EditorTool tool,
    required Color color,
    required double size,
    required double opacity,
    required double hardness,
    required bool pressureEnabled,
    required double tilt,
  }) {
    final softness = (1 - hardness).clamp(0.0, 1.0).toDouble();
    final soft = softness > 0.03;
    final alpha = opacity.clamp(0.01, 1.0).toDouble();
    double pressureOf(StrokePoint point) =>
        pressureEnabled ? point.pressure : 1.0;

    switch (tool) {
      case EditorTool.ink:
      case EditorTool.pencil:
        final ink = tool == EditorTool.ink;
        final least = ink ? 0.22 : 0.3;
        final range = ink ? 0.78 : 0.7;
        final tiltBoost = 1 + tilt * (ink ? 0.18 : 0.25);
        double widthOf(StrokePoint point) =>
            size * (least + range * pressureOf(point)) * tiltBoost;
        return [
          if (soft)
            StrokeCoat(
              color.withValues(alpha: color.a * 0.12 * softness),
              widthOf: (point) => widthOf(point) * (1 + softness * 0.55),
            ),
          StrokeCoat(
            ink ? color : color.withValues(alpha: 0.92),
            widthOf: widthOf,
          ),
        ];

      case EditorTool.eraser:
        double widthOf(StrokePoint point) =>
            size * (0.45 + 0.55 * pressureOf(point)) * (1 + tilt * 0.2);
        const haloFactors = [0.12, 0.06];
        var haloAlpha = 0.0;
        if (soft) {
          for (final factor in haloFactors) {
            haloAlpha = 1 - (1 - haloAlpha) * (1 - alpha * factor);
          }
        }
        return [
          if (soft)
            for (final factor in haloFactors)
              StrokeCoat(
                Color.fromRGBO(0, 0, 0, alpha * factor),
                widthOf: (point) =>
                    widthOf(point) * (1 + softness * factor * 2.2),
                blendMode: BlendMode.dstOut,
              ),
          StrokeCoat(
            Color.fromRGBO(0, 0, 0, _coreAlpha(alpha, haloAlpha)),
            widthOf: widthOf,
            blendMode: BlendMode.dstOut,
          ),
        ];

      case EditorTool.marker:
        // Do not use MaskFilter here. Impeller 3.47 represents a blurred
        // marker path as mask-blur contents, which do not accept the inherited
        // opacity of a parent layer/stroke group and log an
        // ImpellerValidationBreak. Layered constant-width passes are mask-free:
        // they preserve alpha compositing, respect layer opacity, and
        // approximate the same soft edge.
        final target = color.a * alpha;
        const widthFactors = [0.60, 0.40, 0.20];
        const haloAlphaFactors = [0.06, 0.12, 0.22];
        var transparency = 1.0;
        if (soft) {
          for (final factor in haloAlphaFactors) {
            transparency *= 1 - target * factor;
          }
        }
        return [
          if (soft)
            for (var i = 0; i < widthFactors.length; i++)
              StrokeCoat(
                color.withValues(alpha: target * haloAlphaFactors[i]),
                width: size * (1 + softness * widthFactors[i]),
              ),
          StrokeCoat(
            color.withValues(
              alpha: soft ? _coreAlpha(target, 1 - transparency) : target,
            ),
            width: size,
          ),
        ];

      case EditorTool.highlighter:
        return [
          StrokeCoat(color.withValues(alpha: color.a * alpha), width: size),
        ];

      case EditorTool.airbrush:
      case EditorTool.pixel:
      case EditorTool.eyedropper:
        return const [];
    }
  }

  /// The wide halos also cover the centre. This core alpha makes the centre
  /// match the requested opacity instead of accumulating to a darker value.
  static double _coreAlpha(double target, double haloAlpha) =>
      haloAlpha >= 0.999
      ? target
      : (1 - (1 - target) / (1 - haloAlpha)).clamp(0.0, 1.0).toDouble();

  static void _paintCoats(
    Canvas canvas, {
    required List<StrokeCoat> coats,
    required EditorTool tool,
    required Color color,
    required double size,
    required int seed,
    required List<StrokePoint> points,
    Stroke? cacheKey,
  }) {
    var cached = cacheKey != null ? _geometryCache[cacheKey] : null;
    if (cached == null) {
      final constant = coats.first.width != null;
      cached = _CachedStrokeGeometry(
        variablePasses: constant
            ? null
            : [
                for (final coat in coats)
                  _buildVariableShape(points, coat.widthOf!),
              ],
        constantShape: constant ? _buildConstantShape(points) : null,
        grainData: tool == EditorTool.pencil
            ? grainOf(points, size: size, random: StrokeRandom(grainSeed(seed)))
            : null,
      );
      if (cacheKey != null) {
        _geometryCache.put(cacheKey, cached, cached.bytesFor(points.length));
      }
    }

    for (var i = 0; i < coats.length; i++) {
      final coat = coats[i];
      final paint = coatPaint(coat, coat.color);
      final constant = cached.constantShape;
      if (constant != null) {
        constant.draw(canvas, paint, coat.width!);
      } else {
        cached.variablePasses![i].draw(canvas, paint);
      }
    }
    final grain = cached.grainData;
    if (grain != null) paintGrain(canvas, grain, color);
  }

  static Paint coatPaint(StrokeCoat coat, Color color) => Paint()
    ..isAntiAlias = true
    ..style = PaintingStyle.fill
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..blendMode = coat.blendMode
    ..color = color;

  static int grainSeed(int seed) => seed ^ 0x51ed270b;

  /// Sparse graphite grain as `[x, y, radius, ...]`. Deterministic and bounded
  /// so long strokes stay cheap. Takes the points [from]..<[to]; consecutive
  /// ranges with the same [random] add up to the grain of the whole stroke.
  static Float32List grainOf(
    List<StrokePoint> points, {
    required double size,
    required StrokeRandom random,
    int from = 0,
    int? to,
  }) {
    final first = from + from % 2;
    final limit = math.min(to ?? points.length, 1600);
    if (first >= limit) return Float32List(0);
    final grain = Float32List((limit - first + 1) ~/ 2 * 3);
    final spread = size * 0.34;
    var write = 0;
    for (var index = first; index < limit; index += 2) {
      final position = points[index].position;
      final radius = size * random.range(0.08, 0.22);
      final dx = random.signed() * spread;
      final dy = random.signed() * spread;
      grain[write++] = position.dx + dx;
      grain[write++] = position.dy + dy;
      grain[write++] = math.max(0.2, radius);
    }
    return grain;
  }

  static const double grainAlpha = 0.13;

  static void paintGrain(Canvas canvas, Float32List grain, Color color) {
    final paint = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.fill
      ..color = color.withValues(alpha: grainAlpha);
    for (var i = 0; i < grain.length; i += 3) {
      canvas.drawCircle(Offset(grain[i], grain[i + 1]), grain[i + 2], paint);
    }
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

  static void paintPixel(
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

  /// Discs in the paths of [stroke], roughly; they decide what it costs.
  static int discCount(Stroke stroke) {
    final passes = switch (stroke.tool) {
      _ when stroke is RasterItem || stroke is TextItem => 0,
      EditorTool.pencil => 2,
      EditorTool.ink || EditorTool.eraser => 1,
      _ => 0,
    };
    if (passes == 0) return 0;
    final points = stroke.points;
    // Between the thinnest and the widest part of a line.
    final spacing = math.max(
      _kMinDiscSpacing,
      _kDiscSpacingFactor * stroke.size * 0.3,
    );
    var discs = 0.0;
    for (var i = 1; i < points.length; i++) {
      final distance = (points[i].position - points[i - 1].position).distance;
      discs += math.min(_kMaxDiscsPerSegment, distance / spacing);
    }
    return (discs * passes).round();
  }

  /// Collapses consecutive duplicate / near-zero-length points while
  /// preserving the largest half-width at the collapsed position.
  static (List<Offset>, List<double>) _distinctPoints(
    List<StrokePoint> points,
    double Function(StrokePoint point) widthOf,
  ) {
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
    return (positions, halfWidths);
  }

  static StrokeMesh _buildMesh(
    List<StrokePoint> points,
    StrokeCoat coat,
    double pixelScale,
  ) {
    final (positions, halfWidths) = _distinctPoints(points, coat.widthOf!);
    final packed = Float64List(positions.length * 2);
    for (var i = 0; i < positions.length; i++) {
      packed[i * 2] = positions[i].dx;
      packed[i * 2 + 1] = positions[i].dy;
    }
    return StrokeMesh.ribbon(
      packed,
      Float64List.fromList(halfWidths),
      color: coat.color.withValues(alpha: 1),
      pixelScale: pixelScale,
    );
  }

  /// Draws the coats from triangles, which costs a fraction of filling paths.
  static void _paintMeshes(
    Canvas canvas, {
    required List<StrokeCoat> coats,
    required bool hasGrain,
    required Color color,
    required double size,
    required int seed,
    required List<StrokePoint> points,
    required Rect bounds,
    required double pixelScale,
    required Stroke cacheKey,
  }) {
    final scales = _meshCache[cacheKey];
    var meshes = scales?.where((m) => m.pixelScale == pixelScale).firstOrNull;
    if (meshes == null) {
      meshes = _StrokeMeshes(pixelScale, [
        for (final coat in coats) _buildMesh(points, coat, pixelScale),
        if (hasGrain)
          StrokeMesh.dots(
            grainOf(points, size: size, random: StrokeRandom(grainSeed(seed))),
            color: color.withValues(alpha: grainAlpha),
            pixelScale: pixelScale,
          ),
      ]);
      // A stroke is needed for the view and for the overview of the drawing.
      final kept = scales == null || scales.isEmpty
          ? null
          : scales.removeLast();
      final next = [?kept, meshes];
      _meshCache.put(
        cacheKey,
        next,
        next.fold(0, (sum, m) => sum + m.bytes),
      );
    }

    for (var i = 0; i < coats.length; i++) {
      final coat = coats[i];
      final mesh = meshes.meshes[i];
      if (coat.color.a >= 0.999) {
        mesh.draw(canvas, coat.blendMode);
        continue;
      }
      if (kPerfDiagnostics) RenderCounters.strokeSaveLayers++;
      canvas.saveLayer(
        bounds,
        Paint()
          ..blendMode = coat.blendMode
          ..color = Color.fromRGBO(255, 255, 255, coat.color.a),
      );
      mesh.draw(canvas);
      canvas.restore();
    }
    if (hasGrain) meshes.meshes.last.draw(canvas);
  }

  /// Builds a variable-width stroke as one filled capsule-chain [Path].
  ///
  /// Each bend/reversal vertex plus both endpoints receive a round join/cap
  /// oval inside the same [PathFillType.nonZero] path. This eliminates bowtie
  /// pinches, gaps, and normal spikes on sharp ~180-degree direction reversals
  /// while keeping one single draw command per stroke.
  static _VariableShape _buildVariableShape(
    List<StrokePoint> points,
    double Function(StrokePoint point) widthOf,
  ) {
    if (points.isEmpty) return const _VariableShape();
    final (positions, halfWidths) = _distinctPoints(points, widthOf);

    if (positions.length == 1) {
      return _VariableShape(
        singleCenter: positions.first,
        singleRadius: halfWidths.first,
      );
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
    var discs = 2;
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
        discs++;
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
        discs += 3;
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
        discs++;
        emitted = true;
        along += spacing;
      }
      carried = emitted ? dist - (along - spacing) : carried + dist;
    }

    outline.addOval(
      Rect.fromCircle(center: positions.last, radius: halfWidths.last),
    );

    return _VariableShape(path: outline, discs: discs);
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

  /// With [continues] the first segment is left to the piece before, which
  /// [goesOn] and thus stops in the middle of its last segment.
  static _ConstantShape _buildConstantShape(
    List<StrokePoint> points, {
    bool continues = false,
    bool goesOn = false,
  }) {
    if (points.isEmpty) return const _ConstantShape();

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
      return _ConstantShape(singleCenter: positions.first);
    }

    final start = continues
        ? Offset.lerp(positions[0], positions[1], 0.5)!
        : positions.first;
    final path = Path()..moveTo(start.dx, start.dy);

    if (positions.length == 2 && !goesOn) {
      path.lineTo(positions.last.dx, positions.last.dy);
      return _ConstantShape(path: path);
    }

    for (var index = continues ? 2 : 1; index < positions.length; index++) {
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

    if (!goesOn) path.lineTo(positions.last.dx, positions.last.dy);
    return _ConstantShape(path: path);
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
