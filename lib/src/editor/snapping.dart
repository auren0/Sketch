import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/boxed_item.dart';
import '../models/document.dart';
import '../models/stroke.dart';
import 'selection.dart';
import 'shape_geometry.dart';
import 'symmetry.dart';

/// How close, in screen pixels, a position has to come to snap.
const double kSnapReach = 8;

/// How close an angle has to come to a multiple of 45 degrees.
const double kSnapAngle = 4 * math.pi / 180;

/// Bounds of the object search, so that large drawings stay responsive.
const int _maxObjects = 200;
const int _maxPoints = 60000;

/// A temporary line in document coordinates showing what is snapped to.
@immutable
class SnapGuide {
  const SnapGuide(this.key, this.from, this.to);

  /// Identifies the target; the geometry may follow the pointer.
  final String key;
  final Offset from;
  final Offset to;

  @override
  bool operator ==(Object other) =>
      other is SnapGuide &&
      other.key == key &&
      other.from == from &&
      other.to == to;

  @override
  int get hashCode => Object.hash(key, from, to);
}

/// A snapped position (or offset) and the lines that explain it.
typedef Snapped = ({Offset point, List<SnapGuide> guides});

/// The multiple of 45 degrees [angle] is close to, or null.
double? snapAngle(double angle) {
  const step = math.pi / 4;
  final snapped = (angle / step).round() * step;
  return (angle - snapped).abs() <= kSnapAngle ? snapped : null;
}

double _wrap(double angle) => math.atan2(math.sin(angle), math.cos(angle));

/// Lines a gesture can snap to, collected once when it starts.
class Snapper {
  Snapper({
    required this.size,
    required this.reach,
    required this.xs,
    required this.ys,
  });

  /// Canvas edges and center, the symmetry axes and the edges and centers of
  /// visible objects, topmost first. [scale] is the view zoom, which turns the
  /// screen threshold into document pixels.
  factory Snapper.forDocument(
    SketchDocument document, {
    required double scale,
    SymmetrySettings symmetry = const SymmetrySettings(),
    Set<Stroke>? exclude,
  }) {
    final width = document.width.toDouble();
    final height = document.height.toDouble();
    final xs = <double>[0, width / 2, width];
    final ys = <double>[0, height / 2, height];

    final center = symmetry.centerFor(Size(width, height));
    final mode = symmetry.mode;
    if (mode != SymmetryMode.off) {
      if (mode != SymmetryMode.horizontal) xs.add(center.dx);
      if (mode != SymmetryMode.vertical) ys.add(center.dy);
    }

    var objects = 0;
    var points = 0;
    search:
    for (final layer in document.layers.reversed) {
      if (!document.isShown(layer)) continue;
      for (final item in layer.strokes.reversed) {
        if (item.isEraser || (exclude?.contains(item) ?? false)) continue;
        points += item.points.length;
        if (++objects > _maxObjects || points > _maxPoints) break search;
        final box = itemBox(item);
        xs.addAll([box.left, box.center.dx, box.right]);
        ys.addAll([box.top, box.center.dy, box.bottom]);
      }
    }

    return Snapper(
      size: Size(width, height),
      reach: kSnapReach / scale,
      xs: xs,
      ys: ys,
    );
  }

  final Size size;

  /// Snap distance in document pixels.
  final double reach;
  final List<double> xs;
  final List<double> ys;

  SnapGuide _vertical(double x) =>
      SnapGuide('x$x', Offset(x, 0), Offset(x, size.height));

  SnapGuide _horizontal(double y) =>
      SnapGuide('y$y', Offset(0, y), Offset(size.width, y));

  ({double delta, double line})? _nearest(
    List<double> values,
    List<double> targets,
  ) {
    ({double delta, double line})? best;
    var distance = reach;
    for (final target in targets) {
      for (final value in values) {
        final delta = target - value;
        // Ties keep the earlier target: the canvas before objects.
        if (delta.abs() < distance || (best == null && delta.abs() <= reach)) {
          distance = delta.abs();
          best = (delta: delta, line: target);
        }
      }
    }
    return best;
  }

  /// The offset that aligns an edge or the center of [box].
  Snapped box(Rect box) {
    final x = _nearest([box.left, box.center.dx, box.right], xs);
    final y = _nearest([box.top, box.center.dy, box.bottom], ys);
    return (
      point: Offset(x?.delta ?? 0, y?.delta ?? 0),
      guides: [
        if (x != null) _vertical(x.line),
        if (y != null) _horizontal(y.line),
      ],
    );
  }

  Snapped point(Offset p) {
    final snapped = box(Rect.fromLTWH(p.dx, p.dy, 0, 0));
    return (point: p + snapped.point, guides: snapped.guides);
  }

  /// Snaps the length of a ray from [start] to where it crosses a line.
  Snapped _along(Offset start, Offset direction, double length) {
    var best = length;
    var distance = reach;
    SnapGuide? guide;
    void consider(double t, SnapGuide Function() line) {
      if (t > 0 && (t - length).abs() <= distance) {
        distance = (t - length).abs();
        best = t;
        guide = line();
      }
    }

    if (direction.dx.abs() > 1e-6) {
      for (final x in xs) {
        consider((x - start.dx) / direction.dx, () => _vertical(x));
      }
    }
    if (direction.dy.abs() > 1e-6) {
      for (final y in ys) {
        consider((y - start.dy) / direction.dy, () => _horizontal(y));
      }
    }
    return (point: start + direction * best, guides: [?guide]);
  }

  /// The end point of a shape dragged from [start] to [end]. [constrained] is
  /// the explicit Shift or toggle constraint, which snapping never loosens.
  Snapped shape(
    ShapeKind kind,
    Offset start,
    Offset end, {
    bool constrained = false,
  }) {
    if (constrained) {
      final target = ShapeGeometry.constrain(kind, start, end);
      final delta = target - start;
      final length = delta.distance;
      if (length < ShapeGeometry.minExtent) return (point: target, guides: []);
      return _along(start, delta / length, length);
    }

    final delta = end - start;
    if (kind == ShapeKind.line) {
      final length = delta.distance;
      final angle = snapAngle(delta.direction);
      if (angle == null || length <= reach) return point(end);
      final direction = Offset.fromDirection(angle);
      final snapped = _along(
        start,
        direction,
        delta.dx * direction.dx + delta.dy * direction.dy,
      );
      return (
        point: snapped.point,
        guides: [
          SnapGuide('angle$angle', start, snapped.point),
          ...snapped.guides,
        ],
      );
    }

    final width = delta.dx.abs();
    final height = delta.dy.abs();
    if ((kind == ShapeKind.rectangle || kind == ShapeKind.ellipse) &&
        width > reach &&
        height > reach &&
        (width - height).abs() <= reach) {
      final direction = Offset(delta.dx.sign, delta.dy.sign) / math.sqrt2;
      final snapped = _along(
        start,
        direction,
        math.max(width, height) * math.sqrt2,
      );
      return (
        point: snapped.point,
        guides: [SnapGuide('equal', start, snapped.point), ...snapped.guides],
      );
    }
    return point(end);
  }

  /// Adjusts the transform a handle drag produced. [box] is the untransformed
  /// selection box and [single] the only selected image or text, whose own
  /// rotation and size are what should become round.
  ({BoxTransform transform, List<SnapGuide> guides}) transform(
    BoxTransform value, {
    required SelectionHandle handle,
    required Rect box,
    BoxedItem? single,
  }) {
    if (handle == SelectionHandle.move) {
      final snapped = this.box(
        boundsOfPoints([
          for (final corner in [
            box.topLeft,
            box.topRight,
            box.bottomRight,
            box.bottomLeft,
          ])
            value.apply(corner, box.center),
        ]),
      );
      return (
        transform: BoxTransform(
          offset: value.offset + snapped.point,
          rotation: value.rotation,
          scaleX: value.scaleX,
          scaleY: value.scaleY,
        ),
        guides: snapped.guides,
      );
    }

    if (handle == SelectionHandle.rotate) {
      final mirrored = value.scaleX * value.scaleY < 0;
      final base = (single?.rotation ?? 0) * (mirrored ? -1 : 1);
      final angle = snapAngle(_wrap(base + value.rotation));
      if (angle == null) return (transform: value, guides: []);
      final center = box.center + value.offset;
      final arm = Offset.fromDirection(angle, box.longestSide / 2 + reach * 4);
      return (
        transform: BoxTransform(
          offset: value.offset,
          rotation: _wrap(angle - base),
          scaleX: value.scaleX,
          scaleY: value.scaleY,
        ),
        guides: [SnapGuide('rotate$angle', center - arm, center + arm)],
      );
    }

    var x = value.scaleX.abs();
    var y = value.scaleY.abs();
    final keys = <String>[];
    // The size the selection had, and the true size of an image or text.
    double toRound(double factor, double side, double? own) {
      for (final target in [1.0, if (own != null) 1 / own.abs()]) {
        if ((factor - target).abs() * side <= reach) {
          keys.add('size$target');
          return target;
        }
      }
      return factor;
    }

    if ((x - y).abs() < 1e-9) {
      final even =
          single != null &&
          (single.scaleX.abs() - single.scaleY.abs()).abs() < 1e-9;
      x = y = toRound(x, box.longestSide, even ? single.scaleX : null);
    } else {
      if (handle.x != 0) x = toRound(x, box.width, single?.scaleX);
      if (handle.y != 0) y = toRound(y, box.height, single?.scaleY);
      // Back to the original proportions.
      if (handle.x != 0 && (x - y).abs() * box.width <= reach) {
        x = y;
        keys.add('even');
      } else if (handle.x == 0 && (x - y).abs() * box.height <= reach) {
        y = x;
        keys.add('even');
      }
    }
    if (keys.isEmpty) return (transform: value, guides: []);

    final scaled = BoxTransform(
      offset: value.offset,
      rotation: value.rotation,
      scaleX: value.scaleX.sign * x,
      scaleY: value.scaleY.sign * y,
    );
    // The side opposite to the handle stays where it was.
    final anchor =
        box.center -
        Offset(handle.x * box.width / 2, handle.y * box.height / 2);
    final held = value.apply(anchor, box.center);
    final result = BoxTransform(
      offset: scaled.offset + held - scaled.apply(anchor, box.center),
      rotation: scaled.rotation,
      scaleX: scaled.scaleX,
      scaleY: scaled.scaleY,
    );
    final opposite =
        anchor + Offset(handle.x * box.width, handle.y * box.height);
    return (
      transform: result,
      guides: [
        SnapGuide(keys.join(), held, result.apply(opposite, box.center)),
      ],
    );
  }
}

/// The snapping preference and the guides currently on screen. View state only:
/// never saved or exported.
class SnapFeedback extends ChangeNotifier {
  bool enabled = true;

  /// The current gesture is made by a finger.
  bool touch = false;

  List<SnapGuide> _guides = const [];
  List<SnapGuide> get guides => _guides;

  void show(List<SnapGuide> next) {
    if (listEquals(next, _guides)) return;
    final engaged = next.any((g) => !_guides.any((old) => old.key == g.key));
    _guides = next;
    if (engaged && touch) HapticFeedback.selectionClick();
    notifyListeners();
  }

  void clear() => show(const []);
}
