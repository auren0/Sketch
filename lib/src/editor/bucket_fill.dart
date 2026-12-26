import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../models/brush.dart';
import '../models/document.dart';
import '../models/ids.dart';
import '../models/layer.dart';
import '../models/layer_mask.dart';
import '../models/raster.dart';
import '../rendering/document_renderer.dart';
import 'flood_fill.dart';
import 'selection.dart';

/// Renders what the fill has to respect, runs the fill in a background isolate
/// and returns the item to append to the active layer, or null when there is
/// nothing to fill. With a [mask], that of the active layer, the item is for it
/// instead, and [color] a shade of gray.
Future<RasterItem?> bucketFillItem(
  SketchDocument document, {
  required ui.Offset point,
  required ui.Color color,
  required FillSettings settings,
  LayerMask? mask,
}) async {
  final index = document.activeLayerIndex;
  final active = document.layers[index];
  final scale = math.min(
    1.0,
    kMaxRasterSide / math.max(document.width, document.height),
  );

  Future<Uint8List> render(
    List<SketchLayer> layers, {
    ui.Color? background,
  }) async {
    final image = await DocumentRenderer.renderToImage(
      document.withLayers(layers),
      includeBackground: background != null,
      backgroundColor: background,
      pixelRatio: scale,
      triangles: DocumentRenderer.usesTriangles(document),
    );
    final data = await image.toByteData();
    image.dispose();
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  // The active layer's content counts at full strength, whatever its opacity.
  final own = mask != null
      ? await render([
          mask.asLayer(active.id),
        ], background: ui.Color.fromARGB(255, mask.base, mask.base, mask.base))
      : await render([
          active
              .withMask(null)
              .copyWith(
                visible: true,
                opacity: 1,
                blendMode: LayerBlendMode.normal,
              ),
        ]);
  final keepsAlpha = active.alphaLock && mask == null;
  final width = math.max(1, (document.width * scale).round());
  final height = math.max(1, (document.height * scale).round());
  final x = (point.dx * scale).floor().clamp(0, width - 1);
  final y = (point.dy * scale).floor().clamp(0, height - 1);
  // Filling an empty area goes under the line art; recolouring goes on top.
  // With alpha lock the fill only recolours, so it is never put underneath.
  final behind = !keepsAlpha && own[(y * width + x) * 4 + 3] < 16;

  final result = await compute(computeFillImage, (
    FloodFillRequest(
      pixels: settings.sampleAll ? await render(document.layers) : own,
      above: behind && settings.sampleAll
          ? await render(document.layers.sublist(index))
          : null,
      width: width,
      height: height,
      seedX: x,
      seedY: y,
      tolerance: (settings.tolerance / 100 * 255).round(),
      gap: settings.gap,
      behind: behind,
      onto: keepsAlpha ? own : null,
    ),
    color.toARGB32() & 0xFFFFFF,
  ));
  if (result == null) return null;
  return RasterItem(
    id: newId(),
    asset: RasterAsset.fromBytes(result.png),
    width: result.width,
    height: result.height,
    position: ui.Offset(result.left / scale, result.top / scale),
    scaleX: 1 / scale,
    scaleY: 1 / scale,
    behind: behind,
  );
}

/// A white image of the area within the closed [polygon], or null when that is
/// outside of the canvas.
Future<RasterItem?> filledRegion(
  SketchDocument document,
  List<ui.Offset> polygon,
) async {
  final bounds = boundsOfPoints(polygon).intersect(document.bounds);
  if (bounds.width <= 0 || bounds.height <= 0) return null;
  final left = bounds.left.floorToDouble();
  final top = bounds.top.floorToDouble();
  final width = bounds.right.ceilToDouble() - left;
  final height = bounds.bottom.ceilToDouble() - top;
  final scale = math.min(1.0, kMaxRasterSide / math.max(width, height));
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..scale(scale)
    ..translate(-left, -top)
    ..drawPath(
      ui.Path()..addPolygon(polygon, true),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
  final picture = recorder.endRecording();
  final image = await picture.toImage(
    math.max(1, (width * scale).round()),
    math.max(1, (height * scale).round()),
  );
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return null;
    return RasterItem(
      id: newId(),
      asset: RasterAsset.fromBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ),
      width: image.width,
      height: image.height,
      position: ui.Offset(left, top),
      scaleX: width / image.width,
      scaleY: height / image.height,
    );
  } finally {
    image.dispose();
  }
}
