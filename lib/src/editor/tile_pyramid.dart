import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../models/brush.dart';
import '../models/layer.dart';
import '../models/layer_mask.dart';
import '../models/raster.dart';
import '../models/stroke.dart';
import '../models/text_item.dart';
import '../rendering/layer_nodes.dart';
import '../rendering/stroke_renderer.dart';
import 'debug_perf_metrics.dart';
import 'tile_cache.dart';
import 'tile_image.dart';

/// The view that tiles are drawn for.
@immutable
class TileView {
  const TileView({
    required this.scale,
    required this.rotation,
    required this.dpr,
    required this.origin,
    required this.size,
    required this.visibleDocRect,
    required this.docBounds,
    required this.overview,
    this.moving = false,
    this.rescaling = false,
    this.drawing = false,
  });

  final double scale;
  final double rotation;
  final double dpr;
  final ui.Offset origin;
  final ui.Size size;
  final ui.Rect visibleDocRect;
  final ui.Rect docBounds;

  /// Scale and origin at which the whole document is on screen.
  final (double, ui.Offset) overview;

  /// A gesture is running; [rescaling] when it also zooms or rotates.
  final bool moving;
  final bool rescaling;
  final bool drawing;
}

/// Neighbouring layers that share one set of tiles.
///
/// A layer of its own keeps its opacity and blend mode out of the tiles; they
/// are applied when the tiles are drawn. In a group they are baked in.
class TileSurface {
  TileSurface(
    List<SketchLayer> layers, {
    ui.Color? background,
    bool external = false,
  }) : this.nodes(
         [for (final layer in layers) LayerNode(layer)],
         background: background,
         external: external,
       );

  TileSurface.nodes(this._nodes, {this.background, this.external = false});

  List<LayerNode> _nodes;

  List<LayerNode> get nodes => _nodes;

  /// All layers and groups in [nodes].
  late List<SketchLayer> layers = _layersOf(_nodes);

  /// Painted below a group whose layers blend with it.
  final ui.Color? background;

  /// Drawn by someone else; only marks the place among the other surfaces.
  final bool external;

  bool get isGroup => _nodes.length > 1;

  /// Holds the strokes of a single layer and nothing else.
  bool get isPlain => _nodes.length == 1 && _nodes.single.isPlain;

  /// Everything painted here, masks included.
  Iterable<Stroke> get strokes =>
      _nodes.expand((node) => node.contents).expand((strokes) => strokes);

  bool contains(String layerId) => layers.any((l) => l.id == layerId);

  void _setNodes(List<LayerNode> nodes) {
    _nodes = nodes;
    layers = _layersOf(nodes);
  }

  static List<SketchLayer> _layersOf(List<LayerNode> nodes) => [
    for (final node in nodes)
      for (final part in node.all) part.layer,
  ];

  bool _sameContent(TileSurface other) {
    if (background != other.background ||
        external != other.external ||
        layers.length != other.layers.length) {
      return false;
    }
    for (var i = 0; i < layers.length; i++) {
      final a = layers[i];
      final b = other.layers[i];
      // A layer without its mask is something else than the masked layer.
      if (a.id != b.id || (a.mask == null) != (b.mask == null)) return false;
    }
    return true;
  }

  ui.Paint get paint =>
      isGroup ? ui.Paint() : LayerNode.paintOf(_nodes.single.layer);
}

class _Tile {
  /// What is shown: up to date when [ready], else an older state of the
  /// document. An empty tile that is ready has no image.
  TileImage? image;
  bool ready = false;
  _Build? build;
  int lastFrame = 0;

  /// Something to show instead of tiles of another scale.
  bool get hasContent => ready || image != null;

  int get bytes => (image?.bytes ?? 0) + (build?.bytes ?? 0);

  void dropBuild() {
    build?.dispose();
    build = null;
  }

  void dispose() {
    dropBuild();
    image?.dispose();
    image = null;
    ready = false;
  }
}

/// A piece of a tile: strokes of one layer, a finished image of layers or
/// pieces that are put together first.
class _Part {
  _Part.strokes(this.strokes, this.paint)
    : image = null,
      fill = null,
      nested = null,
      wholeTile = false;
  _Part.image(this.image, this.paint)
    : strokes = const [],
      fill = null,
      nested = null,
      wholeTile = false;
  _Part.fill(this.fill, {this.wholeTile = false})
    : strokes = const [],
      image = null,
      nested = null,
      paint = null;
  _Part.nested(this.nested, this.paint)
    : strokes = const [],
      image = null,
      fill = null,
      wholeTile = false;

  final List<Stroke> strokes;
  final TileImage? image;
  final ui.Color? fill;
  final _Build? nested;

  /// The [fill] does not end at the edges of the canvas.
  final bool wholeTile;

  /// Set when the part has to be composited as a whole.
  final ui.Paint? paint;

  void dispose() {
    image?.dispose();
    nested?.dispose();
  }
}

/// Collects the parts of a tile that covers [area] of the document.
class _TileSink implements LayerSink {
  _TileSink(this.area, this.readyImage);

  final ui.Rect area;

  /// A finished image of nothing but these strokes; true without an image when
  /// there is nothing to see.
  final (bool, TileImage?) Function(List<Stroke> strokes) readyImage;

  /// Innermost last.
  final List<(ui.Paint?, List<_Part>)> _open = [(null, [])];

  List<_Part> get parts => _open.last.$2;

  @override
  void begin(ui.Paint paint) => _open.add((paint, []));

  @override
  void end() {
    final (paint, inner) = _open.removeLast();
    _put(inner.isEmpty ? null : _Part.nested(_Build(inner), paint), paint!);
  }

  /// Adds [part], null for something without content, unless that shows nothing
  /// or leaves nothing.
  void _put(_Part? part, ui.Paint paint) {
    final mode = paint.blendMode;
    if (part == null && mode == ui.BlendMode.dstIn) {
      _clear();
    } else if (part != null) {
      final needsBackdrop =
          mode == ui.BlendMode.dstIn || mode == ui.BlendMode.srcATop;
      if (needsBackdrop && parts.isEmpty) {
        part.dispose();
      } else {
        parts.add(part);
      }
    }
  }

  void _clear() {
    for (final part in parts) {
      part.dispose();
    }
    parts.clear();
  }

  @override
  void content(LayerNode node, ui.Paint paint, {required bool fresh}) {
    final (ready, image) = readyImage(node.layer.strokes);
    if (ready) {
      _put(image == null ? null : _Part.image(image, paint), paint);
      return;
    }
    final strokes = _touching(node.layer.strokes);
    final apart =
        !LayerNode.isPlainPaint(paint) || !fresh && node.layer.needsIsolation;
    _put(
      strokes.isEmpty ? null : _Part.strokes(strokes, apart ? paint : null),
      paint,
    );
  }

  @override
  void mask(LayerNode node) {
    if (parts.isEmpty) return;
    final mask = node.layer.mask!;
    final (ready, image) = readyImage(mask.strokes);
    final strokes = ready ? const <Stroke>[] : _touching(mask.strokes);
    if (image == null && strokes.isEmpty) {
      if (mask.idleValue == 255) return;
      if (mask.idleValue == 0) {
        _clear();
        return;
      }
    }
    parts.add(
      _Part.nested(
        _Build([
          _Part.fill(CanvasSink.maskFill(mask), wholeTile: true),
          if (image != null) _Part.image(image, ui.Paint()),
          if (strokes.isNotEmpty) _Part.strokes(strokes, null),
        ]),
        CanvasSink.maskPaint(mask),
      ),
    );
  }

  List<Stroke> _touching(List<Stroke> strokes) => [
    for (final stroke in strokes)
      if (stroke.bounds.overlaps(area)) stroke,
  ];
}

/// A tile being painted, a slice of its strokes at a time.
class _Build {
  _Build(this.parts);

  final List<_Part> parts;
  TileImage image = TileImage(kTileSize, kTileSize);

  /// Collects a part that is composited as a whole over several slices.
  TileImage? _side;
  int _part = 0;
  int _stroke = 0;

  /// The renderer is still working on the last slice.
  bool inFlight = false;

  bool get isDone => _part >= parts.length;

  bool get _isStarted => _part > 0 || _stroke > 0;

  int get bytes {
    var sum = image.bytes + (_side?.bytes ?? 0);
    for (final part in parts.skip(_part)) {
      sum += part.nested?.bytes ?? 0;
    }
    return sum;
  }

  /// The images that the last slice may have changed.
  Iterable<TileImage> get images sync* {
    yield image;
    if (_side case final side?) yield side;
    if (isDone) return;
    if (parts[_part].nested case final nested?) yield* nested.images;
  }

  double get remaining {
    var sum = 0.0;
    for (var i = _part; i < parts.length; i++) {
      sum += _workOf(parts[i], i == _part ? _stroke : 0);
    }
    return sum;
  }

  static double _workOf(_Part part, int from) {
    if (part.nested case final nested?) return 0.1 + nested.remaining;
    if (part.image != null || part.fill != null) return 0.1;
    var sum = 0.0;
    for (var i = from; i < part.strokes.length; i++) {
      sum += strokeWork(part.strokes[i]);
    }
    return sum;
  }

  /// Whether [part] has to be put together in an image of its own because that
  /// takes several slices.
  bool _takesSlices(_Part part, double budget) =>
      part.nested != null &&
      (part.nested!._isStarted || part.nested!.remaining > budget);

  /// Paints strokes worth about [budget], at least one, and returns the work
  /// done.
  double step(
    double budget,
    double pixelScale,
    void Function(ui.Canvas canvas) toDocument,
  ) {
    var done = 0.0;

    void strokesOf(ui.Canvas canvas, _Part part) {
      canvas.save();
      toDocument(canvas);
      for (; _stroke < part.strokes.length; _stroke++) {
        if (done > 0 && done >= budget) break;
        final stroke = part.strokes[_stroke];
        if (kPerfDiagnostics) RenderCounters.tileStrokes++;
        StrokeRenderer.paint(canvas, stroke, pixelScale: pixelScale);
        done += strokeWork(stroke);
      }
      canvas.restore();
    }

    void next() {
      _part++;
      _stroke = 0;
    }

    while (!isDone && (done == 0 || done < budget)) {
      final current = parts[_part];
      final side = _side;
      final whole = current.paint;
      if (_takesSlices(current, budget)) {
        final nested = current.nested!;
        done += nested.step(budget - done, pixelScale, toDocument);
        // Lazy images must not pile up inside each other; the next slice goes
        // on with real pixels.
        if (!nested.isDone || budget.isFinite && nested.image.needsFlatten) {
          break;
        }
        image.paint(
          (canvas) =>
              canvas.drawImage(nested.image.image!, ui.Offset.zero, whole!),
        );
        nested.dispose();
        next();
        continue;
      }
      if (whole != null &&
          current.image == null &&
          current.nested == null &&
          (side != null || _workOf(current, 0) > budget)) {
        final target = side ?? (_side = TileImage(kTileSize, kTileSize));
        target.paint((canvas) => strokesOf(canvas, current));
        if (_stroke < current.strokes.length) break;
        image.paint(
          (canvas) => canvas.drawImage(target.image!, ui.Offset.zero, whole),
        );
        target.dispose();
        _side = null;
        next();
        continue;
      }
      image.paint((canvas) {
        while (!isDone && (done == 0 || done < budget)) {
          final part = parts[_part];
          final paint = part.paint;
          final ready = part.image;
          final fill = part.fill;
          if (part.nested case final nested?) {
            if (_takesSlices(part, budget)) return;
            canvas.saveLayer(kTileRect, paint!);
            done += nested._paintAll(canvas, pixelScale, toDocument);
            canvas.restore();
          } else if (fill != null) {
            _fill(canvas, part, toDocument);
            done += 0.1;
          } else if (ready != null) {
            canvas.drawImage(ready.image!, ui.Offset.zero, paint!);
            done += 0.1;
          } else if (paint == null) {
            strokesOf(canvas, part);
            if (_stroke < part.strokes.length) return;
          } else {
            if (_workOf(part, 0) > budget) return;
            canvas.saveLayer(kTileRect, paint);
            final limit = budget;
            budget = double.infinity;
            strokesOf(canvas, part);
            budget = limit;
            canvas.restore();
          }
          next();
        }
      });
    }
    return done;
  }

  static void _fill(
    ui.Canvas canvas,
    _Part part,
    void Function(ui.Canvas canvas) toDocument,
  ) {
    canvas.save();
    if (!part.wholeTile) toDocument(canvas);
    canvas.drawPaint(ui.Paint()..color = part.fill!);
    canvas.restore();
  }

  /// Paints everything straight onto [canvas] and returns the work done.
  double _paintAll(
    ui.Canvas canvas,
    double pixelScale,
    void Function(ui.Canvas canvas) toDocument,
  ) {
    var done = 0.1;
    for (final part in parts) {
      if (part.fill != null) {
        _fill(canvas, part, toDocument);
        continue;
      }
      final paint = part.paint;
      if (part.image case final ready?) {
        canvas.drawImage(ready.image!, ui.Offset.zero, paint!);
        continue;
      }
      if (paint != null) canvas.saveLayer(kTileRect, paint);
      if (part.nested case final nested?) {
        done += nested._paintAll(canvas, pixelScale, toDocument);
      } else {
        canvas.save();
        toDocument(canvas);
        for (final stroke in part.strokes) {
          if (kPerfDiagnostics) RenderCounters.tileStrokes++;
          StrokeRenderer.paint(canvas, stroke, pixelScale: pixelScale);
          done += strokeWork(stroke);
        }
        canvas.restore();
      }
      if (paint != null) canvas.restore();
    }
    _part = parts.length;
    return done;
  }

  /// Hands over the finished image.
  TileImage take() {
    final result = image;
    image = TileImage(kTileSize, kTileSize);
    return result;
  }

  void dispose() {
    image.dispose();
    _side?.dispose();
    for (final part in parts) {
      part.dispose();
    }
  }
}

/// Rough cost of rasterizing [stroke] relative to others.
double strokeWork(Stroke stroke) {
  if (stroke is RasterItem || stroke is TextItem) return 1;
  final weight = switch (stroke.tool) {
    EditorTool.pencil => 0.6,
    EditorTool.ink || EditorTool.eraser => 0.3,
    EditorTool.airbrush => 8.0,
    _ => 0.4,
  };
  return weight * (stroke.points.length + 10) / 90;
}

/// Tiles of all surfaces at one scale and rotation.
class _Level {
  _Level(this.grid);

  final TileGrid grid;
  final Map<TileSurface, Map<TileCoord, _Tile>> tiles = Map.identity();

  double get pixelScale => grid.scale * grid.dpr;

  _Tile? tile(TileSurface surface, TileCoord coord) => tiles[surface]?[coord];

  _Tile tileOf(TileSurface surface, TileCoord coord) =>
      (tiles[surface] ??= {})[coord] ??= _Tile();

  void drop(TileSurface surface, TileCoord coord) =>
      tiles[surface]?.remove(coord)?.dispose();

  void dropSurface(TileSurface surface) {
    tiles.remove(surface)?.values.forEach(_disposeTile);
  }

  static void _disposeTile(_Tile tile) => tile.dispose();
}

class _Job {
  const _Job(this.level, this.surface, this.coord, this.tile);

  final _Level level;
  final TileSurface surface;
  final TileCoord coord;
  final _Tile tile;
}

/// Screen-resolution tiles of the drawing at the scales seen last, plus the
/// whole document at a small scale.
///
/// Whatever the view shows is covered by tiles of some scale, so a gesture
/// never has to replay strokes. Tiles of the exact scale are painted in slices
/// that keep the renderer busy for a few milliseconds each, visible ones first.
class TilePyramid {
  TilePyramid({required this.maxBytes, required this.onChanged});

  /// Tiles that are not needed for the current view are dropped above this.
  int maxBytes;

  /// Called when a tile that may be on screen has changed.
  final void Function() onChanged;

  /// Older scales kept besides the current one and the overview.
  static const int _olderLevels = 3;

  /// Surfaces no longer in use that may still help to build others.
  static const int _maxSpares = 6;

  /// How long the renderer may work on one slice.
  static const double _restMs = 10;
  static const double _busyMs = 5;

  /// Work done within a frame: when nothing can be shown instead, when an
  /// older state can, and while panning.
  static const double _bareWork = 250;
  static const double _quickWork = 24;
  static const double _panWork = 4;

  static const Duration _patience = Duration(milliseconds: 500);

  /// [strokeWork] that one frame may draw straight from the strokes, which
  /// keeps a view without tiles of its scale sharp. Above it stretched tiles
  /// stand in, as replaying a large drawing takes several frames.
  static const double _directWork = 32;

  /// What is left of it in this frame, and whether all of the view fits.
  double _directLeft = 0;
  bool? _zoomFits;

  TileView? _view;
  final List<TileSurface> _surfaces = [];
  List<TileSurface> _wanted = const [];
  List<TileSurface> _shown = const [];
  Object? _wantedPlan;
  Object? _shownPlan;

  /// Most recently used first.
  final List<_Level> _levels = [];
  _Level? _overview;
  int _frame = 0;

  /// Some part of the last frame had no tiles at all.
  bool _uncovered = false;

  double _slice = 8;
  bool _baking = false;
  bool _disposed = false;
  int _generation = 0;
  Timer? _timer;
  Timer? _patienceTimer;

  /// Surfaces to draw, bottom first.
  List<TileSurface> get surfaces => _shown;

  /// The plan that was given with [surfaces].
  Object? get shownPlan => _shownPlan;

  int get totalBytes {
    var sum = 0;
    for (final tile in _allTiles) {
      sum += tile.bytes;
    }
    return sum;
  }

  int get tileCount => _allTiles.where((t) => t.image != null).length;

  Iterable<_Tile> get _allTiles => _levels
      .expand((level) => level.tiles.values)
      .expand((tiles) => tiles.values);

  /// Whether everything on screen is drawn from tiles of the exact scale.
  bool get isSettled {
    final view = _view;
    return view != null &&
        !view.moving &&
        identical(_shown, _wanted) &&
        _nextVisible() == null;
  }

  // --- Content --------------------------------------------------------------

  /// Sets what is to be shown. Until the new surfaces have their tiles, the
  /// old ones are drawn. [layers] are all layers of the document; [plan] tells
  /// how the surfaces are put together and comes back as [shownPlan].
  void setSurfaces(
    List<TileSurface> next,
    List<SketchLayer> layers, {
    Object? plan,
  }) {
    final byId = {
      for (final layer in layers) ...{
        layer.id: layer,
        if (layer.mask case final mask?)
          LayerMask.idFor(layer.id): mask.asLayer(layer.id),
      },
    };
    final wanted = [for (final surface in next) _adopt(surface)];
    for (final surface in _surfaces.toList()) {
      if (wanted.contains(surface)) continue;
      if (surface.layers.every((l) => byId.containsKey(l.id))) {
        _follow(surface, byId);
      } else if (!_shown.contains(surface)) {
        _forget(surface);
      }
    }
    if (!listEquals(wanted, _wanted)) _wanted = wanted;
    _wantedPlan = plan;
    if (identical(_shown, _wanted)) _shownPlan = plan;
    _switchIfReady();
  }

  /// Brings a surface that is not wanted in line with the document. When more
  /// than its strokes has changed it stays as it is, to be shown until the new
  /// surfaces are ready.
  void _follow(TileSurface surface, Map<String, SketchLayer> byId) {
    final nodes = [
      for (final node in surface.nodes)
        node.map((layer) {
          final next = byId[layer.id]!;
          return next.mask == null ||
                  layer.mask != null && next.activeMask != null
              ? next
              : next.withMask(null);
        }),
    ];
    if (surface.nodes.every((node) => node.isPlain) ||
        LayerNode.sameSettings(surface.nodes, nodes)) {
      _update(surface, nodes);
    }
  }

  /// Adds [surface] to those that are kept up to date.
  TileSurface add(TileSurface surface) {
    final own = _adopt(surface);
    if (!_wanted.contains(own)) {
      _shown = _wanted = [..._wanted, own];
      _shownPlan = _wantedPlan = null;
    }
    return own;
  }

  TileSurface _adopt(TileSurface surface) {
    for (final existing in _surfaces) {
      if (existing._sameContent(surface)) {
        _update(existing, surface.nodes);
        return existing;
      }
    }
    _surfaces.add(surface);
    return surface;
  }

  void _forget(TileSurface surface) {
    _surfaces.remove(surface);
    for (final level in _levels) {
      level.dropSurface(surface);
    }
  }

  void _switchIfReady() {
    if (identical(_shown, _wanted)) return;
    if (_shown.isNotEmpty && !_wanted.every(_canShow)) return;
    _shown = _wanted;
    _shownPlan = _wantedPlan;
    final spares = [
      for (final surface in _surfaces)
        if (!_wanted.contains(surface)) surface,
    ];
    for (final surface in spares.take(
      math.max(0, spares.length - _maxSpares),
    )) {
      _forget(surface);
    }
  }

  bool _canShow(TileSurface surface) {
    if (surface.external) return true;
    final view = _view;
    if (view == null) return false;
    final level = view.rescaling ? _overview : _current;
    if (level == null) return false;
    return _coords(
      level,
      all: view.rescaling,
    ).every((coord) => level.tile(surface, coord)?.hasContent ?? false);
  }

  /// Brings the tiles of [surface] in line with [next], the same layers with
  /// possibly other content.
  void _update(TileSurface surface, List<LayerNode> next) {
    final previous = surface.nodes;
    surface._setNodes(next);
    if (!LayerNode.sameSettings(previous, next, ignoreTop: !surface.isGroup)) {
      _markStale(surface, null);
      return;
    }
    for (var i = 0; i < next.length; i++) {
      if (identical(previous[i], next[i])) continue;
      final before = previous[i].contents.iterator;
      final after = next[i].contents.iterator;
      while (before.moveNext() && after.moveNext()) {
        if (identical(before.current, after.current)) continue;
        final (removed, added) = _difference(before.current, after.current);
        final onTop =
            removed.isEmpty &&
            added.isNotEmpty &&
            surface.isPlain &&
            identical(after.current.last, added.last);
        if (onTop) {
          _paintOver(surface, added);
        } else {
          _markStale(surface, [...removed, ...added]);
        }
      }
    }
  }

  static (List<Stroke>, List<Stroke>) _difference(
    List<Stroke> before,
    List<Stroke> after,
  ) {
    final shorter = math.min(before.length, after.length);
    var start = 0;
    while (start < shorter && identical(before[start], after[start])) {
      start++;
    }
    var end = 0;
    while (end < shorter - start &&
        identical(
          before[before.length - 1 - end],
          after[after.length - 1 - end],
        )) {
      end++;
    }
    return (
      before.sublist(start, before.length - end),
      after.sublist(start, after.length - end),
    );
  }

  /// Every tile has to be painted again, for example with images that have
  /// just been decoded. The old state stays on screen until then.
  void markAllStale() {
    for (final surface in _surfaces) {
      _markStale(surface, null);
    }
  }

  void _markStale(TileSurface surface, List<Stroke>? changed) {
    for (final level in _levels) {
      final tiles = level.tiles[surface];
      if (tiles == null) continue;
      final keep =
          (level == _current || level == _overview) &&
          (_wanted.contains(surface) || _shown.contains(surface));
      for (final coord in tiles.keys.toList()) {
        if (changed != null && !_touches(level, coord, changed)) continue;
        if (keep) {
          final tile = tiles[coord]!;
          tile
            ..ready = false
            ..dropBuild();
          // Something that was empty tells nothing about its new content.
          if (tile.image == null) tiles.remove(coord);
        } else {
          level.drop(surface, coord);
        }
      }
    }
  }

  static bool _touches(_Level level, TileCoord coord, List<Stroke> strokes) {
    final area = level.grid.tileDocBounds(coord.tx, coord.ty);
    return strokes.any((s) => s.bounds.overlaps(area));
  }

  /// Adds newly drawn [strokes] to the tiles of a layer.
  void _paintOver(TileSurface surface, List<Stroke> strokes) {
    final inUse = _wanted.contains(surface) || _shown.contains(surface);
    for (final level in _levels) {
      final tiles = level.tiles[surface];
      if (tiles == null) continue;
      final keep = inUse && (level == _current || level == _overview);
      for (final coord in tiles.keys.toList()) {
        final area = level.grid.tileDocBounds(coord.tx, coord.ty);
        final added = [
          for (final stroke in strokes)
            if (stroke.bounds.overlaps(area)) stroke,
        ];
        if (added.isEmpty) continue;
        if (!keep) {
          level.drop(surface, coord);
          continue;
        }
        final tile = tiles[coord]!;
        final build = tile.build;
        if (build != null) {
          build.parts.add(_Part.strokes(added, null));
        }
        if (!tile.hasContent) continue;
        if (kPerfDiagnostics) RenderCounters.tilesIncremental++;
        (tile.image ??= TileImage(kTileSize, kTileSize)).paint((canvas) {
          _toDocument(canvas, level, coord);
          for (final stroke in added) {
            StrokeRenderer.paint(canvas, stroke, pixelScale: level.pixelScale);
          }
        });
      }
    }
  }

  void _toDocument(ui.Canvas canvas, _Level level, TileCoord coord) => level
      .grid
      .applyTileTransform(canvas, coord.tx, coord.ty, _view!.docBounds);

  void clear() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    for (final level in _levels) {
      level.tiles.values
          .expand((tiles) => tiles.values)
          .forEach(_Level._disposeTile);
    }
    _levels.clear();
    _overview = null;
    _surfaces.clear();
    _wanted = _shown = const [];
    _wantedPlan = _shownPlan = null;
    _view = null;
  }

  void dispose() {
    _disposed = true;
    clear();
    _patienceTimer?.cancel();
  }

  // --- View -----------------------------------------------------------------

  set view(TileView view) {
    _view = view;
    _uncovered = false;
    _directLeft = _directWork;
    _zoomFits = null;
    _frame++;
    final (scale, origin) = view.overview;
    if (!view.rescaling) {
      final level = _level(view.scale, view.rotation, view.dpr, view.origin);
      _levels
        ..remove(level)
        ..insert(0, level);
      if (_overview == null || !view.moving && !view.drawing) {
        _overview = _level(scale, 0, view.dpr, origin);
      }
      var older = 0;
      for (final level in _levels.toList()) {
        if (level == _current || level == _overview) continue;
        if (level.tiles.isEmpty || ++older > _olderLevels) {
          level.tiles.keys.toList().forEach(level.dropSurface);
          _levels.remove(level);
        }
      }
    }
    _switchIfReady();
  }

  /// The place next to [origin] where the tiles made for this scale land on
  /// whole pixels; anywhere else they would be blurred.
  ui.Offset alignedOrigin(
    ui.Offset origin, {
    required double scale,
    required double rotation,
    required double dpr,
  }) {
    for (final level in _levels) {
      if (!level.grid.matchesScaleAndRotation(scale, rotation, dpr)) continue;
      final phase = level.grid.subpixelPhase;
      double align(double value, double phase) =>
          ((value * dpr - phase).roundToDouble() + phase) / dpr;
      return ui.Offset(align(origin.dx, phase.dx), align(origin.dy, phase.dy));
    }
    return origin;
  }

  _Level _level(double scale, double rotation, double dpr, ui.Offset origin) {
    for (final level in _levels) {
      if (level.grid.matchesScaleAndRotation(scale, rotation, dpr)) {
        return level;
      }
    }
    final level = _Level(
      TileGrid(scale: scale, rotation: rotation, dpr: dpr, origin: origin),
    );
    _levels.add(level);
    return level;
  }

  /// The level with the exact scale of the view.
  _Level? get _current {
    final view = _view;
    if (view == null || _levels.isEmpty) return null;
    final grid = _levels.first.grid;
    return grid.matchesScaleAndRotation(view.scale, view.rotation, view.dpr)
        ? _levels.first
        : null;
  }

  /// Tiles of [level] on screen, or all, from the centre outwards.
  List<TileCoord> _coords(_Level level, {bool all = false}) {
    final view = _view!;
    final grid = level.grid;
    final range = all
        ? grid.tileRangeForDocRect(view.docBounds, view.docBounds)
        : grid.visibleRange(
            viewSize: view.size,
            curOrigin: view.origin,
            docBounds: view.docBounds,
          );
    if (range.isEmpty) return const [];
    final cx = (range.minTx + range.maxTx) / 2;
    final cy = (range.minTy + range.maxTy) / 2;
    num distance(TileCoord c) =>
        math.pow(c.tx - cx, 2) + math.pow(c.ty - cy, 2);
    return [
      for (var ty = range.minTy; ty <= range.maxTy; ty++)
        for (var tx = range.minTx; tx <= range.maxTx; tx++) TileCoord(tx, ty),
    ]..sort((a, b) => distance(a).compareTo(distance(b)));
  }

  // --- Baking ---------------------------------------------------------------

  /// Paints the missing tiles on screen at once when that is quick or there is
  /// nothing else to show, and leaves the rest to [schedule].
  void bakeVisible() {
    final view = _view;
    final level = _current;
    if (view == null || level == null || view.rescaling) return;
    final jobs = <_Job>[];
    var work = 0.0;
    var bare = false;
    for (final coord in _coords(level)) {
      for (final surface in _wanted) {
        if (surface.external) continue;
        final tile = level.tileOf(surface, coord);
        if (tile.ready) continue;
        final build = _buildOf(level, surface, coord, tile);
        if (build == null) continue;
        if (build.inFlight) return;
        jobs.add(_Job(level, surface, coord, tile));
        work += build.remaining;
        bare |= !tile.hasContent && !_overviewCovers(surface);
      }
    }
    final limit = view.moving
        ? _panWork
        : bare && identical(_shown, _wanted)
        ? _bareWork
        : _quickWork;
    if (work > limit) {
      _switchIfReady();
      return;
    }
    for (final job in jobs) {
      while (!job.tile.build!.isDone) {
        _step(job, double.infinity);
      }
      _finish(job);
    }
    _switchIfReady();
  }

  bool _overviewCovers(TileSurface surface) {
    final level = _overview;
    if (level == null || level == _current) return false;
    return _coords(
      level,
      all: true,
    ).every((coord) => level.tile(surface, coord)?.hasContent ?? false);
  }

  /// The build of a tile that is not ready; null when the tile is empty, which
  /// makes it ready.
  _Build? _buildOf(
    _Level level,
    TileSurface surface,
    TileCoord coord,
    _Tile tile,
  ) {
    final running = tile.build;
    if (running != null) return running;
    final background = surface.background;
    final sink = _TileSink(
      level.grid.tileDocBounds(coord.tx, coord.ty),
      (strokes) => surface.isPlain
          ? (false, null)
          : _readyStrokes(level, surface, coord, strokes),
    );
    final parts = sink.parts;
    if (background != null) parts.add(_Part.fill(background));
    for (var i = 0; i < surface.nodes.length; i++) {
      if (surface.isGroup) {
        final (count, ready) = _readyPart(level, surface, i, coord);
        if (ready != null) {
          if (ready.image != null) parts.add(ready);
          i += count - 1;
          continue;
        }
      }
      surface.nodes[i].compose(
        sink,
        paint: surface.isGroup ? null : ui.Paint(),
        fresh: parts.isEmpty,
      );
    }
    if (parts.isEmpty) {
      tile
        ..image?.dispose()
        ..image = null
        ..ready = true;
      return null;
    }
    if (kPerfDiagnostics) RenderCounters.tilesBaked++;
    return tile.build = _Build(parts);
  }

  /// Finished tiles of another surface that hold the nodes from [index] on,
  /// and how many nodes that are.
  (int, _Part?) _readyPart(
    _Level level,
    TileSurface surface,
    int index,
    TileCoord coord,
  ) {
    var best = 0;
    _Part? part;
    for (final other in _surfaces) {
      final count = other.nodes.length;
      if (other == surface ||
          other.external ||
          other.background != null ||
          count <= best ||
          index + count > surface.nodes.length) {
        continue;
      }
      final tile = level.tile(other, coord);
      if (tile == null || !tile.ready) continue;
      final nodes = surface.nodes.sublist(index, index + count);
      if (count > 1 &&
          nodes.any((n) => n.layer.blendMode != LayerBlendMode.normal)) {
        continue;
      }
      if (!LayerNode.sameLook(other.nodes, nodes, ignoreTop: count == 1)) {
        continue;
      }
      best = count;
      final image = tile.image;
      part?.image?.dispose();
      part = _Part.image(
        image == null ? null : TileImage.copyOf(image),
        count == 1 ? LayerNode.paintOf(nodes.single.layer) : ui.Paint(),
      );
    }
    return (best, part);
  }

  /// The finished tile of a surface that holds just these [strokes].
  (bool, TileImage?) _readyStrokes(
    _Level level,
    TileSurface surface,
    TileCoord coord,
    List<Stroke> strokes,
  ) {
    for (final other in _surfaces) {
      if (other == surface ||
          other.external ||
          !other.isPlain ||
          !identical(other.layers.single.strokes, strokes)) {
        continue;
      }
      final tile = level.tile(other, coord);
      if (tile == null || !tile.ready) continue;
      final image = tile.image;
      return (true, image == null ? null : TileImage.copyOf(image));
    }
    return (false, null);
  }

  double _step(_Job job, double budget) => job.tile.build!.step(
    budget,
    job.level.pixelScale,
    (canvas) => _toDocument(canvas, job.level, job.coord),
  );

  /// Shows a finished build.
  void _finish(_Job job) {
    final build = job.tile.build!;
    job.tile.image?.dispose();
    job.tile
      ..image = build.take()
      ..ready = true
      ..lastFrame = _frame
      ..dropBuild();
    _makeRoom();
  }

  _Job? _nextVisible([Set<_Tile> except = const {}]) {
    final level = _current;
    if (level == null || _view!.rescaling) return null;
    return _next(level, _coords(level), except);
  }

  _Job? _nextOverview([Set<_Tile> except = const {}]) {
    final level = _overview;
    if (level == null || _view!.drawing) return null;
    // Frames of a gesture come first, unless they have nothing to show.
    if (_view!.moving && !_uncovered) return null;
    final job = _next(level, _coords(level, all: true), except);

    return job;
  }

  /// What the view and the overview take, which are never given up.
  int get _requiredBytes {
    final current = _current;
    final overview = _overview;
    var tiles = 0;
    if (current != null) tiles += _coords(current).length;
    if (overview != null && overview != current) {
      tiles += _coords(overview, all: true).length;
    }
    final surfaces = _wanted.where((surface) => !surface.external).length;
    return surfaces * tiles * kTileSize * kTileSize * 4;
  }

  /// Gives back what is not needed now, and keeps less from now on.
  void trim() {
    if (_view == null) return;
    maxBytes = maxBytes ~/ 2;
    _makeRoom(_requiredBytes);
  }

  _Job? _next(_Level level, List<TileCoord> coords, Set<_Tile> except) {
    for (final coord in coords) {
      for (final surface in _wanted) {
        if (surface.external) continue;
        final tile = level.tileOf(surface, coord);
        if (tile.ready || except.contains(tile)) continue;
        if (_buildOf(level, surface, coord, tile) == null) continue;
        return _Job(level, surface, coord, tile);
      }
    }
    return null;
  }

  /// Continues baking in the background until nothing is left to do.
  void schedule() {
    if (_disposed || _baking || _timer != null || _view == null) return;
    if (_wanted.isEmpty) return;
    _timer = Timer(Duration.zero, () {
      _timer = null;
      unawaited(_bakeSlice());
    });
  }

  Future<void> _bakeSlice() async {
    if (_baking || _disposed || _view == null) return;
    _baking = true;
    final generation = _generation;
    var worked = false;
    try {
      // What the renderer still has to do must not count for the slice.
      if (!kLazyImages) await _rendererIdle();
      if (generation != _generation) return;
      final clock = Stopwatch()..start();
      final done = <_Job>[];
      final touched = <_Tile>{};
      var budget = _slice;
      while (budget > 0) {
        final job = _nextVisible(touched) ?? _nextOverview(touched);
        if (job == null) break;
        final build = job.tile.build!;
        budget -= _step(job, budget);
        build.inFlight = kLazyImages;
        touched.add(job.tile);
        done.add(job);
      }
      final Set<TileImage> layered;
      if (done.isEmpty) {
        layered = kLazyImages ? _layeredImages() : const {};
        if (layered.isEmpty) return;
      } else {
        layered = const {};
      }
      worked = true;
      if (!kLazyImages) {
        _finishAll(done);
        await _rendererIdle();
      } else {
        final builds = [for (final job in done) job.tile.build!];
        await _patiently(
          Future.wait([
            for (final build in builds)
              for (final image in build.images) image.flatten(),
            for (final image in layered) image.flatten(),
          ]),
        );
        for (final build in builds) {
          build.inFlight = false;
        }
        if (generation != _generation) return;
        // Edits may have replaced a build in the meantime.
        _finishAll([
          for (var i = 0; i < done.length; i++)
            if (identical(done[i].tile.build, builds[i])) done[i],
        ]);
      }
      if (done.isEmpty) return;
      final ms = clock.elapsedMicroseconds / 1000;
      if (kPerfDiagnostics) debugLastSliceMs = ms;
      final view = _view;
      final target = view == null || view.moving || view.drawing
          ? _busyMs
          : _restMs;
      final full = budget <= 0;
      final change = (target / math.max(0.1, ms)).clamp(0.5, 1.6);
      if (full || change < 1) _slice = (_slice * change).clamp(0.5, 4000);
    } finally {
      _baking = false;
      if (worked || generation != _generation) schedule();
    }
  }

  double debugLastSliceMs = 0;

  void _finishAll(List<_Job> jobs) {
    var changed = false;
    for (final job in jobs) {
      if (!job.tile.build!.isDone) continue;
      _finish(job);
      changed = true;
    }
    if (!changed) return;
    _switchIfReady();
    onChanged();
  }

  /// Images on screen that still hold on to the pictures they were made from.
  Set<TileImage> _layeredImages() {
    if (_view!.drawing || _view!.moving) return const {};
    for (final tile in _allTiles) {
      final image = tile.image;
      if (image != null && image.needsFlatten) return {image};
    }
    return const {};
  }

  /// Completes when the renderer has done everything it was given so far.
  Future<void> _rendererIdle() async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder);
    final picture = recorder.endRecording();
    try {
      await _patiently(picture.toImage(1, 1).then((image) => image.dispose()));
    } finally {
      picture.dispose();
    }
  }

  /// Waits for the renderer, but not for ever: a hidden window may not render.
  Future<void> _patiently(Future<void> work) {
    final done = Completer<void>();
    final timer = _patienceTimer = Timer(_patience, () {
      if (!done.isCompleted) done.complete();
    });
    unawaited(
      work
          .catchError((Object error) {
            debugPrint('Tile rendering failed: $error');
          })
          .whenComplete(() {
            timer.cancel();
            if (!done.isCompleted) done.complete();
          }),
    );
    return done.future;
  }

  /// Drops what the current view does not need, the oldest first.
  void _makeRoom([int? limit]) {
    final total = totalBytes;
    if (total <= (limit ?? maxBytes)) return;
    var excess = total - (limit ?? math.max(maxBytes, _requiredBytes));
    if (excess <= 0) return;
    final current = _current;
    final onScreen = current == null
        ? const <TileCoord>{}
        : _coords(current).toSet();
    final candidates = <(int, _Level, TileSurface, TileCoord, _Tile)>[];
    for (final level in _levels) {
      for (final MapEntry(key: surface, value: tiles) in level.tiles.entries) {
        final spare = !_wanted.contains(surface) && !_shown.contains(surface);
        for (final MapEntry(key: coord, value: tile) in tiles.entries) {
          if (tile.bytes == 0) continue;
          if (!spare && level == current && onScreen.contains(coord)) continue;
          final rank = spare
              ? 0
              : level == _overview
              ? 2
              : 1;
          candidates.add((rank, level, surface, coord, tile));
        }
      }
    }
    candidates.sort((a, b) {
      final rank = a.$1.compareTo(b.$1);
      return rank != 0 ? rank : a.$5.lastFrame.compareTo(b.$5.lastFrame);
    });
    for (final (_, level, surface, coord, tile) in candidates) {
      if (excess <= 0) return;
      if (tile.build?.inFlight ?? false) continue;
      excess -= tile.bytes;
      level.drop(surface, coord);
    }
  }

  // --- Drawing --------------------------------------------------------------

  /// Whether all strokes in [area] can be drawn within one frame.
  bool _fits(ui.Rect area) {
    var work = 0.0;
    for (final surface in _shown) {
      if (surface.external) continue;
      for (final stroke in surface.strokes) {
        if (!stroke.bounds.overlaps(area)) continue;
        work += strokeWork(stroke);
        if (work > _directWork) return false;
      }
    }
    return true;
  }

  /// Draws the parts of [surface] without tiles of the exact scale, the
  /// [missing] ones or else everything on screen, from its strokes, so that
  /// they are sharp at once. False when that is too much work for a frame.
  bool _drawVectors(
    ui.Canvas canvas,
    TileSurface surface,
    ui.Paint paint,
    List<TileCoord>? missing,
  ) {
    final view = _view!;
    final grid = missing == null ? null : _current!.grid;
    var area = view.visibleDocRect.intersect(view.docBounds);
    if (missing != null) {
      var holes = grid!.tileDocBounds(missing.first.tx, missing.first.ty);
      for (final coord in missing.skip(1)) {
        holes = holes.expandToInclude(grid.tileDocBounds(coord.tx, coord.ty));
      }
      area = area.intersect(holes);
    } else if (!(_zoomFits ??= _fits(area))) {
      // All layers or none: a part of them would cost much and help little.
      return false;
    }
    if (area.isEmpty) return true;

    var work = 0.0;
    for (final stroke in surface.strokes) {
      if (!stroke.bounds.overlaps(area)) continue;
      work += strokeWork(stroke);
      if (work > _directLeft) return false;
    }
    _directLeft -= work;
    canvas.save();
    if (missing != null) {
      final holes = ui.Path();
      for (final coord in missing) {
        holes.addRect(grid!.tileTurnedRect(coord.tx, coord.ty));
      }
      canvas
        ..rotate(-grid!.rotation)
        ..clipPath(holes, doAntiAlias: false)
        ..rotate(grid.rotation);
    }
    // Triangles are kept per resolution. A view that stands still shares them
    // with its tiles; a zoom uses them in steps of half an octave, the finer
    // one, so that they are not made anew for every frame.
    var pixelScale = view.scale * view.dpr;
    if (missing == null) {
      final steps = (2 * math.log(pixelScale) / math.ln2).ceil();
      pixelScale = math.pow(2, steps / 2).toDouble();
    }
    final isolated =
        !surface.isPlain ||
        surface.layers.single.needsIsolation ||
        !LayerNode.isPlainPaint(paint);
    if (isolated) {
      canvas.saveLayer(
        area,
        ui.Paint()
          ..color = paint.color
          ..blendMode = paint.blendMode,
      );
    }
    final background = surface.background;
    if (background != null) {
      canvas.drawRect(area, ui.Paint()..color = background);
    }
    bool isEmpty(SketchLayer layer) =>
        !layer.strokes.any((stroke) => stroke.bounds.overlaps(area));
    final sink = CanvasSink.strokes(canvas, area, isEmpty: isEmpty, (
      canvas,
      layer,
    ) {
      for (final stroke in layer.strokes) {
        if (!stroke.bounds.overlaps(area)) continue;
        StrokeRenderer.paint(canvas, stroke, pixelScale: pixelScale);
      }
    });
    if (surface.isGroup) {
      LayerNode.composeAll(surface.nodes, sink, fresh: background == null);
    } else {
      surface.nodes.single.compose(sink, paint: ui.Paint(), fresh: true);
    }
    if (isolated) canvas.restore();
    canvas.restore();
    return true;
  }

  /// Draws [surface] onto a canvas that carries the view transform. Every
  /// pixel comes from one tile, so translucent layers do not add up.
  void draw(ui.Canvas canvas, TileSurface surface, ui.Paint paint) {
    final view = _view;
    if (view == null || view.size.isEmpty) return;
    final current = _current;
    final levels = [
      ?current,
      ...[
        for (final level in _levels)
          if (level != current &&
              level != _overview &&
              level.tiles.containsKey(surface))
            level,
      ]..sort((a, b) => _distance(a).compareTo(_distance(b))),
      if (_overview != current) ?_overview,
    ];
    paint
      ..isAntiAlias = false
      ..filterQuality = ui.FilterQuality.low;

    var missing = <TileCoord>[];
    if (current != null) {
      missing = _drawExact(canvas, current, surface, paint);
      if (missing.isEmpty) return;
    }
    if (_drawVectors(
      canvas,
      surface,
      paint,
      current == null ? null : missing,
    )) {
      return;
    }
    if (kPerfDiagnostics) RenderCounters.softDraws++;
    if (levels.isEmpty) return;

    final first = levels.first.grid;
    final turned = first.turnedBounds(
      view.visibleDocRect.intersect(view.docBounds),
    );
    if (turned.isEmpty) return;
    canvas
      ..save()
      ..rotate(-first.rotation);
    if (current == null) {
      _drawTurned(canvas, levels, 0, turned, surface, paint);
    } else {
      for (final coord in missing) {
        final part = first.tileTurnedRect(coord.tx, coord.ty).intersect(turned);
        if (!part.isEmpty) {
          _drawTurned(canvas, levels, 1, part, surface, paint);
        }
      }
    }
    canvas.restore();
  }

  /// How badly a level fits the view; sharper ones are preferred.
  double _distance(_Level level) {
    final view = _view!;
    final zoom =
        math.log(level.grid.scale * level.grid.dpr / (view.scale * view.dpr)) /
        math.ln2;
    return zoom >= 0 ? zoom : -2 * zoom;
  }

  /// Draws the tiles made for this very scale and returns the missing ones.
  List<TileCoord> _drawExact(
    ui.Canvas canvas,
    _Level level,
    TileSurface surface,
    ui.Paint paint,
  ) {
    final view = _view!;
    final missing = <TileCoord>[];
    canvas
      ..save()
      ..scale(1 / view.scale)
      ..rotate(-view.rotation)
      ..translate(-view.origin.dx, -view.origin.dy);
    for (final coord in _coords(level)) {
      final tile = level.tile(surface, coord);
      if (tile == null || !tile.hasContent) {
        missing.add(coord);
        continue;
      }
      tile.lastFrame = _frame;
      final image = tile.image?.image;
      if (image == null) continue;
      canvas.drawImageRect(
        image,
        kTileRect,
        level.grid.tileLogicalScreenRect(coord.tx, coord.ty, view.origin),
        paint,
      );
    }
    canvas.restore();
    return missing;
  }

  /// Fills [area], in document space turned like the levels before [index],
  /// from the first level that has something for it.
  void _drawTurned(
    ui.Canvas canvas,
    List<_Level> levels,
    int index,
    ui.Rect area,
    TileSurface surface,
    ui.Paint paint,
  ) {
    var next = index;
    while (next < levels.length && levels[next].tiles[surface] == null) {
      next++;
    }
    if (next >= levels.length) {
      _uncovered = true;
      return;
    }
    final level = levels[next];
    final grid = level.grid;
    final turn = grid.rotation - levels.first.grid.rotation;
    if (turn.abs() > 1e-6) {
      // Levels of other angles cannot be cut into matching rectangles, except
      // for the overview, which comes last and covers everything.
      if (level != _overview) {
        _drawTurned(canvas, levels, next + 1, area, surface, paint);
        return;
      }
      canvas
        ..save()
        ..clipRect(area, doAntiAlias: false)
        ..rotate(-turn);
      _drawTurned(
        canvas,
        [level],
        0,
        _rotatedBounds(area, turn),
        surface,
        paint,
      );
      canvas.restore();
      return;
    }

    final tiles = level.tiles[surface]!;
    final range = grid.tileRangeForTurnedRect(area);
    for (var ty = range.minTy; ty <= range.maxTy; ty++) {
      for (var tx = range.minTx; tx <= range.maxTx; tx++) {
        final cell = grid.tileTurnedRect(tx, ty).intersect(area);
        if (cell.isEmpty) continue;
        final tile = tiles[TileCoord(tx, ty)];
        if (tile == null || !tile.hasContent) {
          _drawTurned(canvas, levels, next + 1, cell, surface, paint);
          continue;
        }
        tile.lastFrame = _frame;
        final image = tile.image?.image;
        if (image == null) continue;
        canvas.drawImageRect(
          image,
          grid.tilePixelsOf(tx, ty, cell),
          cell,
          paint,
        );
      }
    }
  }

  static ui.Rect _rotatedBounds(ui.Rect rect, double angle) {
    final cos = math.cos(angle);
    final sin = math.sin(angle);
    var left = double.infinity;
    var top = double.infinity;
    var right = double.negativeInfinity;
    var bottom = double.negativeInfinity;
    for (final p in [
      rect.topLeft,
      rect.topRight,
      rect.bottomRight,
      rect.bottomLeft,
    ]) {
      final x = p.dx * cos - p.dy * sin;
      final y = p.dx * sin + p.dy * cos;
      left = math.min(left, x);
      top = math.min(top, y);
      right = math.max(right, x);
      bottom = math.max(bottom, y);
    }
    return ui.Rect.fromLTRB(left, top, right, bottom);
  }
}
