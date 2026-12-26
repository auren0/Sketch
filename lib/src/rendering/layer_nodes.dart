import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../models/layer.dart';
import '../models/layer_mask.dart';
import '../models/stroke.dart';

/// What is painted, bottom to top, of a list of layers with groups, masks and
/// clipping: hidden entries are left out, and groups that change nothing about
/// their members are replaced by them.
///
/// Everything that paints such a list (export, previews, tiles and the frames
/// of the editor) goes through [compose], so that they all look the same.
@immutable
class LayerNode {
  const LayerNode(
    this.layer, {
    this.children = const [],
    this.clips = const [],
  });

  /// Has a mask only when that is in effect.
  final SketchLayer layer;

  /// The members of a group, which are composited on their own.
  final List<LayerNode> children;

  /// Painted on top, but only where this one has content.
  final List<LayerNode> clips;

  /// Nothing but strokes, an opacity and a blend mode.
  bool get isPlain => !layer.isGroup && layer.mask == null && clips.isEmpty;

  /// Whether anything could show up.
  bool get hasContent => layer.isGroup
      ? children.any((node) => node.hasContent)
      : layer.strokes.isNotEmpty;

  /// This node and all below it.
  Iterable<LayerNode> get all sync* {
    for (final child in children) {
      yield* child.all;
    }
    yield this;
    for (final clip in clips) {
      yield* clip.all;
    }
  }

  static final Expando<List<LayerNode>> _trees = Expando<List<LayerNode>>();

  static List<LayerNode> of(List<SketchLayer> layers) =>
      _trees[layers] ??= _build(layers);

  /// The layers to paint one after the other if that is all there is to do.
  static List<SketchLayer>? flat(List<SketchLayer> layers) {
    if (!layers.any((l) => l.needsGroupFormat)) return layers;
    final nodes = of(layers);
    return nodes.every((node) => node.isPlain)
        ? [for (final node in nodes) node.layer]
        : null;
  }

  /// Whether the members of [group] can be painted as if it did not exist.
  static bool passesThrough(SketchLayer group, {required bool hasClips}) =>
      group.isGroup &&
      !hasClips &&
      group.activeMask == null &&
      group.opacity >= 0.999 &&
      group.blendMode == LayerBlendMode.normal;

  static List<LayerNode> _build(List<SketchLayer> layers) {
    final groups = {
      for (final layer in layers)
        if (layer.isGroup) layer.id,
    };
    final members = <String?, List<SketchLayer>>{};
    for (final layer in layers) {
      final parentId = groups.contains(layer.parentId) ? layer.parentId : null;
      (members[parentId] ??= []).add(layer);
    }

    late List<LayerNode> Function(String? parentId) level;

    LayerNode? node(SketchLayer layer, List<LayerNode> clips) {
      if (!layer.visible || layer.opacity <= 0.001) return null;
      final children = layer.isGroup ? level(layer.id) : const <LayerNode>[];
      if (layer.isGroup && children.isEmpty) return null;
      return LayerNode(
        layer.mask == null || layer.activeMask != null
            ? layer
            : layer.withMask(null),
        children: children,
        clips: clips,
      );
    }

    level = (parentId) {
      final siblings = members[parentId] ?? const <SketchLayer>[];
      final result = <LayerNode>[];
      for (var i = 0; i < siblings.length; i++) {
        final clips = <LayerNode>[];
        final base = siblings[i];
        while (i + 1 < siblings.length && siblings[i + 1].clipped) {
          final clip = node(siblings[++i], const []);
          if (clip != null) clips.add(clip);
        }
        final made = node(base, clips);
        if (made == null) continue;
        if (passesThrough(base, hasClips: clips.isNotEmpty)) {
          result.addAll(made.children);
        } else {
          result.add(made);
        }
      }
      return result;
    };
    return level(null);
  }

  /// The same tree with the layers that [next] returns.
  LayerNode map(SketchLayer Function(SketchLayer layer) next) => LayerNode(
    next(layer),
    children: [for (final child in children) child.map(next)],
    clips: [for (final clip in clips) clip.map(next)],
  );

  /// Everything painted, in an order that only depends on the structure.
  Iterable<List<Stroke>> get contents =>
      all.expand((node) => [node.layer.strokes, ?node.layer.mask?.strokes]);

  /// Whether [a] and [b] only differ in what is painted. With [ignoreTop] the
  /// opacity and blend mode of the nodes themselves may differ as well.
  static bool sameSettings(
    List<LayerNode> a,
    List<LayerNode> b, {
    bool ignoreTop = false,
  }) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i].layer;
      final y = b[i].layer;
      final before = x.mask;
      final after = y.mask;
      if (x.isGroup != y.isGroup ||
          !ignoreTop &&
              (x.opacity != y.opacity || x.blendMode != y.blendMode) ||
          (before == null) != (after == null) ||
          before?.base != after?.base ||
          before?.inverted != after?.inverted ||
          !sameSettings(a[i].children, b[i].children) ||
          !sameSettings(a[i].clips, b[i].clips)) {
        return false;
      }
    }
    return true;
  }

  /// Whether [a] and [b] look the same.
  static bool sameLook(
    List<LayerNode> a,
    List<LayerNode> b, {
    bool ignoreTop = false,
  }) {
    if (!sameSettings(a, b, ignoreTop: ignoreTop)) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i].contents.iterator;
      final y = b[i].contents.iterator;
      while (x.moveNext() && y.moveNext()) {
        if (!identical(x.current, y.current)) return false;
      }
    }
    return true;
  }

  // --- Painting -------------------------------------------------------------

  /// How a finished layer is put over what is below it.
  static ui.Paint paintOf(SketchLayer layer) => ui.Paint()
    ..color = ui.Color.fromRGBO(
      255,
      255,
      255,
      layer.opacity.clamp(0.0, 1.0).toDouble(),
    )
    ..blendMode = layer.blendMode.mode;

  /// Whether [paint] puts something over what is there without changing it.
  static bool isPlainPaint(ui.Paint paint) =>
      paint.blendMode == ui.BlendMode.srcOver &&
      paint.color.a >= 0.999 &&
      paint.colorFilter == null;

  static void composeAll(
    List<LayerNode> nodes,
    LayerSink sink, {
    bool fresh = false,
  }) {
    for (final (i, node) in nodes.indexed) {
      node.compose(sink, fresh: fresh && i == 0);
    }
  }

  /// Paints this node with [paint], by default its own opacity and blend mode.
  /// The target is [fresh] when nothing has been painted there yet.
  void compose(LayerSink sink, {ui.Paint? paint, bool fresh = false}) {
    paint ??= paintOf(layer);
    if (clips.isEmpty) {
      _body(sink, paint, fresh);
      return;
    }
    final apart = !fresh || !isPlainPaint(paint);
    if (apart) sink.begin(paint);
    final blends = clips.any(
      (clip) => clip.layer.blendMode != LayerBlendMode.normal,
    );
    if (!blends) {
      _body(sink, ui.Paint(), true);
      for (final clip in clips) {
        clip._body(
          sink,
          paintOf(clip.layer)..blendMode = ui.BlendMode.srcATop,
          false,
        );
      }
    } else {
      // Blend modes would add to the alpha of soft edges. The clipped layers
      // are blended with the bare colours, which then get their alpha back.
      sink.begin(ui.Paint()..colorFilter = _opaque);
      _body(sink, ui.Paint(), true);
      sink.end();
      for (final clip in clips) {
        clip._body(sink, paintOf(clip.layer), false);
      }
      sink.begin(ui.Paint()..blendMode = ui.BlendMode.dstIn);
      _body(sink, ui.Paint(), true);
      sink.end();
    }
    if (apart) sink.end();
  }

  static const ui.ColorFilter _opaque = ui.ColorFilter.matrix([
    1, 0, 0, 0, 0, //
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 0, 255,
  ]);

  /// The node without what is clipped to it.
  void _body(LayerSink sink, ui.Paint paint, bool fresh) {
    if (!layer.isGroup && layer.mask == null) {
      sink.content(this, paint, fresh: fresh);
      return;
    }
    final apart = !fresh || !isPlainPaint(paint);
    if (apart) sink.begin(paint);
    if (layer.isGroup) {
      composeAll(children, sink, fresh: true);
    } else {
      sink.content(this, ui.Paint(), fresh: true);
    }
    if (layer.mask != null) sink.mask(this);
    if (apart) sink.end();
  }
}

/// Where [LayerNode]s are painted.
abstract interface class LayerSink {
  /// What follows until [end] is collected and put down as a whole.
  void begin(ui.Paint paint);

  void end();

  /// The strokes of a layer; those that blend with each other must not blend
  /// with what is below unless the target is [fresh].
  void content(LayerNode node, ui.Paint paint, {required bool fresh});

  /// Takes away what the mask of [node] hides of all that was painted since the
  /// last [begin].
  void mask(LayerNode node);
}

/// Paints nodes onto a canvas in document coordinates.
class CanvasSink implements LayerSink {
  CanvasSink(
    this.canvas,
    this.bounds, {
    required this.paintContent,
    required this.paintMask,
  });

  /// Paints the strokes of layers with [paintStrokes].
  CanvasSink.strokes(
    this.canvas,
    this.bounds,
    void Function(ui.Canvas canvas, SketchLayer layer) paintStrokes, {
    bool Function(SketchLayer layer)? isEmpty,
  }) : paintContent = ((node, paint, fresh) {
         final layer = node.layer;
         if (isEmpty?.call(layer) ?? false) return;
         final apart =
             !LayerNode.isPlainPaint(paint) || !fresh && layer.needsIsolation;
         if (apart) canvas.saveLayer(bounds, paint);
         paintStrokes(canvas, layer);
         if (apart) canvas.restore();
       }),
       paintMask = ((node) =>
           paintStrokes(canvas, node.layer.mask!.asLayer(node.layer.id)));

  final ui.Canvas canvas;
  final ui.Rect bounds;
  final void Function(LayerNode node, ui.Paint paint, bool fresh) paintContent;
  final void Function(LayerNode node) paintMask;

  @override
  void begin(ui.Paint paint) => canvas.saveLayer(bounds, paint);

  @override
  void end() => canvas.restore();

  @override
  void content(LayerNode node, ui.Paint paint, {required bool fresh}) =>
      paintContent(node, paint, fresh);

  @override
  void mask(LayerNode node) {
    final mask = node.layer.mask!;
    canvas
      ..saveLayer(bounds, maskPaint(mask))
      ..drawPaint(ui.Paint()..color = maskFill(mask));
    paintMask(node);
    canvas.restore();
  }

  static ui.Paint maskPaint(LayerMask mask) => ui.Paint()
    ..blendMode = ui.BlendMode.dstIn
    ..colorFilter = mask.alphaFilter;

  static ui.Color maskFill(LayerMask mask) =>
      ui.Color.fromARGB(255, mask.base, mask.base, mask.base);
}
