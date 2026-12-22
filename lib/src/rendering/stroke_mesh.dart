import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// Triangles of a stroke for one resolution.
///
/// The outline is that of a disc rolling along the points. Its edge is a ramp
/// one pixel wide, so it is smooth without any help from the renderer. Where a
/// stroke crosses itself the triangles overlap; they are opaque, which makes
/// that invisible, and translucent strokes are drawn into a group.
class StrokeMesh {
  StrokeMesh._(this._chunks, this.bytes);

  final List<Vertices> _chunks;

  /// Approximate memory used by the renderer.
  final int bytes;

  static final Paint _paint = Paint();

  void draw(Canvas canvas, [BlendMode blendMode = BlendMode.srcOver]) {
    final paint = blendMode == BlendMode.srcOver
        ? _paint
        : (Paint()..blendMode = blendMode);
    for (final chunk in _chunks) {
      // The colours are those of the vertices alone.
      canvas.drawVertices(chunk, BlendMode.dst, paint);
    }
  }

  void dispose() {
    for (final chunk in _chunks) {
      chunk.dispose();
    }
    _chunks.clear();
  }

  /// A stroke through [positions] (`x, y, ...`) with the given [radii].
  /// [pixelScale] is the number of pixels per unit.
  factory StrokeMesh.ribbon(
    Float64List positions,
    Float64List radii, {
    required Color color,
    required double pixelScale,
  }) {
    final builder = _Builder(color, pixelScale);
    _Ribbon(builder, positions, radii).build();
    return builder.finish();
  }

  /// Separate dots `x, y, radius, ...` that add up where they overlap.
  factory StrokeMesh.dots(
    Float32List dots, {
    required Color color,
    required double pixelScale,
  }) {
    final builder = _Builder(color, pixelScale);
    for (var i = 0; i < dots.length; i += 3) {
      builder.dot(dots[i], dots[i + 1], dots[i + 2]);
    }
    return builder.finish();
  }
}

/// Largest distance in pixels between an arc and its chords.
const double _kArcError = 0.03;

/// Largest shift in pixels of the outline when points are left out.
const double _kPointError = 0.02;

class _Builder {
  _Builder(Color color, this.pixelScale) : feather = 0.5 / pixelScale {
    final argb = color.toARGB32();
    _rgb = argb & 0x00FFFFFF;
    _alpha = argb >>> 24;
  }

  final double pixelScale;

  /// Half the width of the edge ramp.
  final double feather;
  late final int _rgb;
  late final int _alpha;

  static const int _maxVertices = 65000;

  Float32List _positions = Float32List(1024);
  Int32List _colors = Int32List(512);
  Uint16List _indices = Uint16List(2048);
  int _vertices = 0;
  int _indexCount = 0;
  final List<Vertices> _chunks = [];
  int _bytes = 0;

  /// Angle between the corners of an arc of [radius].
  double arcStep(double radius) {
    final pixels = math.max(0.5, radius * pixelScale);
    return math.min(math.pi / 4, 2 * math.acos(1 - _kArcError / pixels));
  }

  int _color(double opacity) => (_alpha * opacity).round() << 24 | _rgb;

  void _reserve(int vertices, int indices) {
    if ((_vertices + vertices) * 2 > _positions.length) {
      final size = math.max(_positions.length * 2, (_vertices + vertices) * 2);
      _positions = Float32List(size)..setAll(0, _positions);
      _colors = Int32List(size ~/ 2)..setAll(0, _colors);
    }
    if (_indexCount + indices > _indices.length) {
      _indices = Uint16List(
        math.max(_indices.length * 2, _indexCount + indices),
      )..setAll(0, _indices);
    }
  }

  void _vertex(double x, double y, int color) {
    _positions[_vertices * 2] = x;
    _positions[_vertices * 2 + 1] = y;
    _colors[_vertices++] = color;
  }

  void _triangle(int a, int b, int c) {
    _indices[_indexCount++] = a;
    _indices[_indexCount++] = b;
    _indices[_indexCount++] = c;
  }

  /// Vertices across the stroke.
  static const int _across = 5;

  /// Adds a cut across the stroke at [x], [y] and joins it to the one before.
  /// The two edges lie in the directions (lx, ly) and (rx, ry).
  void cut(
    double x,
    double y,
    double radius,
    double lx,
    double ly,
    double rx,
    double ry,
  ) {
    if (_vertices + _across > _maxVertices) {
      // Go on with a copy of the last cut in a new mesh.
      final from = _vertices - _across;
      final positions = _positions.sublist(from * 2, _vertices * 2);
      final colors = _colors.sublist(from, _vertices);
      _flush();
      _positions.setAll(0, positions);
      _colors.setAll(0, colors);
      _vertices = _across;
    }
    _reserve(_across, 24);
    final inner = math.max(0.0, radius - feather);
    final outer = radius + feather;
    // Lines thinner than a pixel get lighter instead.
    final opacity = radius >= feather ? 1.0 : 2 * radius / outer;
    final solid = _color(opacity);
    final clear = _rgb;
    final start = _vertices;
    _vertex(x + lx * outer, y + ly * outer, clear);
    _vertex(x + lx * inner, y + ly * inner, solid);
    _vertex(x, y, solid);
    _vertex(x + rx * inner, y + ry * inner, solid);
    _vertex(x + rx * outer, y + ry * outer, clear);
    if (start == 0) return;
    for (var i = start - _across; i < start - 1; i++) {
      _triangle(i, i + 1, i + _across);
      _triangle(i + 1, i + _across + 1, i + _across);
    }
  }

  void dot(double x, double y, double radius) {
    final corners = (2 * math.pi / arcStep(radius)).ceil().clamp(8, 40);
    if (_vertices + 2 * corners + 1 > _maxVertices) _flush();
    _reserve(2 * corners + 1, 9 * corners);
    final inner = math.max(0.0, radius - feather);
    final outer = radius + feather;
    // The volume of the ramped disc equals that of a sharp one.
    final area = radius * radius;
    final opacity = radius >= feather
        ? area / (area + feather * feather / 3)
        : 3 * area / (outer * outer);
    final solid = _color(opacity);
    final centre = _vertices;
    _vertex(x, y, solid);
    for (var i = 0; i < corners; i++) {
      final angle = 2 * math.pi * i / corners;
      final dx = math.cos(angle);
      final dy = math.sin(angle);
      _vertex(x + dx * inner, y + dy * inner, solid);
      _vertex(x + dx * outer, y + dy * outer, _rgb);
      final own = centre + 1 + 2 * i;
      final next = centre + 1 + 2 * ((i + 1) % corners);
      _triangle(centre, own, next);
      _triangle(own, own + 1, next);
      _triangle(own + 1, next + 1, next);
    }
  }

  void _flush() {
    if (_indexCount > 0) {
      _chunks.add(
        Vertices.raw(
          VertexMode.triangles,
          Float32List.sublistView(_positions, 0, _vertices * 2),
          colors: Int32List.sublistView(_colors, 0, _vertices),
          indices: Uint16List.sublistView(_indices, 0, _indexCount),
        ),
      );
      _bytes += _vertices * 12 + _indexCount * 2;
    }
    _vertices = 0;
    _indexCount = 0;
  }

  StrokeMesh finish() {
    _flush();
    return StrokeMesh._(_chunks, _bytes + 64);
  }
}

/// Cuts a stroke across at its points and turns the cut around at corners, so
/// that its ends sweep the same area as a disc.
class _Ribbon {
  _Ribbon(this.builder, this.positions, this.radii);

  final _Builder builder;
  final Float64List positions;
  final Float64List radii;

  void build() {
    final kept = _simplified();
    final count = kept.length;
    if (count == 0) return;

    double x(int i) => positions[kept[i] * 2];
    double y(int i) => positions[kept[i] * 2 + 1];
    double radius(int i) => radii[kept[i]];

    if (count == 1) {
      _turn(x(0), y(0), radii[kept[0]], 0, math.pi, math.pi, math.pi);
      return;
    }

    /// Heading of the piece after point [i], and how far its edges lean
    /// forward because the stroke gets thinner.
    (double, double) piece(int i) {
      final dx = x(i + 1) - x(i);
      final dy = y(i + 1) - y(i);
      final length = math.sqrt(dx * dx + dy * dy);
      final lean = (radius(i) - radius(i + 1)) / math.max(1e-9, length);
      return (math.atan2(dy, dx), math.asin(lean.clamp(-0.999, 0.999)));
    }

    var (heading, lean) = piece(0);
    const quarter = math.pi / 2;
    // Half a turn around the first point makes a round end.
    _turn(
      x(0),
      y(0),
      radius(0),
      heading + quarter - lean + math.pi,
      heading - quarter + lean + math.pi,
      -math.pi,
      -math.pi,
    );
    for (var i = 1; i < count - 1; i++) {
      final (nextHeading, nextLean) = piece(i);
      var turn = nextHeading - heading;
      if (turn > math.pi) turn -= 2 * math.pi;
      if (turn < -math.pi) turn += 2 * math.pi;
      _turn(
        x(i),
        y(i),
        radius(i),
        heading + quarter - lean,
        heading - quarter + lean,
        turn - (nextLean - lean),
        turn + (nextLean - lean),
      );
      heading = nextHeading;
      lean = nextLean;
    }
    _turn(
      x(count - 1),
      y(count - 1),
      radius(count - 1),
      heading + quarter - lean,
      heading - quarter + lean,
      -math.pi,
      -math.pi,
    );
  }

  /// Turns the cut at one point: its edges start at the angles [left] and
  /// [right] and move by [turnLeft] and [turnRight].
  void _turn(
    double x,
    double y,
    double radius,
    double left,
    double right,
    double turnLeft,
    double turnRight,
  ) {
    final most = math.max(turnLeft.abs(), turnRight.abs());
    final step = builder.arcStep(radius);
    if (most < step) {
      // A gentle bend needs a single cut halfway; it is a bit longer there.
      final l = left + turnLeft / 2;
      final r = right + turnRight / 2;
      final reachLeft = 1 / math.cos(turnLeft / 2);
      final reachRight = 1 / math.cos(turnRight / 2);
      builder.cut(
        x,
        y,
        radius,
        math.cos(l) * reachLeft,
        math.sin(l) * reachLeft,
        math.cos(r) * reachRight,
        math.sin(r) * reachRight,
      );
      return;
    }
    final steps = (most / step).ceil();
    for (var i = 0; i <= steps; i++) {
      final l = left + turnLeft * i / steps;
      final r = right + turnRight * i / steps;
      builder.cut(
        x,
        y,
        radius,
        math.cos(l),
        math.sin(l),
        math.cos(r),
        math.sin(r),
      );
    }
  }

  /// Indices of the points that matter at this resolution (Douglas-Peucker,
  /// with the radius as a third coordinate).
  List<int> _simplified() {
    final count = radii.length;
    if (count <= 2) return [for (var i = 0; i < count; i++) i];
    final limit = _kPointError / builder.pixelScale;
    final keep = Uint8List(count);
    keep[0] = keep[count - 1] = 1;
    final open = [0, count - 1];
    while (open.isNotEmpty) {
      final last = open.removeLast();
      final first = open.removeLast();
      if (last - first < 2) continue;
      final ax = positions[first * 2];
      final ay = positions[first * 2 + 1];
      final dx = positions[last * 2] - ax;
      final dy = positions[last * 2 + 1] - ay;
      final square = dx * dx + dy * dy;
      final startRadius = radii[first];
      final growth = radii[last] - startRadius;
      var worst = limit;
      var index = -1;
      for (var i = first + 1; i < last; i++) {
        final px = positions[i * 2] - ax;
        final py = positions[i * 2 + 1] - ay;
        final t = square == 0
            ? 0.0
            : ((px * dx + py * dy) / square).clamp(0.0, 1.0);
        final ox = px - dx * t;
        final oy = py - dy * t;
        final error =
            math.sqrt(ox * ox + oy * oy) +
            (radii[i] - startRadius - growth * t).abs();
        if (error > worst) {
          worst = error;
          index = i;
        }
      }
      if (index < 0) continue;
      keep[index] = 1;
      open
        ..add(first)
        ..add(index)
        ..add(index)
        ..add(last);
    }
    return [
      for (var i = 0; i < count; i++)
        if (keep[i] == 1) i,
    ];
  }
}
