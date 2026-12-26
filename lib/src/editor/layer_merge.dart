import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../models/document.dart';
import '../models/ids.dart';
import '../models/layer.dart';
import '../models/layer_tree.dart';
import '../models/raster.dart';
import '../rendering/document_renderer.dart';
import '../rendering/layer_nodes.dart';

/// Flattens [sources], neighbouring entries of [document] with their contents
/// in paint order, into one image that looks exactly like them when painted
/// normally in their place. Returns null when they show nothing.
///
/// A blend mode depends on what lies below, so such layers are rendered over it
/// and the backdrop is then removed again (only the blended colour stays).
Future<RasterItem?> flattenLayers(
  SketchDocument document,
  List<SketchLayer> sources,
) async {
  final layers = document.layers;
  final ids = {for (final layer in sources) layer.id};
  final first = document.indexOfLayer(sources.first.id);
  // Blend modes reach no further than the group that is composited as a whole.
  final scope = LayerTree.ancestors(layers, layers[first])
      .where(
        (group) =>
            !ids.contains(group.id) &&
            !LayerNode.passesThrough(
              group,
              hasClips:
                  group.clipped ||
                  (LayerTree.siblingAbove(layers, group.id)?.clipped ?? false),
            ),
      )
      .firstOrNull;
  final below = [
    for (final layer in layers.take(first))
      if (document.isShown(layer) &&
          (scope == null || LayerTree.isInside(layers, layer, scope.id)))
        layer,
  ];
  final hasBackground = scope == null && !document.background.transparent;
  final overBackdrop =
      LayerNode.of(sources)
          .any((node) => node.layer.blendMode != LayerBlendMode.normal) &&
      (hasBackground || below.isNotEmpty);
  Future<Uint8List> render(
    List<SketchLayer> layers, {
    required bool background,
  }) async {
    final image = await DocumentRenderer.renderToImage(
      // A document needs a layer, even an empty one.
      document.withLayers(layers.isEmpty ? [_emptyLayer] : layers),
      includeBackground: background,
      triangles: DocumentRenderer.usesTriangles(document),
    );
    final data = await image.toByteData();
    image.dispose();
    return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  final result = await compute(_encode, (
    alone: await render(sources, background: false),
    backdrop: overBackdrop
        ? await render(below, background: hasBackground)
        : null,
    composite: overBackdrop
        ? await render([...below, ...sources], background: hasBackground)
        : null,
    width: document.width,
    height: document.height,
  ));
  if (result == null) return null;
  return RasterItem(
    id: newId(),
    asset: RasterAsset.fromBytes(result.png),
    width: result.width,
    height: result.height,
    position: ui.Offset(result.left.toDouble(), result.top.toDouble()),
  );
}

const SketchLayer _emptyLayer = SketchLayer(
  id: '',
  name: '',
  visible: true,
  locked: false,
  opacity: 1,
  strokes: [],
);

/// All buffers are premultiplied RGBA of the canvas.
({Uint8List png, int left, int top, int width, int height})? _encode(
  ({
    Uint8List alone,
    Uint8List? backdrop,
    Uint8List? composite,
    int width,
    int height,
  })
  input,
) {
  final (:alone, :backdrop, :composite, :width, :height) = input;
  var left = width, top = height, right = -1, bottom = -1;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (alone[(y * width + x) * 4 + 3] == 0) continue;
      if (x < left) left = x;
      if (x > right) right = x;
      if (y < top) top = y;
      bottom = y;
    }
  }
  if (right < 0) return null;

  final w = right - left + 1;
  final h = bottom - top + 1;
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final from = ((y + top) * width + x + left) * 4;
      final to = (y * w + x) * 4;
      final alpha = alone[from + 3];
      if (alpha == 0) continue;
      for (var channel = 0; channel < 3; channel++) {
        var value = composite == null
            ? alone[from + channel]
            : composite[from + channel] -
                  ((255 - alpha) * backdrop![from + channel] + 127) ~/ 255;
        value = value.clamp(0, alpha);
        rgba[to + channel] = (value * 255 + alpha ~/ 2) ~/ alpha;
      }
      rgba[to + 3] = alpha;
    }
  }
  final png = img.encodePng(
    img.Image.fromBytes(
      width: w,
      height: h,
      bytes: rgba.buffer,
      numChannels: 4,
    ),
    level: 3,
  );
  return (png: png, left: left, top: top, width: w, height: h);
}
