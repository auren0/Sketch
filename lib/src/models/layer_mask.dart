import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'layer.dart';
import 'stroke.dart';

/// A grayscale picture of the size of the canvas that decides how much of a
/// layer is visible: white reveals, black hides.
///
/// Like a layer it is kept as what was painted, here on an even [base]: strokes
/// and images in shades of gray. An untouched part of the canvas thus takes no
/// space, and the mask is as sharp as the layer at every zoom level.
@immutable
class LayerMask {
  const LayerMask({
    this.base = 255,
    this.inverted = false,
    this.enabled = true,
    this.strokes = const [],
  });

  static const LayerMask revealAll = LayerMask();
  static const LayerMask hideAll = LayerMask(base: 0);

  /// Gray level below everything that was painted.
  final int base;

  /// Black and white are exchanged when the mask is used.
  final bool inverted;
  final bool enabled;

  /// Bottom to top, opaque or translucent grays; no erasers.
  final List<Stroke> strokes;

  /// What the mask lets through where nothing was painted, 0 or up to 255.
  int get idleValue => inverted ? 255 - base : base;

  /// The colour to paint with so that the mask lets through as much as
  /// [color] is bright.
  Color paintColor(Color color) {
    final gray = (color.computeGray() * 255).round();
    final value = inverted ? 255 - gray : gray;
    return Color.fromARGB(255, value, value, value);
  }

  /// Opaque gray becomes alpha, so that the mask can be multiplied in.
  ColorFilter get alphaFilter => inverted ? _darkness : _brightness;

  /// Tints what the mask hides.
  ColorFilter get overlayFilter => inverted ? _tintBright : _tintDark;

  LayerMask copyWith({
    int? base,
    bool? inverted,
    bool? enabled,
    List<Stroke>? strokes,
  }) => LayerMask(
    base: base ?? this.base,
    inverted: inverted ?? this.inverted,
    enabled: enabled ?? this.enabled,
    strokes: strokes ?? this.strokes,
  );

  Map<String, dynamic> toJson() => {
    'base': base,
    if (inverted) 'inverted': true,
    if (!enabled) 'disabled': true,
    'strokes': [for (final stroke in strokes) stroke.toJson()],
  };

  static const String _suffix = '#mask';

  /// Id under which the painting of a mask is handled like that of a layer.
  static String idFor(String layerId) => '$layerId$_suffix';

  static bool isMaskId(String id) => id.endsWith(_suffix);

  static String layerIdOf(String id) =>
      isMaskId(id) ? id.substring(0, id.length - _suffix.length) : id;

  /// The painting as a layer of its own.
  SketchLayer asLayer(String layerId) => SketchLayer(
    id: idFor(layerId),
    name: '',
    visible: true,
    locked: false,
    opacity: 1,
    strokes: strokes,
  );
}

const double _r = 0.2126;
const double _g = 0.7152;
const double _b = 0.0722;

const ColorFilter _brightness = ColorFilter.matrix([
  0, 0, 0, 0, 0, //
  0, 0, 0, 0, 0,
  0, 0, 0, 0, 0,
  _r, _g, _b, 0, 0,
]);

const ColorFilter _darkness = ColorFilter.matrix([
  0, 0, 0, 0, 0, //
  0, 0, 0, 0, 0,
  0, 0, 0, 0, 0,
  -_r, -_g, -_b, 0, 255,
]);

const double _strength = 0.5;

const ColorFilter _tintDark = ColorFilter.matrix([
  0, 0, 0, 0, 230, //
  0, 0, 0, 0, 40,
  0, 0, 0, 0, 60,
  -_r * _strength, -_g * _strength, -_b * _strength, 0, 255 * _strength,
]);

const ColorFilter _tintBright = ColorFilter.matrix([
  0, 0, 0, 0, 230, //
  0, 0, 0, 0, 40,
  0, 0, 0, 0, 60,
  _r * _strength, _g * _strength, _b * _strength, 0, 0,
]);

extension GrayLevel on Color {
  /// Perceived brightness, 0 to 1. Keeps the level of a gray.
  double computeGray() => (r * _r + g * _g + b * _b).clamp(0.0, 1.0).toDouble();
}
