import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Input of a bucket fill. [pixels] and [above] are premultiplied RGBA.
class FloodFillRequest {
  const FloodFillRequest({
    required this.pixels,
    required this.width,
    required this.height,
    required this.seedX,
    required this.seedY,
    required this.tolerance,
    this.gap = 0,
    this.behind = false,
    this.above,
    this.onto,
  });

  final Uint8List pixels;
  final int width;
  final int height;
  final int seedX;
  final int seedY;

  /// Largest channel difference (0..255) still treated as the same colour.
  final int tolerance;

  /// Openings up to twice this many pixels do not leak.
  final int gap;

  /// The fill will be painted under the layer content.
  final bool behind;

  /// Content painted over the fill, when it differs from [pixels].
  final Uint8List? above;

  /// With alpha lock, the layer's content: a fill missing it does nothing.
  final Uint8List? onto;
}

/// Coverage of the filled area, cropped to its bounding box.
class FillMask {
  const FillMask({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
    required this.alpha,
  });

  final int left;
  final int top;
  final int width;
  final int height;
  final Uint8List alpha;
}

/// How far the fill reaches into the anti-aliased edge around it.
const int _edge = 2;

FillMask? floodFill(FloodFillRequest r) {
  final w = r.width;
  final h = r.height;
  final n = w * h;
  if (r.seedX < 0 || r.seedY < 0 || r.seedX >= w || r.seedY >= h) return null;
  final seed = r.seedY * w + r.seedX;
  final px = r.pixels;
  final s0 = px[seed * 4];
  final s1 = px[seed * 4 + 1];
  final s2 = px[seed * 4 + 2];
  final s3 = px[seed * 4 + 3];

  int diff(int i) {
    final o = i * 4;
    var d = (px[o] - s0).abs();
    var c = (px[o + 1] - s1).abs();
    if (c > d) d = c;
    c = (px[o + 2] - s2).abs();
    if (c > d) d = c;
    c = (px[o + 3] - s3).abs();
    return c > d ? c : d;
  }

  final match = Uint8List(n);
  for (var i = 0; i < n; i++) {
    if (diff(i) <= r.tolerance) match[i] = 1;
  }

  var gap = r.gap;
  var open = match;
  if (gap > 0) {
    open = _shrink(match, w, h, gap);
    // Clicking right next to a line: fill without gap closing.
    if (open[seed] == 0) {
      open = match;
      gap = 0;
    }
  }

  // Scanline fill. region: 0 empty, 255 filled.
  final region = Uint8List(n);
  final stack = <int>[seed];
  while (stack.isNotEmpty) {
    final at = stack.removeLast();
    if (region[at] != 0) continue;
    final row = at - at % w;
    var left = at;
    while (left > row && open[left - 1] == 1 && region[left - 1] == 0) {
      left--;
    }
    var right = at;
    while (right < row + w - 1 &&
        open[right + 1] == 1 &&
        region[right + 1] == 0) {
      right++;
    }
    region.fillRange(left, right + 1, 255);
    for (final offset in [-w, w]) {
      var inRun = false;
      for (var i = left + offset; i <= right + offset; i++) {
        if (i < 0 || i >= n) break;
        final wanted = open[i] == 1 && region[i] == 0;
        if (wanted && !inRun) stack.add(i);
        inRun = wanted;
      }
    }
  }

  /// Visits the 4- or 8-neighbours of [i] inside the image.
  void neighbours(int i, bool diagonal, void Function(int) visit) {
    final x = i % w;
    final y = i ~/ w;
    for (var dy = -1; dy <= 1; dy++) {
      if (y + dy < 0 || y + dy >= h) continue;
      for (var dx = -1; dx <= 1; dx++) {
        if ((dx == 0 && dy == 0) || (!diagonal && dx != 0 && dy != 0)) {
          continue;
        }
        if (x + dx < 0 || x + dx >= w) continue;
        visit(i + dy * w + dx);
      }
    }
  }

  List<int> boundary() {
    final result = <int>[];
    for (var i = 0; i < n; i++) {
      if (region[i] == 0) continue;
      var edge = false;
      neighbours(i, true, (j) => edge = edge || region[j] == 0);
      if (edge) result.add(i);
    }
    return result;
  }

  // Give back the margin lost to gap closing, without crossing any line.
  if (gap > 0) {
    var front = boundary();
    for (var step = 0; step < gap; step++) {
      final next = <int>[];
      for (final i in front) {
        neighbours(i, false, (j) {
          if (region[j] == 0 && match[j] == 1) {
            region[j] = 255;
            next.add(j);
          }
        });
      }
      front = next;
    }
  }

  // With alpha lock only painted pixels change. Judged before the soft edge,
  // which would always reach the lines around an empty area.
  final onto = r.onto;
  if (onto != null && onto[seed * 4 + 3] == 0) {
    var painted = false;
    for (var i = 0; i < n && !painted; i++) {
      painted = region[i] != 0 && onto[i * 4 + 3] > r.tolerance;
    }
    if (!painted) return null;
  }

  // Cover the anti-aliased fringe of the surrounding lines.
  final above = r.above ?? px;
  var front = boundary();
  final ring = <int, int>{};
  for (var step = 0; step < _edge; step++) {
    final next = <int>[];
    for (final i in front) {
      neighbours(i, true, (j) {
        if (region[j] != 0 || match[j] == 1 || ring.containsKey(j)) return;
        var coverage = 255;
        // Under a line on top, full coverage hides every seam. Otherwise
        // fade out as the pixel gets closer to the line's own colour.
        if (!r.behind || above[j * 4 + 3] == 0) {
          var peak = diff(j);
          final x = j % w;
          final y = j ~/ w;
          for (var v = math.max(0, y - 2); v <= math.min(h - 1, y + 2); v++) {
            for (var u = math.max(0, x - 2); u <= math.min(w - 1, x + 2); u++) {
              peak = math.max(peak, diff(v * w + u));
            }
          }
          coverage = peak <= r.tolerance
              ? 255
              : (255 * (peak - diff(j)) / (peak - r.tolerance)).round().clamp(
                  0,
                  255,
                );
        }
        ring[j] = coverage;
        next.add(j);
      });
    }
    front = next;
  }
  for (final entry in ring.entries) {
    region[entry.key] = entry.value;
  }

  var left = w, top = h, right = -1, bottom = -1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (region[y * w + x] == 0) continue;
      if (x < left) left = x;
      if (x > right) right = x;
      if (y < top) top = y;
      bottom = y;
    }
  }
  if (right < 0) return null;
  final width = right - left + 1;
  final height = bottom - top + 1;
  final alpha = Uint8List(width * height);
  for (var y = 0; y < height; y++) {
    alpha.setRange(y * width, (y + 1) * width, region, (y + top) * w + left);
  }
  return FillMask(
    left: left,
    top: top,
    width: width,
    height: height,
    alpha: alpha,
  );
}

/// Keeps pixels with no non-matching pixel within [radius] (square window).
Uint8List _shrink(Uint8List match, int w, int h, int radius) {
  Uint8List pass(Uint8List src, int lines, int length, int step, int stride) {
    final out = Uint8List.fromList(src);
    for (var line = 0; line < lines; line++) {
      for (final direction in const [1, -1]) {
        var since = radius + 1;
        for (var k = 0; k < length; k++) {
          final i = line * stride + (direction > 0 ? k : length - 1 - k) * step;
          since = src[i] == 0 ? 0 : since + 1;
          if (since <= radius) out[i] = 0;
        }
      }
    }
    return out;
  }

  return pass(pass(match, h, w, 1, w), w, h, w, 1);
}

/// A finished fill: a PNG of one colour shaped by the mask, and where it goes.
class FillImage {
  const FillImage(this.png, this.left, this.top, this.width, this.height);

  final Uint8List png;
  final int left;
  final int top;
  final int width;
  final int height;
}

/// Heavy: run it off the UI thread. [rgb] is 0xRRGGBB.
FillImage? computeFillImage((FloodFillRequest, int) args) {
  final (request, rgb) = args;
  final mask = floodFill(request);
  if (mask == null) return null;
  final rgba = Uint8List(mask.width * mask.height * 4);
  for (var i = 0; i < mask.alpha.length; i++) {
    final alpha = mask.alpha[i];
    if (alpha == 0) continue;
    rgba[i * 4] = (rgb >> 16) & 0xFF;
    rgba[i * 4 + 1] = (rgb >> 8) & 0xFF;
    rgba[i * 4 + 2] = rgb & 0xFF;
    rgba[i * 4 + 3] = alpha;
  }
  final png = img.encodePng(
    img.Image.fromBytes(
      width: mask.width,
      height: mask.height,
      bytes: rgba.buffer,
      numChannels: 4,
    ),
  );
  return FillImage(png, mask.left, mask.top, mask.width, mask.height);
}
