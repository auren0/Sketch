import 'dart:async';
import 'dart:ui' as ui;

/// Whether images made from a picture are lazy, as in the skwasm renderer.
///
/// Such an image is only a recipe: it holds its picture and all the picture
/// draws, and is rasterized when it is first used. Painting over an image again
/// and again thus nests one recipe in the next. The renderer works through them
/// recursively on a stack of 64 KB, and an overflow silently destroys its heap;
/// besides, every stroke ever painted stays in memory.
const bool kLazyImages = bool.fromEnvironment('dart.tool.dart2wasm');

/// An image that is painted over step by step.
class TileImage {
  TileImage(this.width, this.height);

  /// Continues from [source], which stays untouched.
  TileImage.copyOf(TileImage source)
    : width = source.width,
      height = source.height,
      _image = source._image?.clone(),
      _flat = source._flat && source._steps.isEmpty;

  final int width;
  final int height;

  /// Steps that may wait before they are merged into the pixels.
  static const int _maxSteps = 6;

  /// Everything painted so far.
  ui.Image? _image;

  /// Whether [_image], or [_base] when there are steps, is real pixels.
  bool _flat = true;

  /// With lazy images: the pixels below [_steps].
  ui.Image? _base;

  /// What was painted since then. All of it is drawn again for each new image,
  /// so that images never nest.
  final List<ui.Picture> _steps = [];
  bool _flattening = false;
  bool _disposed = false;

  /// Null until something was painted.
  ui.Image? get image => _image;

  int get bytes => _image == null ? 0 : width * height * 4;

  /// Whether the image is still a recipe that has not been worked on.
  bool get needsFlatten => kLazyImages && !_flat && !_flattening;

  /// Paints over the current content.
  void paint(void Function(ui.Canvas canvas) draw) {
    assert(!_disposed);
    if (!kLazyImages) {
      final previous = _image;
      _image = _render((canvas) {
        if (previous != null) {
          canvas.drawImage(previous, ui.Offset.zero, ui.Paint());
        }
        draw(canvas);
      });
      previous?.dispose();
      return;
    }
    if (_steps.isEmpty) {
      _base = _image;
      _image = null;
    }
    final recorder = ui.PictureRecorder();
    draw(ui.Canvas(recorder));
    _steps.add(recorder.endRecording());
    _flat = false;
    _compose();
    if (_steps.length >= _maxSteps) unawaited(flatten());
  }

  void _compose() {
    _image?.dispose();
    _image = _render((canvas) {
      final base = _base;
      if (base != null) canvas.drawImage(base, ui.Offset.zero, ui.Paint());
      _steps.forEach(canvas.drawPicture);
    });
  }

  ui.Image _render(void Function(ui.Canvas canvas) draw) {
    final recorder = ui.PictureRecorder();
    draw(ui.Canvas(recorder));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(width, height);
    picture.dispose();
    return image;
  }

  /// Turns the image into plain pixels that refer to nothing else. Completes
  /// when the renderer has really rasterized the content.
  Future<void> flatten() async {
    final image = _image;
    if (image == null || _flattening || _disposed || _flat) return;
    _flattening = true;
    final merged = _steps.length;
    final copy = image.clone();
    ui.Image? pixels;
    try {
      final data = await copy.toByteData();
      if (data != null && !_disposed) {
        final decoded = Completer<ui.Image>();
        ui.decodeImageFromPixels(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          width,
          height,
          ui.PixelFormat.rgba8888,
          decoded.complete,
        );
        pixels = await decoded.future;
      }
    } finally {
      copy.dispose();
      _flattening = false;
      if (_disposed) {
        pixels?.dispose();
      } else if (pixels != null) {
        _merge(pixels, merged);
      } else {
        // After a failure, wait for the next change before trying again.
        _flat = true;
      }
    }
  }

  /// Replaces the first [count] steps by the [pixels] made of them.
  void _merge(ui.Image pixels, int count) {
    _base?.dispose();
    _base = null;
    for (final step in _steps.take(count)) {
      step.dispose();
    }
    _steps.removeRange(0, count);
    if (_steps.isEmpty) {
      _image?.dispose();
      _image = pixels;
      _flat = true;
    } else {
      _base = pixels;
      _compose();
    }
  }

  void dispose() {
    _disposed = true;
    _image?.dispose();
    _image = null;
    _base?.dispose();
    _base = null;
    for (final step in _steps) {
      step.dispose();
    }
    _steps.clear();
  }
}
