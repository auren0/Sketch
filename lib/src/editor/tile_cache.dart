import 'dart:math' as math;
import 'dart:ui' as ui;

/// Physical pixel dimension of one square screen-resolution layer tile.
///
/// 512x512 RGBA = 1 MB per tile, balancing draw-call count and dirty-tile
/// re-bake cost when strokes overlap.
const int kTileSize = 512;

const ui.Rect kTileRect = ui.Rect.fromLTWH(
  0,
  0,
  kTileSize + 0.0,
  kTileSize + 0.0,
);

/// Inclusive integer range of tile coordinates `(tx, ty)` inside a [TileGrid].
class TileRange {
  const TileRange(this.minTx, this.maxTx, this.minTy, this.maxTy);

  static const TileRange empty = TileRange(0, -1, 0, -1);

  final int minTx;
  final int maxTx;
  final int minTy;
  final int maxTy;

  bool get isEmpty => minTx > maxTx || minTy > maxTy;

  int get count => isEmpty ? 0 : (maxTx - minTx + 1) * (maxTy - minTy + 1);

  bool contains(int tx, int ty) =>
      tx >= minTx && tx <= maxTx && ty >= minTy && ty <= maxTy;
}

/// Integer coordinate of a tile within a [TileGrid].
class TileCoord {
  const TileCoord(this.tx, this.ty);

  final int tx;
  final int ty;

  @override
  bool operator ==(Object other) =>
      other is TileCoord && other.tx == tx && other.ty == ty;

  @override
  int get hashCode => Object.hash(tx, ty);
}

/// Affine mapping for a screen-resolution tile grid fixed at `(scale, rotation, dpr)`.
///
/// A document point `p` maps to grid-physical space via:
/// `g(p) = subpixelPhase + R(rotation) * (p * scale * dpr)`.
/// When `curOrigin == origin`, tiles land on exact integer physical pixels
/// (`anchorFloor + tx * kTileSize`), avoiding resampling blur at any zoom/DPR.
class TileGrid {
  TileGrid({
    required this.scale,
    required this.rotation,
    required this.dpr,
    required this.origin,
  }) : _cos = math.cos(rotation),
       _sin = math.sin(rotation) {
    final anchorPx = ui.Offset(origin.dx * dpr, origin.dy * dpr);
    final floorPx = ui.Offset(
      anchorPx.dx.floorToDouble(),
      anchorPx.dy.floorToDouble(),
    );
    subpixelPhase = anchorPx - floorPx;
  }

  final double scale;
  final double rotation;
  final double dpr;
  final ui.Offset origin;
  late final ui.Offset subpixelPhase;
  final double _cos;
  final double _sin;

  bool matchesScaleAndRotation(double s, double r, double d) =>
      (scale - s).abs() < 1e-6 &&
      (rotation - r).abs() < 1e-6 &&
      (dpr - d).abs() < 1e-6;

  ui.Offset _rotate(ui.Offset v) =>
      ui.Offset(v.dx * _cos - v.dy * _sin, v.dx * _sin + v.dy * _cos);

  ui.Offset _unrotate(ui.Offset v) =>
      ui.Offset(v.dx * _cos + v.dy * _sin, -v.dx * _sin + v.dy * _cos);

  ui.Offset docToGrid(ui.Offset doc) =>
      subpixelPhase + _rotate(doc * (scale * dpr));

  ui.Offset gridToDoc(ui.Offset grid) =>
      _unrotate(grid - subpixelPhase) / (scale * dpr);

  ui.Rect _transformedRect(ui.Rect r, ui.Offset Function(ui.Offset) map) {
    final a = map(r.topLeft);
    final b = map(r.topRight);
    final c = map(r.bottomRight);
    final d = map(r.bottomLeft);
    final minX = math.min(math.min(a.dx, b.dx), math.min(c.dx, d.dx));
    final maxX = math.max(math.max(a.dx, b.dx), math.max(c.dx, d.dx));
    final minY = math.min(math.min(a.dy, b.dy), math.min(c.dy, d.dy));
    final maxY = math.max(math.max(a.dy, b.dy), math.max(c.dy, d.dy));
    return ui.Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  /// Document-space bounding box of tile `(tx, ty)` inflated slightly for AA.
  ui.Rect tileDocBounds(int tx, int ty) {
    final x0 = tx * kTileSize.toDouble();
    final y0 = ty * kTileSize.toDouble();
    final gridRect = ui.Rect.fromLTWH(
      x0,
      y0,
      kTileSize.toDouble(),
      kTileSize.toDouble(),
    );
    final margin = 2.0 / math.max(0.05, scale * dpr);
    return _transformedRect(gridRect, gridToDoc).inflate(margin);
  }

  /// Tile coordinate range covering [docRect] (clamped to [docBounds]).
  TileRange tileRangeForDocRect(ui.Rect docRect, ui.Rect docBounds) {
    final clipped = docRect.intersect(docBounds);
    if (clipped.isEmpty) return TileRange.empty;
    final g = _transformedRect(clipped, docToGrid);
    const eps = 1e-4;
    final minTx = (g.left / kTileSize).floor();
    final maxTx = ((g.right - eps) / kTileSize).floor();
    final minTy = (g.top / kTileSize).floor();
    final maxTy = ((g.bottom - eps) / kTileSize).floor();
    return TileRange(minTx, maxTx, minTy, maxTy);
  }

  /// Visible tile coordinates for the current screen [viewSize] and [curOrigin].
  TileRange visibleRange({
    required ui.Size viewSize,
    required ui.Offset curOrigin,
    required ui.Rect docBounds,
  }) {
    if (viewSize.isEmpty) return TileRange.empty;
    final viewGrid = ui.Rect.fromLTWH(
      -(curOrigin.dx * dpr - subpixelPhase.dx),
      -(curOrigin.dy * dpr - subpixelPhase.dy),
      viewSize.width * dpr,
      viewSize.height * dpr,
    );
    final docGrid = _transformedRect(docBounds, docToGrid);
    final inter = viewGrid.intersect(docGrid);
    if (inter.isEmpty) return TileRange.empty;
    const eps = 1e-4;
    return TileRange(
      (inter.left / kTileSize).floor(),
      ((inter.right - eps) / kTileSize).floor(),
      (inter.top / kTileSize).floor(),
      ((inter.bottom - eps) / kTileSize).floor(),
    );
  }

  /// Applies the transform that maps document coordinates into tile `(tx, ty)`
  /// physical pixels.
  void applyTileTransform(ui.Canvas canvas, int tx, int ty, ui.Rect docBounds) {
    canvas
      ..translate(-tx * kTileSize.toDouble(), -ty * kTileSize.toDouble())
      ..translate(subpixelPhase.dx, subpixelPhase.dy)
      ..rotate(rotation)
      ..scale(scale * dpr)
      ..clipRect(docBounds);
  }

  /// Logical screen rect of tile `(tx, ty)` when drawn in the matching
  /// `(scale, rotation, dpr)` view (even if panned to [curOrigin]).
  ui.Rect tileLogicalScreenRect(int tx, int ty, ui.Offset curOrigin) {
    final x = (curOrigin.dx * dpr - subpixelPhase.dx + tx * kTileSize) / dpr;
    final y = (curOrigin.dy * dpr - subpixelPhase.dy + ty * kTileSize) / dpr;
    final side = kTileSize / dpr;
    return ui.Rect.fromLTWH(x, y, side, side);
  }

  /// Turned document space: document units with the axes of the grid.
  ui.Rect tileTurnedRect(int tx, int ty) {
    final unit = 1 / (scale * dpr);
    return ui.Rect.fromLTRB(
      (tx * kTileSize - subpixelPhase.dx) * unit,
      (ty * kTileSize - subpixelPhase.dy) * unit,
      ((tx + 1) * kTileSize - subpixelPhase.dx) * unit,
      ((ty + 1) * kTileSize - subpixelPhase.dy) * unit,
    );
  }

  /// Pixels of tile `(tx, ty)` under [turned], a part of [tileTurnedRect].
  ui.Rect tilePixelsOf(int tx, int ty, ui.Rect turned) {
    final factor = scale * dpr;
    final x = subpixelPhase.dx - tx * kTileSize;
    final y = subpixelPhase.dy - ty * kTileSize;
    return ui.Rect.fromLTRB(
      turned.left * factor + x,
      turned.top * factor + y,
      turned.right * factor + x,
      turned.bottom * factor + y,
    );
  }

  /// Tiles that [turned] touches by more than a sliver.
  TileRange tileRangeForTurnedRect(ui.Rect turned) {
    if (turned.isEmpty) return TileRange.empty;
    final factor = scale * dpr / kTileSize;
    final x = subpixelPhase.dx / kTileSize;
    final y = subpixelPhase.dy / kTileSize;
    const eps = 1e-5;
    return TileRange(
      (turned.left * factor + x + eps).floor(),
      (turned.right * factor + x - eps).floor(),
      (turned.top * factor + y + eps).floor(),
      (turned.bottom * factor + y - eps).floor(),
    );
  }

  /// Bounds of [docRect] in turned document space.
  ui.Rect turnedBounds(ui.Rect docRect) => _transformedRect(docRect, _rotate);
}
