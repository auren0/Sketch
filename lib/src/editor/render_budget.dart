import 'package:flutter/foundation.dart';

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
  });

  factory RenderBudget.select({
    bool web = kIsWeb,
    TargetPlatform? platform,
  }) {
    final target = platform ?? defaultTargetPlatform;
    final mobile =
        target == TargetPlatform.android || target == TargetPlatform.iOS;
    final tileMb = web ? (mobile ? 48 : 96) : (mobile ? 64 : 192);
    return RenderBudget._(
      cachedCompositing: web,
      maxScreenCacheBytes: (mobile ? 96 : 256) * 1024 * 1024,
      maxTileCacheBytes: tileMb * 1024 * 1024,
    );
  }

  final bool cachedCompositing;

  /// Screen-sized snapshots / group composite buffers of all layers together.
  final int maxScreenCacheBytes;

  /// Screen-resolution 512x512 tile cache across all layers (LRU-bounded).
  final int maxTileCacheBytes;

  /// A layer this large gets a document raster.
  int get minRasterStrokes => cachedCompositing ? 4 : 32;
  int get minRasterPoints => cachedCompositing ? 500 : 4000;

  /// Committed vector strokes a cached layer replays before they are baked in.
  int get maxPendingStrokes => cachedCompositing ? 6 : 64;
}
