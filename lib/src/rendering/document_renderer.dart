import 'dart:math' as math;
import 'dart:ui' as ui;

import '../models/brush.dart';
import '../models/document.dart';
import '../models/layer.dart';
import 'stroke_renderer.dart';

typedef LayerContentPainter = void Function(
  ui.Canvas canvas,
  SketchLayer layer,
);

/// Composites a document into a canvas. Used by the editor viewport, project
/// thumbnails, eyedropper sampling and export.
abstract final class DocumentRenderer {
  static void paintDocument(
    ui.Canvas canvas,
    SketchDocument document, {
    required LayerContentPainter paintLayerContent,
    bool includeBackground = false,
    bool paintHiddenLayers = false,
    ui.Color? backgroundColor,
  }) {
    final bounds = document.bounds;

    if (includeBackground) {
      if (backgroundColor != null) {
        canvas.drawRect(bounds, ui.Paint()..color = backgroundColor);
      } else if (!document.background.transparent) {
        canvas.drawRect(bounds, ui.Paint()..color = document.background.color);
      }
    }

    for (final layer in document.layers) {
      if (!layer.visible && !paintHiddenLayers) continue;
      if (layer.opacity <= 0.001) continue;
      paintLayer(
        canvas,
        layer,
        bounds: bounds,
        paintContent: paintLayerContent,
        applyOpacity: true,
      );
    }
  }

  static void paintLayer(
    ui.Canvas canvas,
    SketchLayer layer, {
    required ui.Rect bounds,
    required LayerContentPainter paintContent,
    bool applyOpacity = true,
  }) {
    final opacity = layer.opacity.clamp(0.0, 1.0).toDouble();
    final needsSaveLayer =
        (applyOpacity && opacity < 0.999) ||
        layer.strokes.any((s) => s.tool == EditorTool.eraser);
    if (!needsSaveLayer) {
      paintContent(canvas, layer);
      return;
    }
    canvas.saveLayer(
      bounds,
      ui.Paint()
        ..color = ui.Color.fromRGBO(255, 255, 255, applyOpacity ? opacity : 1),
    );
    paintContent(canvas, layer);
    canvas.restore();
  }

  static void paintStrokes(ui.Canvas canvas, SketchLayer layer) {
    for (final stroke in layer.strokes) {
      StrokeRenderer.paint(canvas, stroke);
    }
  }

  /// Renders the document at its native pixel size (or an explicit scale).
  /// Caller owns and must dispose the returned image.
  static Future<ui.Image> renderToImage(
    SketchDocument document, {
    bool includeBackground = true,
    ui.Color? backgroundColor,
    double pixelRatio = 1,
  }) async {
    final width = math.max(1, (document.width * pixelRatio).round());
    final height = math.max(1, (document.height * pixelRatio).round());
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.scale(pixelRatio);
    paintDocument(
      canvas,
      document,
      includeBackground: includeBackground,
      backgroundColor: backgroundColor,
      paintLayerContent: paintStrokes,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    return image;
  }

  /// Samples a single composited document pixel. This is intentionally a 1×1
  /// render instead of a full-canvas screenshot: it respects layer opacity,
  /// hidden layers, the background and eraser results without allocating a
  /// document-sized image.
  static Future<ui.Color?> samplePixel(
    SketchDocument document,
    ui.Offset documentPoint,
  ) async {
    final x = documentPoint.dx.floor();
    final y = documentPoint.dy.floor();
    if (x < 0 || y < 0 || x >= document.width || y >= document.height) {
      return null;
    }

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.translate(-x.toDouble(), -y.toDouble());
    paintDocument(
      canvas,
      document,
      includeBackground: true,
      paintLayerContent: paintStrokes,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(1, 1);
    picture.dispose();

    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bytes == null || bytes.lengthInBytes < 4) return null;
      final red = bytes.getUint8(0);
      final green = bytes.getUint8(1);
      final blue = bytes.getUint8(2);
      final alpha = bytes.getUint8(3);
      if (alpha < 8) return null;
      return ui.Color.fromARGB(255, red, green, blue);
    } finally {
      image.dispose();
    }
  }

  /// Paints a scaled preview, limiting the number of strokes so project cards
  /// stay responsive for very large documents. Export and the editor always
  /// use the full document.
  static void paintPreview(
    ui.Canvas canvas,
    SketchDocument document,
    ui.Size size, {
    int maxStrokes = 700,
  }) {
    if (size.isEmpty) return;
    final scale = math.min(
      size.width / document.width,
      size.height / document.height,
    );
    final dx = (size.width - document.width * scale) / 2;
    final dy = (size.height - document.height * scale) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);
    canvas.clipRect(document.bounds);

    if (!document.background.transparent) {
      canvas.drawRect(
        document.bounds,
        ui.Paint()..color = document.background.color,
      );
    }

    var remaining = maxStrokes;
    for (final layer in document.layers) {
      if (!layer.visible || remaining <= 0) continue;
      DocumentRenderer.paintLayer(
        canvas,
        layer,
        bounds: document.bounds,
        applyOpacity: true,
        paintContent: (contentCanvas, currentLayer) {
          for (final stroke in currentLayer.strokes) {
            if (remaining <= 0) break;
            StrokeRenderer.paint(contentCanvas, stroke, previewScale: scale);
            remaining--;
          }
        },
      );
    }

    canvas.restore();
  }
}
