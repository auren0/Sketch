import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../models/brush.dart';
import '../models/document.dart';
import '../models/ids.dart';
import '../models/layer.dart';
import '../models/raster.dart';
import '../rendering/document_renderer.dart';
import 'flood_fill.dart';

/// Renders what the fill has to respect, runs the fill in a background isolate
/// and returns the item to append to the active layer, or null when there is
/// nothing to fill.
Future<RasterItem?> bucketFillItem(
  SketchDocument document, {
  required ui.Offset point,
  required ui.Color color,
  required FillSettings settings,
}) async {
  final index = document.activeLayerIndex;
  final active = document.layers[index];
  final scale = math.min(
    1.0,
    kMaxRasterSide / math.max(document.width, document.height),
  );

  Future<Uint8List> render(List<SketchLayer> layers) async {
    final image = await DocumentRenderer.renderToImage(
      document.withLayers(layers),
      includeBackground: false,
      pixelRatio: scale,
      triangles: DocumentRenderer.usesTriangles(document),
    );
    final data = await image.toByteData();
    image.dispose();
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  // The active layer's content counts at full strength, whatever its opacity.
  final own = await render([
    active.copyWith(
      visible: true,
      opacity: 1,
      blendMode: LayerBlendMode.normal,
    ),
  ]);
  final width = math.max(1, (document.width * scale).round());
  final height = math.max(1, (document.height * scale).round());
  final x = (point.dx * scale).floor().clamp(0, width - 1);
  final y = (point.dy * scale).floor().clamp(0, height - 1);
  // Filling an empty area goes under the line art; recolouring goes on top.
  // With alpha lock the fill only recolours, so it is never put underneath.
  final behind = !active.alphaLock && own[(y * width + x) * 4 + 3] < 16;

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
      onto: active.alphaLock ? own : null,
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
