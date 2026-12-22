import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;

import '../models/boxed_item.dart';
import '../models/document.dart';
import '../models/layer.dart';
import 'raster_images.dart';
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

    final group = isolatesLayers(document);
    if (group) canvas.saveLayer(bounds, ui.Paint());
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
    if (group) canvas.restore();
  }

  /// On a transparent canvas layers blend with each other only: what is drawn
  /// behind them (the checkerboard, the white of a JPEG) takes no part.
  static bool isolatesLayers(SketchDocument document) =>
      document.background.transparent &&
      document.layers.any(
        (l) => l.visible && l.blendMode != LayerBlendMode.normal,
      );

  /// How a finished layer is put over what is below it.
  static ui.Paint compositePaint(SketchLayer layer) => ui.Paint()
    ..color = ui.Color.fromRGBO(
      255,
      255,
      255,
      layer.opacity.clamp(0.0, 1.0).toDouble(),
    )
    ..blendMode = layer.blendMode.mode;

  static void paintLayer(
    ui.Canvas canvas,
    SketchLayer layer, {
    required ui.Rect bounds,
    required LayerContentPainter paintContent,
    bool applyOpacity = true,
  }) {
    final needsSaveLayer =
        (applyOpacity &&
            (layer.opacity < 0.999 ||
                layer.blendMode != LayerBlendMode.normal)) ||
        layer.needsIsolation;
    if (!needsSaveLayer) {
      paintContent(canvas, layer);
      return;
    }
    canvas.saveLayer(bounds, applyOpacity ? compositePaint(layer) : ui.Paint());
    paintContent(canvas, layer);
    canvas.restore();
  }

  /// Whether [document] is slow enough to paint that the editor shows it from
  /// tiles on every platform.
  static bool isHeavy(SketchDocument document) {
    var strokes = 0;
    var points = 0;
    for (final layer in document.layers) {
      strokes += layer.strokes.length;
      for (final stroke in layer.strokes) {
        points += stroke.points.length;
      }
    }
    if (strokes >= 64 || points >= 6000) return true;
    var discs = 0;
    for (final layer in document.layers) {
      for (final stroke in layer.strokes) {
        discs += StrokeRenderer.discCount(stroke);
      }
    }
    return discs >= _heavyDiscs;
  }

  /// A frame that fills paths of this many discs takes some 15 ms on a desktop
  /// GPU, and the paths take 10 MB.
  static const int _heavyDiscs = 40000;

  /// Whether images of [document] are painted from triangles, as tiles are, so
  /// that they look like the editor does. Hundreds of long strokes in one
  /// picture would also need gigabytes as paths, which browsers do not have.
  static bool usesTriangles(SketchDocument document) =>
      kIsWeb || isHeavy(document);

  /// Paints strokes for an image of [pixelScale] pixels per document unit from
  /// triangles, or from paths when it is null.
  static LayerContentPainter strokePainter(double? pixelScale) =>
      (canvas, layer) {
        for (final stroke in layer.strokes) {
          StrokeRenderer.paint(canvas, stroke, pixelScale: pixelScale);
        }
      };

  /// Renders the document at its native pixel size (or an explicit scale).
  /// Caller owns and must dispose the returned image.
  ///
  /// Images of parts of a document that are combined have to agree about
  /// [triangles]; see [usesTriangles].
  static Future<ui.Image> renderToImage(
    SketchDocument document, {
    bool includeBackground = true,
    ui.Color? backgroundColor,
    double pixelRatio = 1,
    bool? triangles,
  }) async {
    await RasterImageCache.main.load(document.rasterItems);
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
      paintLayerContent: strokePainter(
        triangles ?? usesTriangles(document) ? pixelRatio : null,
      ),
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

    await RasterImageCache.main.load(document.rasterItems);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.translate(-x.toDouble(), -y.toDouble());
    paintDocument(
      canvas,
      document,
      includeBackground: true,
      paintLayerContent: strokePainter(usesTriangles(document) ? 1 : null),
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
    RasterImageCache? images,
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

    if (isolatesLayers(document)) {
      canvas.saveLayer(document.bounds, ui.Paint());
    } else {
      canvas.save();
    }

    final pixelScale = usesTriangles(document) ? scale : null;
    var remaining = maxStrokes;
    for (final layer in document.layers) {
      if (!layer.visible) continue;
      DocumentRenderer.paintLayer(
        canvas,
        layer,
        bounds: document.bounds,
        applyOpacity: true,
        paintContent: (contentCanvas, currentLayer) {
          for (final stroke in currentLayer.strokes) {
            // Images and texts are cheap and never dropped from previews.
            if (stroke is! BoxedItem && remaining-- <= 0) continue;
            StrokeRenderer.paint(
              contentCanvas,
              stroke,
              previewScale: scale,
              pixelScale: pixelScale,
              images: images,
            );
          }
        },
      );
    }

    canvas.restore();
    canvas.restore();
  }
}
