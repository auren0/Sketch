import 'package:flutter/foundation.dart';

import '../platform/device_memory.dart';

/// How much rendering work and graphics memory the editor asks of a device.
///
/// CanvasKit (every browser) rasterizes the whole scene again on every frame, so
/// replaying vector layers there costs hundreds of milliseconds per frame on a
/// large drawing. With [cachedCompositing] static layers are composited from
/// rasters and vectors are only rasterized when a sharper image is needed.
@immutable
class RenderBudget {
  const RenderBudget._({
    required this.cachedCompositing,
    required this.maxScreenCacheBytes,
    required this.maxTileCacheBytes,
    required this.maxGeometryCacheBytes,
  });

  /// The budget for the device the app runs on.
  static final RenderBudget device = RenderBudget.select(
    memoryBytes: physicalMemoryBytes(),
  );

  /// [memoryBytes] is the memory of the device, if known. It only decides how
  /// much is kept for later; what is on screen is always kept.
  factory RenderBudget.select({
    bool web = kIsWeb,
    TargetPlatform? platform,
    int? memoryBytes,
  }) {
    final target = platform ?? defaultTargetPlatform;
    final mobile =
        target == TargetPlatform.android || target == TargetPlatform.iOS;
    final memoryMb = memoryBytes == null ? null : memoryBytes ~/ (1024 * 1024);
    final (tileMin, tileUsual, tileMax) = switch ((web, mobile)) {
      (true, true) => (32, 48, 96),
      (true, false) => (64, 96, 128),
      (false, true) => (32, 64, 192),
      (false, false) => (96, 192, 384),
    };
    final tileMb = memoryMb == null
        ? tileUsual
        : (memoryMb ~/ 64).clamp(tileMin, tileMax);
    // Browsers keep shapes in a heap of limited size, whatever the device has.
    final geometryMax = web || mobile ? 64 : 128;
    final geometryMb = memoryMb == null
        ? geometryMax ~/ 2
        : (memoryMb ~/ 128).clamp(16, geometryMax);
    return RenderBudget._(
      cachedCompositing: web,
      maxScreenCacheBytes: (mobile ? 96 : 256) * 1024 * 1024,
      maxTileCacheBytes: tileMb * 1024 * 1024,
      maxGeometryCacheBytes: geometryMb * 1024 * 1024,
    );
  }

  final bool cachedCompositing;

  /// Screen-sized snapshots / group composite buffers of all layers together.
  final int maxScreenCacheBytes;

  /// Screen-resolution 512x512 tile cache across all layers (LRU-bounded).
  final int maxTileCacheBytes;

  /// Paths of strokes, and as much again for their triangles.
  final int maxGeometryCacheBytes;

  /// A layer this large gets a document raster.
  int get minRasterStrokes => cachedCompositing ? 4 : 32;
  int get minRasterPoints => cachedCompositing ? 500 : 4000;

  /// Committed vector strokes a cached layer replays before they are baked in.
  int get maxPendingStrokes => cachedCompositing ? 6 : 64;
}
