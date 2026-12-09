import 'package:flutter/foundation.dart';

import 'ids.dart';
import 'stroke.dart';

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
  });

  final String id;
  final String name;
  final bool visible;
  final bool locked;

  /// 0..1, applied when the layer is composited over lower layers.
  final double opacity;

  /// Bottom-to-top rendering order is defined by the document's layer list.
  final List<Stroke> strokes;

  bool get isEmpty => strokes.isEmpty;

  int get strokeCount => strokes.length;

  SketchLayer copyWith({
    String? id,
    String? name,
    bool? visible,
    bool? locked,
    double? opacity,
    List<Stroke>? strokes,
  }) {
    return SketchLayer(
      id: id ?? this.id,
      name: name ?? this.name,
      visible: visible ?? this.visible,
      locked: locked ?? this.locked,
      opacity: (opacity ?? this.opacity).clamp(0.0, 1.0).toDouble(),
      strokes: strokes ?? this.strokes,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'visible': visible,
      'locked': locked,
      'opacity': opacity,
      'strokes': strokes
          .map((stroke) => stroke.toJson())
          .toList(growable: false),
    };
  }

  factory SketchLayer.fromJson(
    Map<String, dynamic> json, {
    required String fallbackName,
  }) {
    final rawStrokes = json['strokes'];
    final strokes = <Stroke>[];
    if (rawStrokes is List) {
      for (final raw in rawStrokes) {
        if (raw is Map) {
          try {
            strokes.add(Stroke.fromJson(Map<String, dynamic>.from(raw)));
          } catch (error) {
            debugPrint(
              'Skipping corrupt stroke in layer ${json['id']}: $error',
            );
          }
        }
      }
    }

    return SketchLayer(
      id: json['id'] as String? ?? newId(),
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : fallbackName,
      visible: json['visible'] as bool? ?? true,
      locked: json['locked'] as bool? ?? false,
      opacity: _double(json['opacity'], 1).clamp(0.0, 1.0).toDouble(),
      strokes: List<Stroke>.unmodifiable(strokes),
    );
  }
}

double _double(Object? value, double fallback) {
  final number = value is num ? value.toDouble() : null;
  return number == null || !number.isFinite ? fallback : number;
}
