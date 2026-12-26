import 'dart:ui' show BlendMode;

import 'package:flutter/foundation.dart';

import 'ids.dart';
import 'layer_mask.dart';
import 'raster.dart';
import 'stroke.dart';
import 'text_item.dart';

/// How a layer is combined with what is below it.
enum LayerBlendMode {
  normal(BlendMode.srcOver),
  multiply(BlendMode.multiply),
  screen(BlendMode.screen),
  overlay(BlendMode.overlay),
  darken(BlendMode.darken),
  lighten(BlendMode.lighten),
  colorDodge(BlendMode.colorDodge),
  colorBurn(BlendMode.colorBurn),
  softLight(BlendMode.softLight),
  hardLight(BlendMode.hardLight),
  difference(BlendMode.difference),
  exclusion(BlendMode.exclusion);

  const LayerBlendMode(this.mode);

  final BlendMode mode;

  /// Unknown names, for example from a newer version, mean [normal].
  static LayerBlendMode fromName(Object? name) =>
      values.firstWhere((v) => v.name == name, orElse: () => normal);
}

/// A layer owns an ordered list of vector strokes.
///
/// Layers are immutable. Editing a layer produces a new instance and a new
/// stroke list, which lets history and the render cache cheaply detect changes
/// by list identity while sharing all unchanged stroke data.
@immutable
class SketchLayer {
  const SketchLayer({
    required this.id,
    required this.name,
    required this.visible,
    required this.locked,
    required this.opacity,
    required this.strokes,
    this.blendMode = LayerBlendMode.normal,
    this.alphaLock = false,
    this.isGroup = false,
    this.parentId,
    this.collapsed = false,
    this.clipped = false,
    this.mask,
  });

  final String id;
  final String name;
  final bool visible;
  final bool locked;

  /// 0..1, applied when the layer is composited over lower layers.
  final double opacity;

  final LayerBlendMode blendMode;

  /// New drawing and fills only change what is already painted.
  final bool alphaLock;

  /// Bottom-to-top rendering order is defined by the document's layer list.
  final List<Stroke> strokes;

  /// A group holds no strokes; see `layer_tree.dart` for how it is stored.
  final bool isGroup;

  /// The group this layer or group is in.
  final String? parentId;

  /// The members of the group are not listed in the panel.
  final bool collapsed;

  /// Only shown where the next layer below that is not clipped has content.
  final bool clipped;

  final LayerMask? mask;

  /// The mask if it has an effect.
  LayerMask? get activeMask => (mask?.enabled ?? false) ? mask : null;

  /// Everything painted, on the layer and on its mask.
  Iterable<Stroke> get items =>
      mask == null ? strokes : strokes.followedBy(mask!.strokes);

  /// This needs a project format that older builds do not know.
  bool get needsGroupFormat =>
      isGroup || parentId != null || clipped || mask != null;

  bool get isEmpty => strokes.isEmpty;

  int get strokeCount => strokes.length;

  /// The layer must be composited offscreen: erasers, under-fills and strokes
  /// drawn with alpha lock blend with this layer's content only.
  bool get needsIsolation =>
      strokes.any((s) => s.isEraser || s.atop || (s is RasterItem && s.behind));

  SketchLayer copyWith({
    String? id,
    String? name,
    bool? visible,
    bool? locked,
    double? opacity,
    List<Stroke>? strokes,
    LayerBlendMode? blendMode,
    bool? alphaLock,
    bool? isGroup,
    bool? collapsed,
    bool? clipped,
    LayerMask? mask,
  }) {
    return SketchLayer(
      id: id ?? this.id,
      name: name ?? this.name,
      visible: visible ?? this.visible,
      locked: locked ?? this.locked,
      opacity: (opacity ?? this.opacity).clamp(0.0, 1.0).toDouble(),
      strokes: strokes ?? this.strokes,
      blendMode: blendMode ?? this.blendMode,
      alphaLock: alphaLock ?? this.alphaLock,
      isGroup: isGroup ?? this.isGroup,
      parentId: parentId,
      collapsed: collapsed ?? this.collapsed,
      clipped: clipped ?? this.clipped,
      mask: mask ?? this.mask,
    );
  }

  SketchLayer withParent(String? parentId) => _with(parentId, mask);

  SketchLayer withMask(LayerMask? mask) => _with(parentId, mask);

  /// [copyWith] cannot set these to null.
  SketchLayer _with(String? parentId, LayerMask? mask) => SketchLayer(
    id: id,
    name: name,
    visible: visible,
    locked: locked,
    opacity: opacity,
    strokes: strokes,
    blendMode: blendMode,
    alphaLock: alphaLock,
    isGroup: isGroup,
    parentId: parentId,
    collapsed: collapsed,
    clipped: clipped,
    mask: mask,
  );

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'visible': visible,
      'locked': locked,
      'opacity': opacity,
      // Optional: layers without them are written as before.
      if (blendMode != LayerBlendMode.normal) 'blend': blendMode.name,
      if (alphaLock) 'alphaLock': true,
      if (isGroup) 'group': true,
      'parent': ?parentId,
      if (collapsed) 'collapsed': true,
      if (clipped) 'clipped': true,
      'mask': ?mask?.toJson(),
      'strokes': strokes
          .map((stroke) => stroke.toJson())
          .toList(growable: false),
    };
  }

  factory SketchLayer.fromJson(
    Map<String, dynamic> json, {
    required String fallbackName,
    required RasterAsset Function(String hash) resolveAsset,
  }) {
    List<Stroke> items(Object? rawStrokes) {
      final strokes = <Stroke>[];
      if (rawStrokes is List) {
        for (final raw in rawStrokes) {
          if (raw is Map) {
            try {
              final entry = Map<String, dynamic>.from(raw);
              strokes.add(switch (entry['type']) {
                RasterItem.type => RasterItem.fromJson(entry, resolveAsset),
                TextItem.type => TextItem.fromJson(entry),
                _ => Stroke.fromJson(entry),
              });
            } catch (error) {
              debugPrint(
                'Skipping corrupt stroke in layer ${json['id']}: $error',
              );
            }
          }
        }
      }
      return List<Stroke>.unmodifiable(strokes);
    }

    final isGroup = json['group'] == true;
    final mask = json['mask'];

    return SketchLayer(
      id: json['id'] as String? ?? newId(),
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : fallbackName,
      visible: json['visible'] as bool? ?? true,
      locked: json['locked'] as bool? ?? false,
      opacity: _double(json['opacity'], 1).clamp(0.0, 1.0).toDouble(),
      strokes: isGroup ? const [] : items(json['strokes']),
      blendMode: LayerBlendMode.fromName(json['blend']),
      alphaLock: json['alphaLock'] == true,
      isGroup: isGroup,
      parentId: json['parent'] as String?,
      collapsed: json['collapsed'] == true,
      clipped: json['clipped'] == true,
      mask: mask is Map
          ? LayerMask(
              base: _double(mask['base'], 255).round().clamp(0, 255),
              inverted: mask['inverted'] == true,
              enabled: mask['disabled'] != true,
              strokes: items(mask['strokes']),
            )
          : null,
    );
  }
}

double _double(Object? value, double fallback) {
  final number = value is num ? value.toDouble() : null;
  return number == null || !number.isFinite ? fallback : number;
}
