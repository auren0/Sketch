import 'package:flutter/foundation.dart';

/// Enables the rendering diagnostics (overlay, counters and stress test).
///
/// Debug mode is far too slow to measure, so profile builds have them as well.
/// Constant false in release builds, where all of it is compiled out.
const bool kPerfDiagnostics = !kReleaseMode;

/// Work done by the renderer since the last [reset]; diagnostics only.
abstract final class RenderCounters {
  /// Strokes recorded into any canvas (screen, tiles or snapshots).
  static int strokes = 0;

  /// Opacity groups and alpha-lock layers opened for strokes.
  static int strokeSaveLayers = 0;

  /// Tiles baked from scratch, and the strokes replayed for that.
  static int tilesBaked = 0;
  static int tileStrokes = 0;

  /// Tiles that got only the newly committed strokes painted on top.
  static int tilesIncremental = 0;

  /// Surfaces drawn partly from stretched tiles, or not at all.
  static int softDraws = 0;

  static void reset() {
    softDraws = 0;
    strokes = 0;
    strokeSaveLayers = 0;
    tilesBaked = 0;
    tileStrokes = 0;
    tilesIncremental = 0;
  }
}

/// Render path taken when painting a layer in the editor viewport.
enum DebugRenderPath {
  vector,
  documentRaster,
  screenCache,
  tiles,
}

/// Immutable snapshot of editor rendering diagnostics (debug builds only).
@immutable
class DebugRenderSnapshot {
  const DebugRenderSnapshot({
    required this.layers,
    required this.visibleLayers,
    required this.strokes,
    required this.rasterItems,
    required this.visibleStrokes,
    required this.visiblePoints,
    required this.activeStrokePoints,
    required this.lastActiveStrokeMs,
    required this.documentCacheBytes,
    required this.screenCacheBytes,
    required this.tileCacheBytes,
    required this.tileCount,
    required this.cacheHits,
    required this.cacheMisses,
    required this.lastBakeMs,
    required this.bakeCount,
    required this.lastRebuildMs,
    required this.rebuildCount,
    required this.lastSnapshotBuildMs,
    required this.snapshotBuildCount,
    required this.zoom,
    required this.dpr,
    required this.rotationDeg,
    required this.renderPath,
  });

  final int layers;
  final int visibleLayers;
  final int strokes;
  final int rasterItems;
  final int visibleStrokes;
  final int visiblePoints;
  final int activeStrokePoints;
  final double lastActiveStrokeMs;
  final int documentCacheBytes;
  final int screenCacheBytes;
  final int tileCacheBytes;
  final int tileCount;
  final int cacheHits;
  final int cacheMisses;
  final double lastBakeMs;
  final int bakeCount;
  final double lastRebuildMs;
  final int rebuildCount;
  final double lastSnapshotBuildMs;
  final int snapshotBuildCount;
  final double zoom;
  final double dpr;
  final double rotationDeg;
  final String renderPath;

  int get totalCacheBytes =>
      documentCacheBytes + screenCacheBytes + tileCacheBytes;

  String formatSummary({
    int? fps,
    int? jankCount,
    double? buildAvgMs,
    double? buildP95Ms,
    double? buildMaxMs,
    double? rasterAvgMs,
    double? rasterP95Ms,
    double? rasterMaxMs,
  }) {
    final totalMb = totalCacheBytes / (1024 * 1024);
    final docMb = documentCacheBytes / (1024 * 1024);
    final scrMb = screenCacheBytes / (1024 * 1024);
    final tileMb = tileCacheBytes / (1024 * 1024);
    final buf = StringBuffer('[DebugPerf] ');
    if (fps != null) {
      buf.write('fps=$fps jank=${jankCount ?? 0} ');
    }
    if (buildAvgMs != null) {
      buf.write(
        'build(avg/p95/max)=${buildAvgMs.toStringAsFixed(1)}/'
        '${(buildP95Ms ?? 0).toStringAsFixed(1)}/'
        '${(buildMaxMs ?? 0).toStringAsFixed(1)}ms ',
      );
    }
    if (rasterAvgMs != null) {
      buf.write(
        'raster(avg/p95/max)=${rasterAvgMs.toStringAsFixed(1)}/'
        '${(rasterP95Ms ?? 0).toStringAsFixed(1)}/'
        '${(rasterMaxMs ?? 0).toStringAsFixed(1)}ms ',
      );
    }
    buf.write(
      'doc=${layers}L(${visibleLayers}vis)/${strokes}str/${rasterItems}img '
      'vis=${visibleStrokes}str/${visiblePoints}pts '
      'active=${activeStrokePoints}pts(${lastActiveStrokeMs.toStringAsFixed(2)}ms) '
      'cache=${totalMb.toStringAsFixed(1)}MB(doc:${docMb.toStringAsFixed(1)},scr:${scrMb.toStringAsFixed(1)},tile:${tileMb.toStringAsFixed(1)}/$tileCount) '
      'hit/miss=$cacheHits/$cacheMisses '
      'bake=${lastBakeMs.toStringAsFixed(2)}ms(x$bakeCount) '
      'rebuild=${lastRebuildMs.toStringAsFixed(2)}ms(x$rebuildCount) '
      'snap=${lastSnapshotBuildMs.toStringAsFixed(2)}ms(x$snapshotBuildCount) '
      'zoom=${zoom.toStringAsFixed(2)}x dpr=${dpr.toStringAsFixed(1)} '
      'rot=${rotationDeg.toStringAsFixed(1)}deg path=$renderPath',
    );
    return buf.toString();
  }
}

/// Mutable debug-only performance counters attached to `DrawingController`.
class DebugRenderTracker {
  int cacheHits = 0;
  int cacheMisses = 0;

  double lastBakeMs = 0;
  int bakeCount = 0;

  double lastRebuildMs = 0;
  int rebuildCount = 0;

  double lastSnapshotBuildMs = 0;
  int snapshotBuildCount = 0;

  double lastActiveStrokeMs = 0;
  int activeStrokePoints = 0;

  int _vectorDraws = 0;
  int _rasterDraws = 0;
  int _screenDraws = 0;
  int _tileDraws = 0;
  String _lastRenderPath = 'idle';

  void beginFrame() {
    if (_vectorDraws + _rasterDraws + _screenDraws + _tileDraws > 0) {
      _lastRenderPath = _summarizePaths();
    }
    _vectorDraws = 0;
    _rasterDraws = 0;
    _screenDraws = 0;
    _tileDraws = 0;
  }

  void recordLayerPath(DebugRenderPath path, {required bool cacheHit}) {
    if (cacheHit) {
      cacheHits++;
    } else {
      cacheMisses++;
    }
    switch (path) {
      case DebugRenderPath.vector:
        _vectorDraws++;
      case DebugRenderPath.documentRaster:
        _rasterDraws++;
      case DebugRenderPath.screenCache:
        _screenDraws++;
      case DebugRenderPath.tiles:
        _tileDraws++;
    }
    _lastRenderPath = _summarizePaths();
  }

  void recordBake(double ms) {
    lastBakeMs = ms;
    bakeCount++;
  }

  void recordRebuild(double ms) {
    lastRebuildMs = ms;
    rebuildCount++;
  }

  void recordSnapshotBuild(double ms) {
    lastSnapshotBuildMs = ms;
    snapshotBuildCount++;
  }

  void recordActiveStroke(double ms, int points) {
    lastActiveStrokeMs = ms;
    activeStrokePoints = points;
  }

  void clearActiveStroke() {
    lastActiveStrokeMs = 0;
    activeStrokePoints = 0;
  }

  String get renderPath => _lastRenderPath;

  String _summarizePaths() {
    final parts = <String>[];
    if (_tileDraws > 0) parts.add('tiles($_tileDraws)');
    if (_screenDraws > 0) parts.add('screen($_screenDraws)');
    if (_rasterDraws > 0) parts.add('raster($_rasterDraws)');
    if (_vectorDraws > 0) parts.add('vector($_vectorDraws)');
    return parts.isEmpty ? 'idle' : parts.join('+');
  }

  void reset() {
    cacheHits = 0;
    cacheMisses = 0;
    lastBakeMs = 0;
    bakeCount = 0;
    lastRebuildMs = 0;
    rebuildCount = 0;
    lastSnapshotBuildMs = 0;
    snapshotBuildCount = 0;
    lastActiveStrokeMs = 0;
    activeStrokePoints = 0;
    _vectorDraws = 0;
    _rasterDraws = 0;
    _screenDraws = 0;
    _tileDraws = 0;
    _lastRenderPath = 'idle';
  }
}
