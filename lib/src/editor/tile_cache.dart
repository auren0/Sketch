import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../models/stroke.dart';
import '../rendering/stroke_renderer.dart';
import 'debug_perf_metrics.dart';

/// Physical pixel dimension of one square screen-resolution layer tile.
///
/// 512x512 RGBA = 1 MB per tile, balancing draw-call count and dirty-tile
/// re-bake cost when strokes overlap.
const int kTileSize = 512;

/// Paint passes for which a drawn tile counts as still on screen. One frame
/// takes up to two passes, and a layer's turn comes at any point of a pass.
const int _kRecentPasses = 4;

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

  final Map<TileCoord, _TileEntry> _tiles = {};

  bool matchesScaleAndRotation(double s, double r, double d) =>
      (scale - s).abs() < 1e-6 &&
      (rotation - r).abs() < 1e-6 &&
      (dpr - d).abs() < 1e-6;

  bool get isEmpty => _tiles.isEmpty;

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
}

class _TileEntry {
  _TileEntry({
    required this.layerId,
    required this.grid,
    required this.coord,
    required this.image,
    required this.lastFrame,
  }) : bytes = image.width * image.height * 4;

  final String layerId;
  final TileGrid grid;
  final TileCoord coord;
  ui.Image image;
  final int bytes;
  int lastFrame;
}

/// Per-layer tile grids: [current] for the active `(scale, rotation, dpr)`,
/// and optional [fallback] retained during zoom/pan until [current] completes.
class LayerTileState {
  LayerTileState(this.layerId);

  final String layerId;
  TileGrid? current;
  TileGrid? fallback;

  /// Reference & count of strokes already reflected in [current].
  List<Stroke>? bakedRef;
  int bakedCount = 0;

  bool get hasCurrent => current != null;
  bool get hasFallback => fallback != null && !fallback!.isEmpty;
}

/// Global LRU-bounded manager for 512x512 screen-resolution layer tiles.
class TileCacheManager {
  TileCacheManager();

  final Map<String, LayerTileState> _layers = {};
  final LinkedHashMap<_TileEntry, _TileEntry> _lru =
      LinkedHashMap<_TileEntry, _TileEntry>.identity();

  int _totalBytes = 0;
  int _frameStamp = 0;

  int get totalBytes => _totalBytes;
  int get tileCount => _lru.length;

  void beginFrame() {
    _frameStamp++;
  }

  LayerTileState stateFor(String layerId) =>
      _layers.putIfAbsent(layerId, () => LayerTileState(layerId));

  void syncLayerIds(Set<String> liveIds) {
    final stale = _layers.keys.where((id) => !liveIds.contains(id)).toList();
    for (final id in stale) {
      clearLayer(id);
      _layers.remove(id);
    }
  }

  void clearLayer(String layerId) {
    final state = _layers[layerId];
    if (state == null) return;
    _releaseGrid(state.current);
    _releaseGrid(state.fallback);
    state.current = null;
    state.fallback = null;
    state.bakedRef = null;
    state.bakedCount = 0;
  }

  void releaseFallback(LayerTileState state) {
    if (state.fallback == null) return;
    _releaseGrid(state.fallback);
    state.fallback = null;
  }

  void clearAll() {
    for (final entry in _lru.keys.toList()) {
      entry.image.dispose();
    }
    _lru.clear();
    _totalBytes = 0;
    for (final state in _layers.values) {
      state.current?._tiles.clear();
      state.fallback?._tiles.clear();
      state.current = null;
      state.fallback = null;
      state.bakedRef = null;
      state.bakedCount = 0;
    }
  }

  /// Ensures [state.current] matches `(scale, rotation, dpr)`.
  ///
  /// When the scale/rotation/DPR changes, any non-empty [current] grid becomes
  /// [fallback] (keeping the previous fallback if [current] was empty so fast
  /// multi-step zoom keeps a visual proxy).
  TileGrid ensureCurrentGrid(
    LayerTileState state, {
    required double scale,
    required double rotation,
    required double dpr,
    required ui.Offset origin,
  }) {
    final cur = state.current;
    if (cur != null && cur.matchesScaleAndRotation(scale, rotation, dpr)) {
      return cur;
    }
    if (cur != null) {
      if (!cur.isEmpty) {
        _releaseGrid(state.fallback);
        state.fallback = cur;
      }
      state.current = null;
    }
    final next = TileGrid(
      scale: scale,
      rotation: rotation,
      dpr: dpr,
      origin: origin,
    );
    state.current = next;
    return next;
  }

  /// Touches an existing tile in [grid] so LRU keeps visible tiles hot.
  ui.Image? getTile(TileGrid grid, TileCoord coord) {
    final entry = grid._tiles[coord];
    if (entry == null) return null;
    entry.lastFrame = _frameStamp;
    _lru.remove(entry);
    _lru[entry] = entry;
    return entry.image;
  }

  /// Inserts or replaces tile [coord] in [grid], evicting stale tiles first to
  /// stay within [maxBytes]. Returns false if the tile cannot fit even after
  /// full eviction (caller should fall back gracefully).
  bool putTile(
    LayerTileState state,
    TileGrid grid,
    TileCoord coord,
    ui.Image image, {
    required int maxBytes,
  }) {
    final bytes = image.width * image.height * 4;
    final existing = grid._tiles[coord];
    if (existing != null) {
      _lru.remove(existing);
      _totalBytes -= existing.bytes;
      existing.image.dispose();
      grid._tiles.remove(coord);
    }

    if (!_evictFor(bytes, maxBytes, protectedLayerId: state.layerId)) {
      image.dispose();
      return false;
    }

    final entry = _TileEntry(
      layerId: state.layerId,
      grid: grid,
      coord: coord,
      image: image,
      lastFrame: _frameStamp,
    );
    grid._tiles[coord] = entry;
    _lru[entry] = entry;
    _totalBytes += bytes;
    return true;
  }

  /// Bakes [coord] from [strokes] intersecting [grid.tileDocBounds].
  ///
  /// With [keepRecent] nothing on screen is evicted to make room: when all
  /// visible tiles do not fit, layers would otherwise push each other out and
  /// be baked again on every frame.
  ui.Image? bakeTile(
    LayerTileState state,
    TileGrid grid,
    TileCoord coord,
    List<Stroke> strokes, {
    required ui.Rect docBounds,
    required int maxBytes,
    bool keepRecent = false,
  }) {
    if (!_evictFor(
      kTileSize * kTileSize * 4,
      maxBytes,
      protectedLayerId: state.layerId,
      keepRecent: keepRecent,
    )) {
      return null;
    }
    final tileDocRect = grid.tileDocBounds(coord.tx, coord.ty);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    grid.applyTileTransform(canvas, coord.tx, coord.ty, docBounds);
    if (kPerfDiagnostics) RenderCounters.tilesBaked++;
    for (final stroke in strokes) {
      if (!stroke.bounds.overlaps(tileDocRect)) continue;
      if (kPerfDiagnostics) RenderCounters.tileStrokes++;
      StrokeRenderer.paint(canvas, stroke);
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(kTileSize, kTileSize);
    picture.dispose();
    if (!putTile(state, grid, coord, image, maxBytes: maxBytes)) {
      return null;
    }
    return image;
  }

  /// Incrementally paints [newStrokes] onto ONLY existing tiles in [grid]
  /// that overlap [newStrokes]' bounds. Offscreen unallocated tiles are left
  /// untouched; they will bake from full strokes if panned into view.
  void paintIncremental(
    LayerTileState state,
    TileGrid grid,
    List<Stroke> newStrokes, {
    required ui.Rect docBounds,
  }) {
    if (grid.isEmpty || newStrokes.isEmpty) return;

    var dirty = newStrokes.first.bounds;
    for (var i = 1; i < newStrokes.length; i++) {
      dirty = dirty.expandToInclude(newStrokes[i].bounds);
    }
    final range = grid.tileRangeForDocRect(dirty, docBounds);
    if (range.isEmpty) return;

    for (var ty = range.minTy; ty <= range.maxTy; ty++) {
      for (var tx = range.minTx; tx <= range.maxTx; tx++) {
        final coord = TileCoord(tx, ty);
        final entry = grid._tiles[coord];
        if (entry == null) continue;
        final tileDocRect = grid.tileDocBounds(tx, ty);
        var hasOverlap = false;
        for (final s in newStrokes) {
          if (s.bounds.overlaps(tileDocRect)) {
            hasOverlap = true;
            break;
          }
        }
        if (!hasOverlap) continue;
        if (kPerfDiagnostics) RenderCounters.tilesIncremental++;

        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder)
          ..drawImage(entry.image, ui.Offset.zero, ui.Paint());
        grid.applyTileTransform(canvas, tx, ty, docBounds);
        for (final s in newStrokes) {
          if (s.bounds.overlaps(tileDocRect)) {
            StrokeRenderer.paint(canvas, s);
          }
        }
        final picture = recorder.endRecording();
        final next = picture.toImageSync(kTileSize, kTileSize);
        picture.dispose();
        entry.image.dispose();
        entry.image = next;
        entry.lastFrame = _frameStamp;
        _lru.remove(entry);
        _lru[entry] = entry;
      }
    }
  }

  /// Draws [grid] in fast (same scale/rotation/dpr) mode.
  void drawGridFast(
    ui.Canvas canvas,
    TileGrid grid, {
    required TileRange range,
    required double curScale,
    required double curRot,
    required ui.Offset curOrigin,
    required ui.Paint paint,
  }) {
    if (range.isEmpty || grid.isEmpty) return;
    final src = ui.Rect.fromLTWH(
      0,
      0,
      kTileSize.toDouble(),
      kTileSize.toDouble(),
    );
    final drawPaint = ui.Paint()
      ..color = paint.color
      ..blendMode = paint.blendMode
      ..filterQuality = ui.FilterQuality.low;

    canvas
      ..save()
      ..scale(1 / curScale)
      ..rotate(-curRot)
      ..translate(-curOrigin.dx, -curOrigin.dy);
    for (var ty = range.minTy; ty <= range.maxTy; ty++) {
      for (var tx = range.minTx; tx <= range.maxTx; tx++) {
        final img = getTile(grid, TileCoord(tx, ty));
        if (img == null) continue;
        final dst = grid.tileLogicalScreenRect(tx, ty, curOrigin);
        canvas.drawImageRect(img, src, dst, drawPaint);
      }
    }
    canvas.restore();
  }

  /// Draws [grid] as a view proxy mapped from its captured `(scale, rotation, dpr)`
  /// back into document space.
  void drawGridProxy(
    ui.Canvas canvas,
    TileGrid grid, {
    required ui.Paint paint,
  }) {
    if (grid.isEmpty) return;
    final src = ui.Rect.fromLTWH(
      0,
      0,
      kTileSize.toDouble(),
      kTileSize.toDouble(),
    );
    final drawPaint = ui.Paint()
      ..color = paint.color
      ..blendMode = paint.blendMode
      ..filterQuality = ui.FilterQuality.low;

    canvas
      ..save()
      ..scale(1 / (grid.scale * grid.dpr))
      ..rotate(-grid.rotation)
      ..translate(-grid.subpixelPhase.dx, -grid.subpixelPhase.dy);
    for (final entry in grid._tiles.values) {
      entry.lastFrame = _frameStamp;
      _lru.remove(entry);
      _lru[entry] = entry;
      final coord = entry.coord;
      final dst = ui.Rect.fromLTWH(
        coord.tx * kTileSize.toDouble(),
        coord.ty * kTileSize.toDouble(),
        kTileSize.toDouble(),
        kTileSize.toDouble(),
      );
      canvas.drawImageRect(entry.image, src, dst, drawPaint);
    }
    canvas.restore();
  }

  /// Evicts tiles in LRU order until `_totalBytes + neededBytes <= maxBytes`.
  /// Prefers tiles from previous frames, fallback grids, and non-protected layers.
  bool _evictFor(
    int neededBytes,
    int maxBytes, {
    String? protectedLayerId,
    bool keepRecent = false,
  }) {
    if (neededBytes > maxBytes) return false;
    if (_totalBytes + neededBytes <= maxBytes) return true;

    if (keepRecent) {
      for (final entry in _lru.keys.toList()) {
        if (entry.lastFrame > _frameStamp - _kRecentPasses) continue;
        _evictEntry(entry);
        if (_totalBytes + neededBytes <= maxBytes) return true;
      }
      return false;
    }

    // Pass 1: evict tiles not used in the current frame (offscreen / old fallback).
    for (final entry in _lru.keys.toList()) {
      if (_totalBytes + neededBytes <= maxBytes) return true;
      if (entry.lastFrame == _frameStamp) continue;
      _evictEntry(entry);
    }
    // Pass 2: evict fallback or other-layer tiles from current frame if needed.
    for (final entry in _lru.keys.toList()) {
      if (_totalBytes + neededBytes <= maxBytes) return true;
      final state = _layers[entry.layerId];
      final isCurrentActive =
          entry.layerId == protectedLayerId &&
          identical(state?.current, entry.grid);
      if (isCurrentActive) continue;
      _evictEntry(entry);
    }
    // Pass 3: hard cap safety — evict oldest remaining tile.
    for (final entry in _lru.keys.toList()) {
      if (_totalBytes + neededBytes <= maxBytes) return true;
      _evictEntry(entry);
    }
    return _totalBytes + neededBytes <= maxBytes;
  }

  void _evictEntry(_TileEntry entry) {
    if (_lru.remove(entry) == null) return;
    entry.grid._tiles.remove(entry.coord);
    _totalBytes -= entry.bytes;
    entry.image.dispose();
  }

  void _releaseGrid(TileGrid? grid) {
    if (grid == null) return;
    for (final entry in grid._tiles.values) {
      if (_lru.remove(entry) != null) {
        _totalBytes -= entry.bytes;
      }
      entry.image.dispose();
    }
    grid._tiles.clear();
  }
}
