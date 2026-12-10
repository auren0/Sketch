import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../models/raster.dart';

/// Bounded LRU cache of decoded raster images. Painting is synchronous, so
/// images are decoded with [load] first; listeners repaint when it finishes.
class RasterImageCache extends ChangeNotifier {
  RasterImageCache({required this.maxPixels, this.maxSide});

  /// Full resolution, used by the editor and export.
  static final RasterImageCache main = RasterImageCache(
    maxPixels: rasterPixelBudget,
  );

  /// Small copies for the project library.
  static final RasterImageCache thumbnails = RasterImageCache(
    maxPixels: 8000000,
    maxSide: 384,
  );

  final int maxPixels;
  final int? maxSide;

  /// Insertion order is the LRU order.
  final Map<String, ui.Image> _images = {};
  final Set<String> _failed = {};
  final Map<String, Future<void>> _pending = {};

  ui.Image? operator [](String hash) {
    final image = _images.remove(hash);
    if (image != null) _images[hash] = image;
    return image;
  }

  /// The asset could not be read or decoded.
  bool hasFailed(String hash) => _failed.contains(hash);

  bool isSettled(String hash) =>
      _images.containsKey(hash) || _failed.contains(hash);

  @visibleForTesting
  int get cachedPixels =>
      _images.values.fold(0, (sum, i) => sum + i.width * i.height);

  /// Decodes the missing images of [items]. A document larger than the budget
  /// (made on a desktop, opened on a phone) is decoded at reduced resolution.
  Future<void> load(Iterable<RasterItem> items) async {
    final wanted = {for (final item in items) item.asset.hash: item};
    if (wanted.isEmpty) return;
    final total = wanted.values.fold(0, (sum, i) => sum + i.pixelCount);
    final shrink = total > maxPixels ? math.sqrt(maxPixels / total) : 1.0;

    await Future.wait([
      for (final item in wanted.values)
        if (!_images.containsKey(item.asset.hash))
          _pending[item.asset.hash] ??= _decode(item, shrink).whenComplete(() {
            // A block body: returning the removed future would await itself.
            _pending.remove(item.asset.hash);
          }),
    ]);
    _evict(wanted.keys.toSet());
  }

  Future<void> _decode(RasterItem item, double shrink) async {
    final hash = item.asset.hash;
    try {
      final bytes = await item.asset.read();
      if (bytes == null) throw StateError('Image $hash is missing');
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      // The real size decides, not the declared one: a file cannot make the
      // decoder allocate more than the item claims.
      var scale = math.min(
        shrink,
        shrink *
            math.sqrt(item.pixelCount / (descriptor.width * descriptor.height)),
      );
      final side = maxSide;
      if (side != null) {
        scale = math.min(
          scale,
          side / math.max(descriptor.width, descriptor.height),
        );
      }
      final codec = await descriptor.instantiateCodec(
        targetWidth: scale < 1
            ? math.max(1, (descriptor.width * scale).floor())
            : null,
        targetHeight: scale < 1
            ? math.max(1, (descriptor.height * scale).floor())
            : null,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
      _images[hash] = frame.image;
      _failed.remove(hash);
    } catch (error) {
      debugPrint('Could not decode image $hash: $error');
      _failed.add(hash);
    }
    notifyListeners();
  }

  void _evict(Set<String> keep) {
    var pixels = cachedPixels;
    for (final hash in _images.keys.toList()) {
      if (pixels <= maxPixels) break;
      if (keep.contains(hash)) continue;
      // Recorded pictures keep their own reference to the texture.
      final image = _images.remove(hash)!;
      pixels -= image.width * image.height;
      image.dispose();
    }
  }

  void forgetFailures() => _failed.clear();

  void clear() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _failed.clear();
  }
}
