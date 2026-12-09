import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'stroke.dart';

/// Compact stroke point encoding used by project format v3.
///
/// Positions are stored as fixed-point 1/[positionScale] px, pressure and tilt
/// as 1/[unitScale] (error < 0.004 px and < 0.0001), then delta + zigzag varint
/// coded per channel and base64 wrapped so the file stays plain JSON.
abstract final class PointCodec {
  static const double positionScale = 128;
  static const double unitScale = 8192;

  static const int _flagConstPressure = 1;
  static const int _flagConstTilt = 2;

  static String encode(List<StrokePoint> points) {
    final out = BytesBuilder(copy: false);
    final count = points.length;
    _writeVarint(out, count);
    if (count == 0) return base64Encode(out.takeBytes());

    final p0 = points.first.pressure;
    final t0 = points.first.tilt;
    final constPressure = points.every((p) => p.pressure == p0);
    final constTilt = points.every((p) => p.tilt == t0);
    out.addByte(
      (constPressure ? _flagConstPressure : 0) |
          (constTilt ? _flagConstTilt : 0),
    );

    if (constPressure) _writeVarint(out, _quantUnit(p0));
    if (constTilt) _writeVarint(out, _quantUnit(t0));

    var px = 0, py = 0, pp = 0, pt = 0;
    for (final point in points) {
      final x = (point.position.dx * positionScale).round();
      final y = (point.position.dy * positionScale).round();
      _writeVarint(out, _zigzag(x - px));
      _writeVarint(out, _zigzag(y - py));
      px = x;
      py = y;
      if (!constPressure) {
        final p = _quantUnit(point.pressure);
        _writeVarint(out, _zigzag(p - pp));
        pp = p;
      }
      if (!constTilt) {
        final t = _quantUnit(point.tilt);
        _writeVarint(out, _zigzag(t - pt));
        pt = t;
      }
    }
    return base64Encode(out.takeBytes());
  }

  static List<StrokePoint> decode(String encoded) {
    final bytes = base64Decode(encoded);
    final reader = _Reader(bytes);
    final count = reader.varint();
    if (count == 0) return const [];
    if (count < 0 || count > bytes.length) {
      throw const FormatException('Invalid stroke point count');
    }
    final flags = reader.byte();
    final constPressure = flags & _flagConstPressure != 0;
    final constTilt = flags & _flagConstTilt != 0;
    final fixedPressure = constPressure ? reader.varint() / unitScale : 0.0;
    final fixedTilt = constTilt ? reader.varint() / unitScale : 0.0;

    final points = <StrokePoint>[];
    var x = 0, y = 0, p = 0, t = 0;
    for (var i = 0; i < count; i++) {
      x += _unzigzag(reader.varint());
      y += _unzigzag(reader.varint());
      if (!constPressure) p += _unzigzag(reader.varint());
      if (!constTilt) t += _unzigzag(reader.varint());
      points.add(
        StrokePoint(
          position: Offset(x / positionScale, y / positionScale),
          pressure: (constPressure ? fixedPressure : p / unitScale)
              .clamp(0.0, 1.0)
              .toDouble(),
          tilt: (constTilt ? fixedTilt : t / unitScale)
              .clamp(0.0, 1.5707963267948966)
              .toDouble(),
        ),
      );
    }
    return points;
  }

  static int _quantUnit(double value) => (value * unitScale).round();

  static int _zigzag(int n) => n >= 0 ? n * 2 : -n * 2 - 1;

  static int _unzigzag(int n) => n.isEven ? n ~/ 2 : -(n + 1) ~/ 2;

  static void _writeVarint(BytesBuilder out, int value) {
    var v = value;
    while (v >= 0x80) {
      out.addByte((v & 0x7f) | 0x80);
      v >>= 7;
    }
    out.addByte(v);
  }
}

class _Reader {
  _Reader(this._bytes);
  final Uint8List _bytes;
  int _pos = 0;

  int byte() {
    if (_pos >= _bytes.length) {
      throw const FormatException('Truncated stroke point data');
    }
    return _bytes[_pos++];
  }

  int varint() {
    var result = 0;
    var shift = 0;
    while (true) {
      final b = byte();
      result |= (b & 0x7f) << shift;
      if (b & 0x80 == 0) return result;
      shift += 7;
      if (shift > 56) throw const FormatException('Varint too long');
    }
  }
}
