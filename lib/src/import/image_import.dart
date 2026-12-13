import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Refuse to decode anything larger: it would not fit in memory. A mobile
/// browser tab has far less of it than an app.
int get _maxSourcePixels =>
    kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android)
    ? 50000000
    : 100000000;

class ImageTooLargeException extends FormatException {
  const ImageTooLargeException() : super('Image is too large');
}

enum ImageFormat { png, jpeg, webp, bmp }

class ImageImportRequest {
  const ImageImportRequest(
    this.bytes, {
    required this.maxSide,
    required this.maxPixels,
    this.allowBmp = false,
  });

  final Uint8List bytes;
  final int maxSide;
  final int maxPixels;

  /// BMP is what the Windows clipboard hands over.
  final bool allowBmp;
}

/// An image ready to be stored. [bytes] carry no metadata, so the original
/// EXIF orientation is expressed as a mirror followed by [quarterTurns].
class PreparedImage {
  const PreparedImage({
    required this.bytes,
    required this.width,
    required this.height,
    this.quarterTurns = 0,
    this.mirrored = false,
    this.downscaled = false,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final int quarterTurns;
  final bool mirrored;
  final bool downscaled;
}

ImageFormat? sniffImageFormat(Uint8List b) {
  bool at(int offset, List<int> magic) {
    if (b.length < offset + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (b[offset + i] != magic[i]) return false;
    }
    return true;
  }

  if (at(0, const [0x89, 0x50, 0x4E, 0x47])) return ImageFormat.png;
  if (at(0, const [0xFF, 0xD8, 0xFF])) return ImageFormat.jpeg;
  if (at(0, 'RIFF'.codeUnits) && at(8, 'WEBP'.codeUnits)) {
    return ImageFormat.webp;
  }
  if (at(0, 'BM'.codeUnits)) return ImageFormat.bmp;
  return null;
}

/// Validates, strips metadata and downscales. Heavy: run it off the UI thread.
/// Images that fit keep their original compressed data.
PreparedImage prepareImage(ImageImportRequest request) {
  final source = request.bytes;
  final format = sniffImageFormat(source);
  if (format == null || (format == ImageFormat.bmp && !request.allowBmp)) {
    throw const FormatException('Unsupported image format');
  }
  final decoder = img.findDecoderForData(source);
  final info = decoder?.startDecode(source);
  if (decoder == null || info == null || info.width < 1 || info.height < 1) {
    throw const FormatException('Unreadable image');
  }
  final pixels = info.width * info.height;
  if (pixels > _maxSourcePixels) {
    throw const ImageTooLargeException();
  }
  final scale = [
    1.0,
    request.maxSide / math.max(info.width, info.height),
    math.sqrt(request.maxPixels / pixels),
  ].reduce(math.min);

  if (scale >= 1 && format != ImageFormat.bmp) {
    final (bytes, orientation) = _stripMetadata(source, format);
    final (turns, mirrored) = _orientationTransform(orientation);
    return PreparedImage(
      bytes: bytes,
      width: info.width,
      height: info.height,
      quarterTurns: turns,
      mirrored: mirrored,
    );
  }

  var image = decoder.decode(source, frame: 0);
  if (image == null) throw const FormatException('Unreadable image');
  if (image.hasPalette || image.format != img.Format.uint8) {
    image = image.convert(
      format: img.Format.uint8,
      numChannels: image.numChannels < 3 ? 4 : image.numChannels,
    );
  }
  // The JPEG decoder already applies the orientation; others need baking.
  if (format != ImageFormat.jpeg) {
    final (_, orientation) = _stripMetadata(source, format);
    if (orientation != 1) {
      image.exif.imageIfd.orientation = orientation;
      image = img.bakeOrientation(image);
    }
  }
  if (scale < 1) {
    image = img.copyResize(
      image,
      width: math.max(1, (image.width * scale).floor()),
      height: math.max(1, (image.height * scale).floor()),
      interpolation: img.Interpolation.average,
    );
  }
  image.exif = img.ExifData();
  image.textData = null;
  return PreparedImage(
    bytes: format == ImageFormat.jpeg
        ? img.encodeJpg(image, quality: 92)
        : img.encodePng(image),
    width: image.width,
    height: image.height,
    downscaled: scale < 1,
  );
}

/// EXIF orientation 1..8 as (clockwise quarter turns, mirrored first).
(int, bool) _orientationTransform(int orientation) {
  return switch (orientation) {
    2 => (0, true),
    3 => (2, false),
    4 => (2, true),
    5 => (3, true),
    6 => (1, false),
    7 => (1, true),
    8 => (3, false),
    _ => (0, false),
  };
}

/// Removes EXIF (including GPS), XMP, IPTC and comments without re-encoding,
/// and reports the orientation that was stored there.
(Uint8List, int) _stripMetadata(Uint8List source, ImageFormat format) {
  return switch (format) {
    ImageFormat.jpeg => _stripJpeg(source),
    ImageFormat.png => _stripPng(source),
    ImageFormat.webp => _stripWebp(source),
    ImageFormat.bmp => (source, 1),
  };
}

int _orientationOf(Uint8List tiff) {
  try {
    final exif = img.ExifData()..read(img.InputBuffer(tiff));
    return exif.imageIfd.orientation ?? 1;
  } catch (_) {
    return 1; // Damaged EXIF is dropped anyway.
  }
}

(Uint8List, int) _stripJpeg(Uint8List b) {
  final orientation = img.decodeJpgExif(b)?.imageIfd.orientation ?? 1;
  final out = BytesBuilder()..add(Uint8List.sublistView(b, 0, 2));
  var i = 2;
  while (i + 1 < b.length) {
    if (b[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = b[i + 1];
    if (marker == 0xFF) {
      i++;
      continue;
    }
    if (marker == 0xD9) break; // End: trailing data may hold more metadata.
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      out.add(Uint8List.sublistView(b, i, i + 2));
      i += 2;
      continue;
    }
    if (i + 3 >= b.length) break;
    var end = math.min(b.length, i + 2 + ((b[i + 2] << 8) | b[i + 3]));
    if (marker == 0xDA) {
      // Entropy data runs to the next real marker.
      while (end + 1 < b.length &&
          !(b[end] == 0xFF &&
              b[end + 1] != 0x00 &&
              b[end + 1] != 0xFF &&
              !(b[end + 1] >= 0xD0 && b[end + 1] <= 0xD7))) {
        end++;
      }
      if (end + 1 >= b.length) end = b.length;
    }
    // APP1 = EXIF/XMP, APP13 = IPTC, COM = comment.
    if (marker != 0xE1 && marker != 0xED && marker != 0xFE) {
      out.add(Uint8List.sublistView(b, i, end));
    }
    i = end;
  }
  out.add(const [0xFF, 0xD9]);
  return (out.takeBytes(), orientation);
}

(Uint8List, int) _stripPng(Uint8List b) {
  const metadata = {'eXIf', 'tEXt', 'zTXt', 'iTXt', 'tIME'};
  final data = ByteData.sublistView(b);
  final out = BytesBuilder()..add(Uint8List.sublistView(b, 0, 8));
  var orientation = 1;
  var i = 8;
  while (i + 12 <= b.length) {
    final end = i + 12 + data.getUint32(i);
    if (end > b.length) break;
    final name = String.fromCharCodes(b, i + 4, i + 8);
    if (name == 'eXIf') {
      orientation = _orientationOf(Uint8List.sublistView(b, i + 8, end - 4));
    }
    if (!metadata.contains(name)) out.add(Uint8List.sublistView(b, i, end));
    i = end;
    if (name == 'IEND') break;
  }
  return (out.takeBytes(), orientation);
}

(Uint8List, int) _stripWebp(Uint8List b) {
  final data = ByteData.sublistView(b);
  final out = BytesBuilder()..add(Uint8List.sublistView(b, 0, 12));
  var orientation = 1;
  var i = 12;
  while (i + 8 <= b.length) {
    final size = data.getUint32(i + 4, Endian.little);
    final end = math.min(b.length, i + 8 + size + (size & 1));
    final name = String.fromCharCodes(b, i, i + 4);
    if (name == 'EXIF') {
      var start = i + 8;
      if (size > 6 && String.fromCharCodes(b, start, start + 4) == 'Exif') {
        start += 6;
      }
      orientation = _orientationOf(Uint8List.sublistView(b, start, end));
    } else if (name != 'XMP ') {
      final chunk = Uint8List.fromList(Uint8List.sublistView(b, i, end));
      if (name == 'VP8X' && chunk.length > 8) chunk[8] &= ~0x0C;
      out.add(chunk);
    }
    i = end;
  }
  final result = out.takeBytes();
  ByteData.sublistView(result).setUint32(4, result.length - 8, Endian.little);
  return (result, orientation);
}
