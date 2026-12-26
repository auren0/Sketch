import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image/image.dart' as img;

import '../models/document.dart';
import '../models/raster.dart';
import '../rendering/document_renderer.dart';
import '../rendering/raster_images.dart';

class ExportException implements Exception {
  ExportException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Renders documents to shareable files. PNG keeps alpha; JPEG always
/// flattens onto a background because the format has no alpha channel.
abstract final class DocumentExporter {
  /// Rendering above this dimension is downscaled to keep memory bounded on
  /// phones and in `toImage`. The editor still preserves the full vector
  /// document, so the project itself is never lossy.
  static const int maxExportDimension = 4096;

  static Future<Uint8List> encodePng(
    SketchDocument document, {
    bool includeBackground = true,
  }) async {
    await _requireImages(document);
    final ratio = _exportRatio(document);
    final image = await DocumentRenderer.renderToImage(
      document,
      includeBackground: includeBackground,
      pixelRatio: ratio,
    );
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) {
        throw ExportException('The renderer could not encode a PNG.');
      }
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  static Future<Uint8List> encodeJpeg(
    SketchDocument document, {
    int quality = 90,
  }) async {
    await _requireImages(document);
    final ratio = _exportRatio(document);
    final background = document.background.transparent
        ? const ui.Color(0xFFFFFFFF)
        : document.background.color;
    final image = await DocumentRenderer.renderToImage(
      document,
      includeBackground: true,
      backgroundColor: background,
      pixelRatio: ratio,
    );

    try {
      final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (raw == null) {
        throw ExportException('The renderer could not read the JPEG pixels.');
      }
      final rgba = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
      final normalizedQuality = quality.clamp(1, 100).toInt();
      if (kIsWeb) {
        return _encodeJpeg(rgba, image.width, image.height, normalizedQuality);
      }
      return await _encodeJpegInIsolate(
        rgba,
        image.width,
        image.height,
        normalizedQuality,
      );
    } finally {
      image.dispose();
    }
  }

  /// A self-contained `.sketch` file, images included.
  static Future<Uint8List> encodeProject(SketchDocument document) async {
    final json = await document.toPortableJson();
    return utf8.encode(const JsonEncoder.withIndent('  ').convert(json));
  }

  /// A picture with a hole in it must not be exported as if it were complete.
  static Future<void> _requireImages(SketchDocument document) async {
    final items = [
      for (final layer in document.layers)
        if (document.isShown(layer)) ...layer.items.whereType<RasterItem>(),
    ];
    await RasterImageCache.main.load(items);
    if (items.any((i) => RasterImageCache.main.hasFailed(i.asset.hash))) {
      throw ExportException('An image of this project is missing.');
    }
  }

  static String safeFileName(String name) {
    final trimmed = name.trim().isEmpty ? 'Sketch' : name.trim();
    final safe = trimmed.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return safe.length > 80 ? safe.substring(0, 80) : safe;
  }

  static double _exportRatio(SketchDocument document) {
    final largest = math.max(document.width, document.height);
    if (largest <= maxExportDimension) return 1;
    return maxExportDimension / largest;
  }
}

Future<Uint8List> _encodeJpegInIsolate(
  Uint8List rgba,
  int width,
  int height,
  int quality,
) {
  final transferable = TransferableTypedData.fromList([rgba]);
  return Isolate.run(() {
    final bytes = transferable.materialize().asUint8List();
    return _encodeJpeg(bytes, width, height, quality);
  });
}

Uint8List _encodeJpeg(Uint8List rgba, int width, int height, int quality) {
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return img.encodeJpg(image, quality: quality);
}
