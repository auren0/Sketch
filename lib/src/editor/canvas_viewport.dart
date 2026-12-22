import 'dart:math' as math;
import 'dart:ui';

/// Owns the affine mapping between document pixels and logical screen pixels.
///
/// All drawing input is converted once through [toDocument]. Nothing inside the
/// document model or stroke renderer knows about zoom or pan.
class CanvasViewport {
  CanvasViewport({
    this.minScale = 0.02,
    this.maxScale = 32,
    this.fitMaxScale = 1,
  });

  final double minScale;
  final double maxScale;
  final double fitMaxScale;

  Size _viewSize = Size.zero;
  int _documentWidth = 1;
  int _documentHeight = 1;
  double _scale = 1;
  double _rotation = 0;
  double _rawRotation = 0; // unsnapped, so slow twists can leave the snap zone
  double _cos = 1;
  double _sin = 0;
  Offset _exactOrigin = Offset.zero;
  Offset _origin = Offset.zero;
  bool _hasFit = false;

  Size get viewSize => _viewSize;
  int get documentWidth => _documentWidth;
  int get documentHeight => _documentHeight;
  double get scale => _scale;

  /// View rotation in radians (counter-clockwise on screen is negative). View
  /// state only: never stored in the document and never applied to exports.
  double get rotation => _rotation;

  bool get isRotated => _rotation != 0;

  /// Screen position of the document's top-left corner.
  Offset get origin => _origin;

  bool get hasViewSize => !_viewSize.isEmpty;
  bool get hasFit => _hasFit;

  Size get documentSize =>
      Size(_documentWidth.toDouble(), _documentHeight.toDouble());

  /// Percentage shown in the UI. 100% means one document pixel per logical
  /// screen pixel.
  int get zoomPercent => (_scale * 100).round();

  Offset _rotate(Offset v) =>
      Offset(v.dx * _cos - v.dy * _sin, v.dx * _sin + v.dy * _cos);

  Offset _unrotate(Offset v) =>
      Offset(v.dx * _cos + v.dy * _sin, -v.dx * _sin + v.dy * _cos);

  /// Origin that places [documentPoint] at [screenPoint] for the current
  /// scale and rotation.
  Offset _originFor(Offset documentPoint, Offset screenPoint) =>
      screenPoint - _rotate(documentPoint * _scale);

  Offset toDocument(Offset screen) => _unrotate(screen - _origin) / _scale;

  Offset toScreen(Offset document) => _origin + _rotate(document * _scale);

  /// Axis-aligned screen bounds of the (possibly rotated) document.
  Rect get documentScreenRect {
    final w = _documentWidth.toDouble();
    final h = _documentHeight.toDouble();
    return _boundsOf([
      toScreen(Offset.zero),
      toScreen(Offset(w, 0)),
      toScreen(Offset(w, h)),
      toScreen(Offset(0, h)),
    ]);
  }

  /// Axis-aligned document-space bounds of everything visible on screen.
  Rect get visibleDocumentRect {
    if (!hasViewSize) return Rect.zero;
    return _boundsOf([
      toDocument(Offset.zero),
      toDocument(Offset(_viewSize.width, 0)),
      toDocument(Offset(_viewSize.width, _viewSize.height)),
      toDocument(Offset(0, _viewSize.height)),
    ]);
  }

  static Rect _boundsOf(List<Offset> points) {
    var l = points.first.dx, r = l, t = points.first.dy, b = t;
    for (final p in points) {
      l = math.min(l, p.dx);
      r = math.max(r, p.dx);
      t = math.min(t, p.dy);
      b = math.max(b, p.dy);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  void setDocumentSize(int width, int height) {
    final nextWidth = math.max(1, width);
    final nextHeight = math.max(1, height);
    if (nextWidth == _documentWidth && nextHeight == _documentHeight) return;

    final hadView = hasViewSize;
    final center = hadView
        ? toDocument(_viewSize.center(Offset.zero))
        : Offset.zero;

    _documentWidth = nextWidth;
    _documentHeight = nextHeight;

    if (!_hasFit && hadView) {
      fit();
    } else if (hadView) {
      _place(_originFor(center, _viewSize.center(Offset.zero)));
    }
  }

  /// Called from layout. Never triggers widget rebuilds.
  void setViewSize(Size size) {
    if (size.isEmpty || size == _viewSize) return;
    final hadView = hasViewSize;
    final previousCenter = hadView
        ? toDocument(_viewSize.center(Offset.zero))
        : null;

    _viewSize = size;

    if (!_hasFit) {
      fit();
    } else if (previousCenter != null) {
      _place(_originFor(previousCenter, _viewSize.center(Offset.zero)));
    }
  }

  /// Centers the document with padding. Never upscales beyond [fitMaxScale].
  void fit({double padding = 32}) {
    if (!hasViewSize) return;
    _scale = _fitScale(padding);
    _place(_originFor(
      documentSize.center(Offset.zero),
      _viewSize.center(Offset.zero),
    ));
    _hasFit = true;
  }

  double _fitScale(double padding) {
    final availableWidth = math.max(1.0, _viewSize.width - padding * 2);
    final availableHeight = math.max(1.0, _viewSize.height - padding * 2);
    final nextScale = math.min(
      availableWidth / _documentWidth,
      availableHeight / _documentHeight,
    );
    return nextScale.clamp(minScale, fitMaxScale).toDouble();
  }

  /// Scale and origin [fit] gives an unrotated view.
  (double, Offset) get overview {
    final scale = _fitScale(32);
    return (
      scale,
      _viewSize.center(Offset.zero) - documentSize.center(Offset.zero) * scale,
    );
  }

  /// Sets 100% zoom, keeping the document center in the middle of the screen.
  void resetZoom() {
    if (!hasViewSize) return;
    _scale = 1.0.clamp(minScale, maxScale).toDouble();
    _place(_originFor(
      documentSize.center(Offset.zero),
      _viewSize.center(Offset.zero),
    ));
    _hasFit = true;
  }

  /// Snap window around 0 deg where rotation sticks to exactly zero.
  static const double rotationSnap = 3 * math.pi / 180;

  /// Rotates the view by [delta] radians around a screen-space focal point,
  /// keeping the document point under it pinned. Snaps to 0 deg when close.
  void rotateAt(Offset focalScreen, double delta) {
    if (!hasViewSize || !delta.isFinite || delta == 0) return;
    final raw = _rawRotation + delta;
    _rawRotation = math.atan2(math.sin(raw), math.cos(raw)); // (-pi, pi]
    final next = _rawRotation.abs() < rotationSnap ? 0.0 : _rawRotation;
    if (next == _rotation) return;
    final documentFocal = toDocument(focalScreen);
    _setRotation(next);
    _place(_originFor(documentFocal, focalScreen));
    _hasFit = true;
  }

  /// Resets rotation to 0 around the view center.
  void resetRotation() {
    if (!hasViewSize || _rotation == 0) return;
    final center = _viewSize.center(Offset.zero);
    final documentFocal = toDocument(center);
    _rawRotation = 0;
    _setRotation(0);
    _place(_originFor(documentFocal, center));
  }

  void _setRotation(double radians) {
    _rotation = radians;
    _cos = math.cos(radians);
    _sin = math.sin(radians);
  }

  /// Zooms around a screen-space focal point while keeping that document point
  /// pinned to the same screen position.
  void zoomAt(Offset focalScreen, double factor) {
    if (!hasViewSize || !factor.isFinite || factor <= 0) return;
    setScaleAt(_scale * factor, focalScreen);
  }

  void setScaleAt(double nextScale, Offset focalScreen) {
    if (!hasViewSize) return;
    final clamped = nextScale.clamp(minScale, maxScale).toDouble();
    if ((clamped - _scale).abs() < 1e-9) return;
    final documentFocal = toDocument(focalScreen);
    _scale = clamped;
    _place(_originFor(documentFocal, focalScreen));
    _hasFit = true;
  }

  void zoomIn([Offset? focal]) {
    final point = focal ?? _viewSize.center(Offset.zero);
    zoomAt(point, 1.25);
  }

  void zoomOut([Offset? focal]) {
    final point = focal ?? _viewSize.center(Offset.zero);
    zoomAt(point, 0.8);
  }

  void panBy(Offset screenDelta) => _place(_exactOrigin + screenDelta);

  void _place(Offset origin) => _exactOrigin = _origin = origin;

  /// Shows the document at the nearest place that suits the pixels of the
  /// screen, which [align] finds. The way panned so far is kept exactly, so
  /// small steps do not get lost.
  void alignOrigin(Offset Function(Offset origin) align) =>
      _origin = align(_exactOrigin);

  /// Pans so a document point is centered in the viewport.
  void centerOn(Offset documentPoint) {
    if (!hasViewSize) return;
    _place(_originFor(documentPoint, _viewSize.center(Offset.zero)));
  }
}
