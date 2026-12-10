import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

import '../models/document.dart';
import '../models/raster.dart';

/// Cloud file format: gzip(utf8(project JSON)). The JSON is the same compact
/// document the local store writes, so old/new readers share one parser.
/// Images are not inside: each is a separate cloud file named by its hash.
abstract final class ProjectCodec {
  static Uint8List _encodeSync(Map<String, dynamic> json) {
    final bytes = utf8.encode(jsonEncode(json));
    return Uint8List.fromList(GZipEncoder().encode(bytes));
  }

  static Map<String, dynamic> _decodeSync(Uint8List bytes) {
    final raw = GZipDecoder().decodeBytes(bytes);
    final decoded = jsonDecode(utf8.decode(raw));
    if (decoded is! Map) throw const FormatException('Not a project file');
    return Map<String, dynamic>.from(decoded);
  }

  /// Compresses off the UI thread when the project is large.
  static Future<Uint8List> encode(SketchDocument doc) async {
    final json = doc.toJson();
    final big = _pointCount(doc) > 2000;
    if (big && !kIsWeb) return compute(_encodeSync, json);
    return _encodeSync(json);
  }

  static Future<SketchDocument> decode(
    Uint8List bytes, {
    String fallbackName = 'Imported project',
    String defaultLayerName = 'Layer 1',
    RasterAsset Function(String hash)? resolveAsset,
  }) async {
    final json = bytes.length > 64 * 1024 && !kIsWeb
        ? await compute(_decodeSync, bytes)
        : _decodeSync(bytes);
    return SketchDocument.fromJson(
      json,
      fallbackName: fallbackName,
      defaultLayerName: defaultLayerName,
      resolveAsset: resolveAsset,
    );
  }

  static int _pointCount(SketchDocument doc) {
    var n = 0;
    for (final layer in doc.layers) {
      for (final s in layer.strokes) {
        n += s.points.length;
      }
    }
    return n;
  }

  /// Tiny placeholder body for tombstones.
  static Uint8List tombstoneBytes() =>
      Uint8List.fromList(GZipEncoder().encode(utf8.encode('{}')));
}
