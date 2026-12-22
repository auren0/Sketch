import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../models/brush.dart';
import '../models/stroke.dart';
import '../rendering/stroke_renderer.dart';
import 'debug_perf_metrics.dart';
import 'tile_cache.dart';
import 'tile_image.dart';

/// Paints the stroke under the pen at a cost that does not depend on its
/// length: the finished part collects in screen-resolution tiles and only the
/// last points are drawn anew on every frame.
///
/// Every coat of paint has tiles of its own, so soft edges and opacity look
/// the same as when the stroke is painted in one go.
class LiveStroke {
  LiveStroke({required this.brush, required this.seed, required this.lanes});

  final BrushSpec brush;
  final int seed;

  /// The stroke and its symmetry copies, equally long and growing.
  final List<List<StrokePoint>> lanes;

  /// Points that may be redrawn on every frame.
  static const int _maxTail = 256;

  /// More sets of tiles than this are too much memory; the copies then share
  /// one and are only told apart again once they are committed.
  static const int _maxTileSets = 12;

  /// Change of the average pen tilt, which scales the whole stroke, after
  /// which the finished part no longer fits.
  static const double _tiltTolerance = 0.03;

  Object? _view;
  TileGrid? _grid;
  int _finished = 0;
  double _tiltSum = 0;
  int _tiltCount = 0;
  double _finishedTilt = 0;
  List<_LiveTiles> _tiles = const [];
  List<StrokeRandom> _grainRandom = const [];
  late final List<ui.Rect> _bounds = [for (final _ in lanes) ui.Rect.zero];
  int _boundsCount = 0;

  /// Points already in the tiles.
  int get finishedCount => _finished;

  int get bytes => _tiles.fold(0, (sum, set) => sum + set.bytes);

  static bool supports(EditorTool tool) => switch (tool) {
    EditorTool.airbrush || EditorTool.eyedropper => false,
    _ => true,
  };

  /// Returns false, having painted nothing, while the stroke is short enough
  /// to be drawn as a whole.
  bool paint(
    ui.Canvas canvas, {
    required double scale,
    required double rotation,
    required double dpr,
    required ui.Offset origin,
    required ui.Size viewSize,
    required ui.Rect docBounds,
  }) {
    final points = lanes.first;
    if (_finished == 0 && points.length <= _maxTail) return false;

    final view = (scale, rotation, dpr, origin, viewSize);
    final tilt = _averageTilt(points);
    if (view != _view || (tilt - _finishedTilt).abs() > _tiltTolerance) {
      _reset();
      _view = view;
      _finishedTilt = tilt;
      _grid = TileGrid(
        scale: scale,
        rotation: rotation,
        dpr: dpr,
        origin: origin,
      );
    }
    final coats = StrokeRenderer.coatsFor(
      tool: brush.tool,
      color: brush.color,
      size: brush.size,
      opacity: brush.opacity,
      hardness: brush.hardness,
      pressureEnabled: brush.pressureEnabled,
      tilt: tilt,
    );
    _extendBounds(coats);
    if (points.length - _finished > _maxTail) {
      final to = _splitPoint(points);
      if (to > _finished) _finish(to, coats, viewSize, docBounds);
    }
    if (_finished == 0) return false;
    _draw(canvas, coats, docBounds);
    return true;
  }

  double _averageTilt(List<StrokePoint> points) {
    if (!brush.tiltEnabled) return 0;
    for (; _tiltCount < points.length; _tiltCount++) {
      _tiltSum += points[_tiltCount].tilt;
    }
    return _tiltSum / _tiltCount / (math.pi / 2);
  }

  void _extendBounds(List<StrokeCoat> coats) {
    final count = lanes.first.length;
    if (_boundsCount == count) return;
    for (var i = 0; i < lanes.length; i++) {
      final added = StrokeRenderer.boundsFor(
        tool: brush.tool,
        size: brush.size,
        points: _boundsCount == 0 ? lanes[i] : lanes[i].sublist(_boundsCount),
      );
      _bounds[i] = _boundsCount == 0
          ? added
          : _bounds[i].expandToInclude(added);
    }
    _boundsCount = count;
  }

  /// The last point that differs from the one before it, so that both pieces
  /// agree on the direction there.
  int _splitPoint(List<StrokePoint> points) {
    for (var i = points.length - 2; i > _finished; i--) {
      final step = points[i].position - points[i - 1].position;
      if (step.distanceSquared >= 0.0001) return i;
    }
    return _finished;
  }

  bool get _hasGrain => brush.tool == EditorTool.pencil;
  bool get _isPixel => brush.tool == EditorTool.pixel;

  void _finish(
    int to,
    List<StrokeCoat> coats,
    ui.Size viewSize,
    ui.Rect docBounds,
  ) {
    final grid = _grid!;
    final layers = _isPixel ? 1 : coats.length + (_hasGrain ? 1 : 0);
    if (_tiles.isEmpty) {
      final sets = lanes.length * layers <= _maxTileSets ? lanes.length : 1;
      _tiles = [for (var i = 0; i < sets; i++) _LiveTiles(grid, layers)];
      _grainRandom = [
        for (final _ in lanes) StrokeRandom(StrokeRenderer.grainSeed(seed)),
      ];
    }
    final visible = viewSize.isEmpty
        ? null
        : grid.visibleRange(
            viewSize: viewSize,
            curOrigin: grid.origin,
            docBounds: docBounds,
          );
    for (var lane = 0; lane < lanes.length; lane++) {
      final points = lanes[lane];
      final set = _tiles[_tiles.length == 1 ? 0 : lane];
      final piece = points.sublist(_finished, to + 1);
      final area = StrokeRenderer.boundsFor(
        tool: brush.tool,
        size: brush.size,
        points: piece,
      );
      void put(int layer, void Function(ui.Canvas canvas) draw) =>
          set.paint(layer, area, visible, docBounds, draw);

      if (_isPixel) {
        put(
          0,
          (canvas) => StrokeRenderer.paintPixel(
            canvas,
            color: brush.color,
            size: brush.size,
            points: piece,
          ),
        );
        continue;
      }
      for (var i = 0; i < coats.length; i++) {
        final shape = coats[i].shape(points, _finished, to);
        put(i, (canvas) => shape(canvas, _solid(coats[i])));
      }
      if (_hasGrain) {
        final grain = _grain(points, _grainRandom[lane], _finished, to);
        if (grain.isNotEmpty) {
          put(
            coats.length,
            (canvas) => StrokeRenderer.paintGrain(canvas, grain, brush.color),
          );
        }
      }
    }
    _finished = to;
  }

  Float32List _grain(
    List<StrokePoint> points,
    StrokeRandom random,
    int from, [
    int? to,
  ]) => StrokeRenderer.grainOf(
    points,
    size: brush.size,
    random: random,
    from: from,
    to: to,
  );

  /// Paint for a piece of a coat; the opacity is applied to all pieces at once.
  ui.Paint _solid(StrokeCoat coat) =>
      StrokeRenderer.coatPaint(coat, coat.color.withValues(alpha: 1))
        ..blendMode = ui.BlendMode.srcOver;

  void _draw(ui.Canvas canvas, List<StrokeCoat> coats, ui.Rect docBounds) {
    for (var i = 0; i < _tiles.length; i++) {
      final own = _tiles.length == lanes.length;
      _drawSet(
        canvas,
        _tiles[i],
        own ? [i] : [for (var lane = 0; lane < lanes.length; lane++) lane],
        coats,
        docBounds,
      );
    }
  }

  void _drawSet(
    ui.Canvas canvas,
    _LiveTiles set,
    List<int> members,
    List<StrokeCoat> coats,
    ui.Rect docBounds,
  ) {
    final bounds = members
        .map((lane) => _bounds[lane])
        .reduce((a, b) => a.expandToInclude(b))
        .intersect(docBounds);
    if (bounds.isEmpty) return;

    void group(double opacity, ui.BlendMode mode, void Function() draw) {
      if (kPerfDiagnostics) RenderCounters.strokeSaveLayers++;
      canvas.saveLayer(
        bounds,
        ui.Paint()
          ..blendMode = mode
          ..color = ui.Color.fromRGBO(255, 255, 255, opacity),
      );
      draw();
      canvas.restore();
    }

    void drawAll() {
      if (_isPixel) {
        set.draw(canvas, 0, ui.BlendMode.srcOver);
        for (final lane in members) {
          StrokeRenderer.paintPixel(
            canvas,
            color: brush.color,
            size: brush.size,
            points: lanes[lane].sublist(_finished),
          );
        }
        return;
      }
      for (var i = 0; i < coats.length; i++) {
        final coat = coats[i];
        final direct = coat.color.a >= 0.999;
        void pieces() {
          final mode = direct ? coat.blendMode : ui.BlendMode.srcOver;
          set.draw(canvas, i, mode);
          final paint = _solid(coat)..blendMode = mode;
          for (final lane in members) {
            coat.shape(lanes[lane], _finished)(canvas, paint);
          }
        }

        direct ? pieces() : group(coat.color.a, coat.blendMode, pieces);
      }
      if (_hasGrain) {
        set.draw(canvas, coats.length, ui.BlendMode.srcOver);
        for (final lane in members) {
          final random = _grainRandom[lane].clone();
          StrokeRenderer.paintGrain(
            canvas,
            _grain(lanes[lane], random, _finished),
            brush.color,
          );
        }
      }
    }

    final opacity = StrokeRenderer.groupOpacity(brush.tool, brush.opacity);
    if (opacity < 0.999) {
      group(opacity, ui.BlendMode.srcOver, drawAll);
    } else {
      drawAll();
    }
  }

  void _reset() {
    for (final set in _tiles) {
      set.dispose();
    }
    _tiles = const [];
    _finished = 0;
  }

  void dispose() => _reset();
}

/// Sparse screen-resolution tiles, several layers of them.
class _LiveTiles {
  _LiveTiles(this.grid, int layers)
    : _layers = [for (var i = 0; i < layers; i++) {}];

  final TileGrid grid;
  final List<Map<TileCoord, TileImage>> _layers;

  int get bytes {
    var sum = 0;
    for (final layer in _layers) {
      for (final tile in layer.values) {
        sum += tile.bytes;
      }
    }
    return sum;
  }

  void paint(
    int layer,
    ui.Rect area,
    TileRange? visible,
    ui.Rect docBounds,
    void Function(ui.Canvas canvas) draw,
  ) {
    final range = grid.tileRangeForDocRect(area, docBounds);
    if (range.isEmpty) return;
    for (var ty = range.minTy; ty <= range.maxTy; ty++) {
      for (var tx = range.minTx; tx <= range.maxTx; tx++) {
        if (visible != null && !visible.contains(tx, ty)) continue;
        if (!grid.tileDocBounds(tx, ty).overlaps(area)) continue;
        _layers[layer]
            .putIfAbsent(
              TileCoord(tx, ty),
              () => TileImage(kTileSize, kTileSize),
            )
            .paint((canvas) {
              grid.applyTileTransform(canvas, tx, ty, docBounds);
              draw(canvas);
            });
      }
    }
  }

  /// Draws onto a canvas with the view transform the tiles were made for.
  void draw(ui.Canvas canvas, int layer, ui.BlendMode mode) {
    final paint = ui.Paint()
      ..blendMode = mode
      ..isAntiAlias = false
      ..filterQuality = ui.FilterQuality.low;
    canvas
      ..save()
      ..scale(1 / grid.scale)
      ..rotate(-grid.rotation)
      ..translate(-grid.origin.dx, -grid.origin.dy);
    for (final MapEntry(key: coord, value: tile) in _layers[layer].entries) {
      final image = tile.image;
      if (image == null) continue;
      canvas.drawImageRect(
        image,
        kTileRect,
        grid.tileLogicalScreenRect(coord.tx, coord.ty, grid.origin),
        paint,
      );
    }
    canvas.restore();
  }

  void dispose() {
    for (final layer in _layers) {
      for (final tile in layer.values) {
        tile.dispose();
      }
      layer.clear();
    }
  }
}
