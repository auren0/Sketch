import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../models/brush.dart';
import '../models/ids.dart';
import '../models/raster.dart';
import '../models/stroke.dart';

/// Pure geometry of selecting and transforming layer items. Everything is in
/// document coordinates.

/// A transform of the selection box that is not applied to the document yet:
/// scale and rotation about the box centre, then a move. Negative scale mirrors.
@immutable
class BoxTransform {
  const BoxTransform({
    this.offset = Offset.zero,
    this.rotation = 0,
    this.scaleX = 1,
    this.scaleY = 1,
  });

  static const BoxTransform identity = BoxTransform();

  final Offset offset;
  final double rotation;
  final double scaleX;
  final double scaleY;

  bool get isIdentity =>
      offset == Offset.zero && rotation == 0 && scaleX == 1 && scaleY == 1;

  /// Brush widths stay round, so they follow the mean of both scales.
  double get widthScale => math.sqrt((scaleX * scaleY).abs());

  /// Where [point] of a selection centred at [center] ends up.
  Offset apply(Offset point, Offset center) {
    final local = Offset(
      (point.dx - center.dx) * scaleX,
      (point.dy - center.dy) * scaleY,
    );
    return center + offset + _rotate(local, rotation);
  }

  /// The same mapping as [apply] for `Canvas.transform` and `Path.transform`.
  Float64List matrix(Offset center) {
    final cos = math.cos(rotation);
    final sin = math.sin(rotation);
    final a = cos * scaleX;
    final b = sin * scaleX;
    final c = -sin * scaleY;
    final d = cos * scaleY;
    return Float64List.fromList([
      a, b, 0, 0, //
      c, d, 0, 0, //
      0, 0, 1, 0, //
      center.dx + offset.dx - a * center.dx - c * center.dy,
      center.dy + offset.dy - b * center.dx - d * center.dy,
      0, 1,
    ]);
  }

  /// Mirrors the current result about its own centre.
  BoxTransform flipped({required bool horizontal}) => BoxTransform(
    offset: offset,
    rotation: -rotation,
    scaleX: horizontal ? -scaleX : scaleX,
    scaleY: horizontal ? scaleY : -scaleY,
  );
}

Offset _rotate(Offset v, double radians) {
  if (radians == 0) return v;
  final cos = math.cos(radians);
  final sin = math.sin(radians);
  return Offset(v.dx * cos - v.dy * sin, v.dx * sin + v.dy * cos);
}

// ---------------------------------------------------------------------------
// Handles
// ---------------------------------------------------------------------------

/// Parts of the selection box that can be dragged. [x] and [y] give the side
/// a scale handle sits on.
enum SelectionHandle {
  move(0, 0),
  rotate(0, 0),
  topLeft(-1, -1),
  top(0, -1),
  topRight(1, -1),
  right(1, 0),
  bottomRight(1, 1),
  bottom(0, 1),
  bottomLeft(-1, 1),
  left(-1, 0);

  const SelectionHandle(this.x, this.y);

  final int x;
  final int y;

  bool get isScale => x != 0 || y != 0;
}

const double _maxScale = 100;

/// The transform after dragging [handle] from [from] to [to]. [box] is the
/// untransformed selection box and [start] the transform when the drag began.
/// [proportional] keeps the aspect ratio when scaling and snaps rotation to
/// 45 degrees only if [snap] is set.
BoxTransform dragTransform({
  required Rect box,
  required BoxTransform start,
  required SelectionHandle handle,
  required Offset from,
  required Offset to,
  bool proportional = false,
  bool snap = false,
}) {
  final center = box.center + start.offset;
  if (handle == SelectionHandle.move) {
    return BoxTransform(
      offset: start.offset + to - from,
      rotation: start.rotation,
      scaleX: start.scaleX,
      scaleY: start.scaleY,
    );
  }
  if (handle == SelectionHandle.rotate) {
    var rotation =
        start.rotation + (to - center).direction - (from - center).direction;
    rotation = math.atan2(math.sin(rotation), math.cos(rotation));
    if (snap) {
      rotation = (rotation / (math.pi / 4)).round() * (math.pi / 4);
    }
    return BoxTransform(
      offset: start.offset,
      rotation: rotation,
      scaleX: start.scaleX,
      scaleY: start.scaleY,
    );
  }

  // Scaling: work in the frame of the rotated box, anchored on the far side.
  final half = Offset(box.width / 2, box.height / 2);
  final held = Offset(
    handle.x * half.dx * start.scaleX,
    handle.y * half.dy * start.scaleY,
  );
  final anchor = -held;
  final moved = held + _rotate(to - from, -start.rotation);

  var factorX = handle.x == 0
      ? 1.0
      : (moved.dx - anchor.dx) / (held.dx - anchor.dx);
  var factorY = handle.y == 0
      ? 1.0
      : (moved.dy - anchor.dy) / (held.dy - anchor.dy);

  // Smallest factors that keep the box one pixel wide.
  final minX = 1 / (box.width * start.scaleX.abs());
  final minY = 1 / (box.height * start.scaleY.abs());
  double limit(double factor, double low, double scale) {
    final sign = factor < 0 ? -1 : 1;
    final high = math.max(low, _maxScale / scale.abs());
    return sign * factor.abs().clamp(low, high);
  }

  if (proportional) {
    var factor = factorX;
    if (handle.x == 0) factor = factorY;
    if (handle.x != 0 && handle.y != 0) {
      final diagonal = held - anchor;
      final drag = moved - anchor;
      factor =
          (drag.dx * diagonal.dx + drag.dy * diagonal.dy) /
          diagonal.distanceSquared;
    }
    factor = limit(
      factor,
      math.max(minX, minY),
      math.max(start.scaleX.abs(), start.scaleY.abs()),
    );
    factorX = factor;
    factorY = factor;
  } else {
    if (handle.x != 0) factorX = limit(factorX, minX, start.scaleX);
    if (handle.y != 0) factorY = limit(factorY, minY, start.scaleY);
  }

  final scaleX = start.scaleX * factorX;
  final scaleY = start.scaleY * factorY;
  final anchorPoint = center + _rotate(anchor, start.rotation);
  final newAnchor = Offset(
    -handle.x * half.dx * scaleX,
    -handle.y * half.dy * scaleY,
  );
  return BoxTransform(
    offset: anchorPoint - _rotate(newAnchor, start.rotation) - box.center,
    rotation: start.rotation,
    scaleX: scaleX,
    scaleY: scaleY,
  );
}

// ---------------------------------------------------------------------------
// Items
// ---------------------------------------------------------------------------

/// Corners of an image, clockwise from its own top left.
List<Offset> rasterCorners(RasterItem item) {
  final center = item.center;
  final w = item.width * item.scaleX.abs() / 2;
  final h = item.height * item.scaleY.abs() / 2;
  return [
    for (final corner in [
      Offset(-w, -h),
      Offset(w, -h),
      Offset(w, h),
      Offset(-w, h),
    ])
      center + _rotate(corner, item.rotation),
  ];
}

/// The area an item visibly covers, tighter than the render bounds.
Rect itemBox(Stroke item) {
  if (item is RasterItem) return item.bounds;
  if (item.points.isEmpty) return Rect.zero;
  var left = double.infinity, top = double.infinity;
  var right = double.negativeInfinity, bottom = double.negativeInfinity;
  for (final point in item.points) {
    final p = point.position;
    left = math.min(left, p.dx);
    right = math.max(right, p.dx);
    top = math.min(top, p.dy);
    bottom = math.max(bottom, p.dy);
  }
  return Rect.fromLTRB(
    left,
    top,
    right,
    bottom,
  ).inflate(math.max(item.size / 2, 0.5));
}

Rect boundsOfPoints(List<Offset> points) {
  var left = double.infinity, top = double.infinity;
  var right = double.negativeInfinity, bottom = double.negativeInfinity;
  for (final p in points) {
    left = math.min(left, p.dx);
    right = math.max(right, p.dx);
    top = math.min(top, p.dy);
    bottom = math.max(bottom, p.dy);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

bool _overlaps(Rect a, Rect b) =>
    a.left <= b.right &&
    b.left <= a.right &&
    a.top <= b.bottom &&
    b.top <= a.bottom;

/// Even-odd test; the polygon is closed implicitly.
bool polygonContains(List<Offset> polygon, Offset p) {
  var inside = false;
  for (var i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
    final a = polygon[i];
    final b = polygon[j];
    if ((a.dy > p.dy) != (b.dy > p.dy) &&
        p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
      inside = !inside;
    }
  }
  return inside;
}

/// Distance from [p] to the segment from [a] to [b].
double distanceToSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final length = ab.distanceSquared;
  if (length == 0) return (p - a).distance;
  final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / length).clamp(
    0.0,
    1.0,
  );
  return (p - (a + ab * t)).distance;
}

double _segmentDistance(Offset a, Offset b, Offset c, Offset d) {
  double cross(Offset o, Offset p, Offset q) =>
      (p.dx - o.dx) * (q.dy - o.dy) - (p.dy - o.dy) * (q.dx - o.dx);
  final d1 = cross(c, d, a);
  final d2 = cross(c, d, b);
  final d3 = cross(a, b, c);
  final d4 = cross(a, b, d);
  if (d1 * d2 < 0 && d3 * d4 < 0) return 0;
  return math.min(
    math.min(distanceToSegment(a, c, d), distanceToSegment(b, c, d)),
    math.min(distanceToSegment(c, a, b), distanceToSegment(d, a, b)),
  );
}

/// Whether the thick polyline of [item] comes within [reach] of the segment.
bool _strokeNear(Stroke item, Offset a, Offset b, double reach) {
  final points = item.points;
  final area = Rect.fromPoints(a, b).inflate(reach);
  for (var i = 0; i < math.max(1, points.length - 1); i++) {
    final c = points[i].position;
    final d = points[math.min(i + 1, points.length - 1)].position;
    if (!_overlaps(area, Rect.fromPoints(c, d))) continue;
    if (_segmentDistance(a, b, c, d) <= reach) return true;
  }
  return false;
}

/// Whether any part of [item] lies in the closed [polygon].
bool itemIntersects(Stroke item, List<Offset> polygon, Rect polygonBounds) {
  if (polygon.length < 3 || !_overlaps(itemBox(item), polygonBounds)) {
    return false;
  }
  if (item is RasterItem) {
    final quad = rasterCorners(item);
    if (quad.any((p) => polygonContains(polygon, p))) return true;
    if (polygon.any((p) => polygonContains(quad, p))) return true;
    for (var i = 0; i < polygon.length; i++) {
      for (var j = 0; j < 4; j++) {
        if (_segmentDistance(
              polygon[i],
              polygon[(i + 1) % polygon.length],
              quad[j],
              quad[(j + 1) % 4],
            ) ==
            0) {
          return true;
        }
      }
    }
    return false;
  }
  if (item.points.isEmpty) return false;
  if (item.points.any((p) => polygonContains(polygon, p.position))) {
    return true;
  }
  for (var i = 0; i < polygon.length; i++) {
    final a = polygon[i];
    final b = polygon[(i + 1) % polygon.length];
    if (_strokeNear(item, a, b, item.size / 2)) return true;
  }
  return false;
}

/// The topmost item within [reach] of [point]. Under-fills come last because
/// the lines lie over them.
Stroke? itemAt(List<Stroke> items, Offset point, double reach) {
  for (final under in const [false, true]) {
    for (final item in items.reversed) {
      if (item.isEraser) continue;
      if (item is RasterItem) {
        if (item.behind == under &&
            polygonContains(rasterCorners(item), point)) {
          return item;
        }
      } else if (!under &&
          item.points.isNotEmpty &&
          _strokeNear(item, point, point, item.size / 2 + reach)) {
        return item;
      }
    }
  }
  return null;
}

/// Whether the eraser stroke removes any part of [item].
bool eraserTouches(Stroke eraser, Stroke item) {
  if (eraser.points.isEmpty || !_overlaps(itemBox(eraser), itemBox(item))) {
    return false;
  }
  final radius = eraser.size / 2;
  final points = eraser.points;
  final quad = item is RasterItem ? rasterCorners(item) : null;
  for (var i = 0; i < math.max(1, points.length - 1); i++) {
    final a = points[i].position;
    final b = points[math.min(i + 1, points.length - 1)].position;
    if (quad != null) {
      if (polygonContains(quad, a)) return true;
      for (var j = 0; j < 4; j++) {
        if (_segmentDistance(a, b, quad[j], quad[(j + 1) % 4]) <= radius) {
          return true;
        }
      }
    } else if (item.points.isNotEmpty &&
        _strokeNear(item, a, b, radius + item.size / 2)) {
      return true;
    }
  }
  return false;
}

// ---------------------------------------------------------------------------
// Layer plan
// ---------------------------------------------------------------------------

/// Consecutive items of a layer that either all move or all stay.
class LayerRun {
  LayerRun({required this.selected}) : items = [];

  final bool selected;
  final List<Stroke> items;
}

/// Whether the eraser or alpha-locked item [modifier] changes how [target]
/// looks.
bool affects(Stroke modifier, Stroke target) {
  if (modifier is! RasterItem) return eraserTouches(modifier, target);
  final quad = rasterCorners(modifier);
  return itemIntersects(target, quad, boundsOfPoints(quad));
}

/// Splits a layer by what an operation on [selected] affects, keeping the
/// paint order. Erasers and alpha-locked items only show through what is below
/// them: one on selected items goes with them, and one that is also on other
/// items stays too, with a copy travelling along.
List<LayerRun> planRuns(List<Stroke> strokes, Set<Stroke> selected) {
  final runs = <LayerRun>[];
  final moving = <Stroke>[];
  final staying = <Stroke>[];
  void add(bool moves, Stroke item) {
    if (runs.isEmpty || runs.last.selected != moves) {
      runs.add(LayerRun(selected: moves));
    }
    runs.last.items.add(item);
    if (!item.isEraser) (moves ? moving : staying).add(item);
  }

  for (final item in strokes) {
    if (selected.contains(item)) {
      add(true, item);
    } else if ((item.isEraser || item.atop) &&
        moving.any((i) => affects(item, i))) {
      if (staying.any((i) => affects(item, i))) {
        add(false, item);
        add(true, copyItem(item));
      } else {
        add(true, item);
      }
    } else {
      add(false, item);
    }
  }
  return runs;
}

/// A copy of [item] with a new identity.
Stroke copyItem(Stroke item, {RasterAsset? asset}) => item is RasterItem
    ? item.copyWith(id: newId(), asset: asset)
    : item.copyWith(id: newId());

/// Bakes [transform] into an item of a selection centred at [center]. Vector
/// points move; images only change their placement and are never resampled.
Stroke transformItem(Stroke item, BoxTransform transform, Offset center) {
  if (transform.isIdentity) return item;
  if (item is RasterItem) {
    // The columns of transform x rotation x scale give the new parameters.
    Offset axis(Offset local) {
      final turned = _rotate(local, item.rotation);
      return _rotate(
        Offset(turned.dx * transform.scaleX, turned.dy * transform.scaleY),
        transform.rotation,
      );
    }

    final x = axis(Offset(item.scaleX, 0));
    final y = axis(Offset(0, item.scaleY));
    final scaleX = x.distance;
    final scaleY = (x.dx * y.dy - x.dy * y.dx) / scaleX;
    final newCenter = transform.apply(item.center, center);
    return item.copyWith(
      position:
          newCenter -
          Offset(item.width * scaleX / 2, item.height * scaleY.abs() / 2),
      scaleX: scaleX,
      scaleY: scaleY,
      rotation: x.direction,
    );
  }
  return item.copyWith(
    size: (item.size * transform.widthScale)
        .clamp(BrushSpec.minSize, BrushSpec.maxSize)
        .toDouble(),
    points: List<StrokePoint>.unmodifiable([
      for (final point in item.points)
        StrokePoint(
          position: transform.apply(point.position, center),
          pressure: point.pressure,
          tilt: point.tilt,
        ),
    ]),
  );
}

/// Whether an image keeps right angles when its two axes are scaled
/// differently, so that no resampling is needed.
bool allowsFreeScale(Stroke item) {
  if (item is! RasterItem) return true;
  final quarters = item.rotation / (math.pi / 2);
  return (quarters - quarters.round()).abs() < 0.001;
}
