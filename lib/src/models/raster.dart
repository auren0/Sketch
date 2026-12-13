import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'boxed_item.dart';
import 'stroke.dart';

/// Longest side of a stored raster image.
const int kMaxRasterSide = 4096;

/// Raster pixels one document may add on this platform.
int get rasterPixelBudget {
  final mobile =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  return mobile ? 24000000 : 48000000;
}

/// Immutable encoded image bytes, addressed by their SHA-256. Bytes are read
/// lazily so project lists and undo snapshots do not hold them in memory.
class RasterAsset {
  RasterAsset(this.hash, {this._bytes, this._loader});

  factory RasterAsset.fromBytes(Uint8List bytes) =>
      RasterAsset(hashOf(bytes), bytes: bytes);

  static final RegExp _hashPattern = RegExp(r'^[0-9a-f]{64}$');

  /// Hashes name files, so anything else read from a project is rejected.
  static bool isValidHash(String value) => _hashPattern.hasMatch(value);

  static String hashOf(Uint8List bytes) => sha256.convert(bytes).toString();

  final String hash;
  final Uint8List? _bytes;
  final Future<Uint8List?> Function()? _loader;

  /// Null when the image is not available on this device.
  Future<Uint8List?> read() async => _bytes ?? await _loader?.call();
}

/// An image placed in a layer, in the same ordered list as the strokes. Its
/// box is the unrotated rectangle of the image at [position].
class RasterItem extends BoxedItem {
  const RasterItem({
    required super.id,
    required this.asset,
    required this.width,
    required this.height,
    required this.position,
    super.scaleX,
    super.scaleY,
    super.rotation,
    this.behind = false,
    super.atop,
  });

  static const String type = 'image';

  final RasterAsset asset;

  /// Pixel size of the stored image.
  final int width;
  final int height;
  final Offset position;

  /// Painted underneath what the layer already contains (bucket fill under
  /// line art).
  final bool behind;

  int get pixelCount => width * height;

  /// [size] and [points] mean nothing for an image.
  @override
  RasterItem copyWith({
    String? id,
    double? size,
    List<StrokePoint>? points,
    bool? atop,
    RasterAsset? asset,
    Offset? position,
    double? scaleX,
    double? scaleY,
    double? rotation,
  }) {
    return RasterItem(
      id: id ?? this.id,
      asset: asset ?? this.asset,
      width: width,
      height: height,
      position: position ?? this.position,
      scaleX: scaleX ?? this.scaleX,
      scaleY: scaleY ?? this.scaleY,
      rotation: rotation ?? this.rotation,
      behind: behind,
      atop: atop ?? this.atop,
    );
  }

  @override
  Size get boxSize => Size(width.toDouble(), height.toDouble());

  @override
  Offset get center =>
      position + Offset(width * scaleX.abs() / 2, height * scaleY.abs() / 2);

  @override
  RasterItem placed({
    required Offset center,
    required double scaleX,
    required double scaleY,
    required double rotation,
  }) => copyWith(
    position:
        center - Offset(width * scaleX.abs() / 2, height * scaleY.abs() / 2),
    scaleX: scaleX,
    scaleY: scaleY,
    rotation: rotation,
  );

  @override
  Map<String, dynamic> toJson() {
    return {
      'type': type,
      'id': id,
      'asset': asset.hash,
      'w': width,
      'h': height,
      'x': position.dx,
      'y': position.dy,
      'sx': scaleX,
      'sy': scaleY,
      'r': rotation,
      if (behind) 'behind': true,
      if (atop) 'atop': true,
    };
  }

  factory RasterItem.fromJson(
    Map<String, dynamic> json,
    RasterAsset Function(String hash) resolve,
  ) {
    final hash = json['asset'];
    final width = json['w'];
    final height = json['h'];
    if (hash is! String ||
        !RasterAsset.isValidHash(hash) ||
        width is! int ||
        height is! int ||
        width < 1 ||
        height < 1 ||
        width > 16384 ||
        height > 16384) {
      throw const FormatException('Invalid image item');
    }
    double number(String key, double fallback) {
      final value = json[key];
      return value is num && value.isFinite ? value.toDouble() : fallback;
    }

    return RasterItem(
      id: json['id'] as String? ?? newStrokeId(),
      asset: resolve(hash),
      width: width,
      height: height,
      position: Offset(number('x', 0), number('y', 0)),
      scaleX: number('sx', 1),
      scaleY: number('sy', 1),
      rotation: number('r', 0),
      behind: json['behind'] == true,
      atop: json['atop'] == true,
    );
  }
}
