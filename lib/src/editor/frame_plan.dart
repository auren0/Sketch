import 'dart:ui' as ui;

import '../models/layer.dart';
import '../rendering/layer_nodes.dart';
import 'tile_pyramid.dart';

/// How a frame of a document with groups, masks or clipping is put together
/// from tiles.
///
/// Whatever is being changed gets tiles of its own and is composited anew in
/// every frame, with the groups around it. Everything else is baked: still
/// neighbours share one set of tiles, however many groups they are made of.
class FramePlan {
  FramePlan(
    List<LayerNode> document, {
    required this.activeId,
    required this.adjustedId,
    required this.external,
    ui.Color? background,
  }) {
    nodes = _runs(document, background);
  }

  /// The layer that is drawn on, or whose mask is.
  final String activeId;

  /// The layer whose opacity is being changed.
  final String? adjustedId;

  /// Layers that someone else draws.
  final Set<String> external;

  /// To be painted with [LayerNode.composeAll]; the strokes are in the surfaces
  /// that [contentOf] and [maskOf] tell.
  late final List<LayerNode> nodes;

  final List<TileSurface> surfaces = [];
  final Map<LayerNode, int> _contents = Map.identity();
  final Map<LayerNode, int> _masks = Map.identity();

  /// Index of the surface with the strokes of [node], or all of it.
  int contentOf(LayerNode node) => _contents[node]!;

  int maskOf(LayerNode node) => _masks[node]!;

  int _add(TileSurface surface) {
    surfaces.add(surface);
    return surfaces.length - 1;
  }

  List<LayerNode> _runs(List<LayerNode> nodes, [ui.Color? background]) {
    final result = <LayerNode>[];
    var run = <LayerNode>[];

    void endRun() {
      if (run.isEmpty) return;
      result.add(_baked(run, background));
      run = [];
    }

    for (final node in nodes) {
      if (_isLive(node)) {
        endRun();
        final body = _live(node);
        result.add(body);
        continue;
      }
      if (!node.hasContent) continue;
      // Other blend modes need what is below them, which only the bottom run
      // can hold completely.
      final alone =
          node.layer.id == adjustedId ||
          node.layer.blendMode != LayerBlendMode.normal && result.isNotEmpty;
      if (alone) {
        endRun();
        result.add(_baked([node], null));
      } else {
        run.add(node);
      }
    }
    endRun();
    return result;
  }

  bool _isLive(LayerNode node) =>
      _isLiveBody(node) ||
      node.clips.any((c) => c.layer.id == adjustedId || _isLiveBody(c));

  bool _isLiveBody(LayerNode node) {
    final id = node.layer.id;
    if (external.contains(id)) return true;
    if (id == activeId && (!node.layer.isGroup || node.layer.mask != null)) {
      return true;
    }
    return node.children.any((c) => c.layer.id == adjustedId || _isLive(c));
  }

  /// One node that stands for all of [run].
  LayerNode _baked(List<LayerNode> run, ui.Color? background) {
    final blends = run.any((n) => n.layer.blendMode != LayerBlendMode.normal);
    final single = run.length == 1 ? run.single.layer : null;
    final node = LayerNode(
      SketchLayer(
        id: single?.id ?? '',
        name: '',
        visible: true,
        locked: false,
        opacity: single?.opacity ?? 1,
        blendMode: single?.blendMode ?? LayerBlendMode.normal,
        strokes: const [],
      ),
    );
    _contents[node] = _add(
      TileSurface.nodes(
        run,
        background: blends && run.length > 1 ? background : null,
      ),
    );
    return node;
  }

  LayerNode _live(LayerNode node) {
    final body = _liveBody(node);
    if (node.clips.isEmpty) return body;
    final result = LayerNode(
      body.layer,
      children: body.children,
      clips: [for (final clip in node.clips) _liveBody(clip)],
    );
    if (_contents[body] case final index?) _contents[result] = index;
    if (_masks[body] case final index?) _masks[result] = index;
    return result;
  }

  LayerNode _liveBody(LayerNode node) {
    final layer = node.layer;
    if (!_isLiveBody(node)) {
      return _baked([LayerNode(layer, children: node.children)], null);
    }
    final result = LayerNode(
      layer,
      children: layer.isGroup ? _runs(node.children) : const [],
    );
    if (!layer.isGroup) {
      _contents[result] = _add(
        TileSurface([
          layer.withMask(null),
        ], external: external.contains(layer.id)),
      );
    }
    if (layer.mask case final mask?) {
      _masks[result] = _add(TileSurface([mask.asLayer(layer.id)]));
    }
    return result;
  }
}
