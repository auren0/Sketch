import 'dart:math' as math;
import 'dart:ui';

import '../models/document.dart';
import '../models/stroke.dart';
import 'selection.dart';

/// Operations that change the document's canvas. Pure: images are only moved,
/// turned and scaled through their parameters, never resampled.

/// Largest side a canvas can be given, as for new projects and exports.
const int kMaxCanvasSide = 4096;
const int kMinCanvasSide = 16;

enum CanvasTurn { right, left, half }

/// Allowed sides for [document]. A project that is already larger or smaller
/// (imported) keeps its own size as a limit, so it can still be rotated.
({int min, int max}) canvasSideLimits(SketchDocument document) => (
  min: math.min(kMinCanvasSide, math.min(document.width, document.height)),
  max: math.max(kMaxCanvasSide, math.max(document.width, document.height)),
);

bool canvasSizeAllowed(SketchDocument document, int width, int height) {
  final limits = canvasSideLimits(document);
  bool fits(int side) => side >= limits.min && side <= limits.max;
  return fits(width) && fits(height);
}

/// False when images turned by odd angles would be sheared by uneven scaling.
bool canScaleFreely(SketchDocument document) =>
    document.layers.every((layer) => layer.items.every(allowsFreeScale));

/// Keeps the area [rect] (whole pixels) and drops what lies fully outside.
SketchDocument cropCanvas(SketchDocument document, Rect rect) {
  final width = rect.width.round();
  final height = rect.height.round();
  return _transformed(
    document,
    width,
    height,
    BoxTransform(offset: -rect.topLeft),
    discardOutside: true,
  );
}

/// Changes the canvas size around the content. [anchorX] and [anchorY] are -1,
/// 0 or 1: the side of the canvas that keeps its distance to the content.
SketchDocument resizeCanvas(
  SketchDocument document,
  int width,
  int height, {
  int anchorX = 0,
  int anchorY = 0,
}) {
  // Whole pixels keep the pixel brush on its grid.
  final shift = Offset(
    ((width - document.width) * (anchorX + 1) / 2).floorToDouble(),
    ((height - document.height) * (anchorY + 1) / 2).floorToDouble(),
  );
  return _transformed(document, width, height, BoxTransform(offset: shift));
}

/// Scales everything to a new size. Uneven factors are averaged when
/// [canScaleFreely] is false.
SketchDocument scaleImage(SketchDocument document, int width, int height) {
  var x = width / document.width;
  var y = height / document.height;
  if (!canScaleFreely(document)) x = y = math.sqrt(x * y);
  return _transformed(
    document,
    width,
    height,
    BoxTransform(
      offset: _centerShift(document, width, height),
      scaleX: x,
      scaleY: y,
    ),
  );
}

SketchDocument flipCanvas(
  SketchDocument document, {
  required bool horizontal,
}) => _transformed(
  document,
  document.width,
  document.height,
  BoxTransform(scaleX: horizontal ? -1 : 1, scaleY: horizontal ? 1 : -1),
);

SketchDocument rotateCanvas(SketchDocument document, CanvasTurn turn) {
  final half = turn == CanvasTurn.half;
  final width = half ? document.width : document.height;
  final height = half ? document.height : document.width;
  return _transformed(
    document,
    width,
    height,
    BoxTransform(
      offset: _centerShift(document, width, height),
      rotation: switch (turn) {
        CanvasTurn.right => math.pi / 2,
        CanvasTurn.left => -math.pi / 2,
        CanvasTurn.half => math.pi,
      },
    ),
  );
}

Offset _centerShift(SketchDocument document, int width, int height) =>
    Offset((width - document.width) / 2, (height - document.height) / 2);

SketchDocument _transformed(
  SketchDocument document,
  int width,
  int height,
  BoxTransform transform, {
  bool discardOutside = false,
}) {
  if (width == document.width &&
      height == document.height &&
      transform.isIdentity) {
    return document;
  }
  final center = document.bounds.center;
  final area = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  // Duplicated layers share strokes, and keep sharing them.
  final done = Map<Stroke, Stroke>.identity();
  List<Stroke> moved(List<Stroke> items) => List<Stroke>.unmodifiable([
    for (final item in items)
      if (done.putIfAbsent(item, () => transformItem(item, transform, center))
          case final next when !discardOutside || next.bounds.overlaps(area))
        next,
  ]);
  return document.copyWith(
    width: width,
    height: height,
    layers: [
      for (final layer in document.layers)
        layer.copyWith(
          strokes: moved(layer.strokes),
          mask: layer.mask?.copyWith(strokes: moved(layer.mask!.strokes)),
        ),
    ],
  );
}
