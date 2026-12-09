import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'ids.dart';
import 'layer.dart';
import 'stroke.dart';

/// Current native project format version.
///
/// v1 was the original flat `DrawingProject` JSON. v2 adds document settings
/// and a layer stack. v3 stores stroke points in a compact packed form
/// (`pq`). v1 and v2 files are read and migrated automatically on open.
const int kProjectFormatVersion = 3;

const String kProjectFormatName = 'sketch';

@immutable
class CanvasBackground {
  const CanvasBackground({required this.transparent, required this.color});

  final bool transparent;
  final Color color;

  static const solidWhite = CanvasBackground(
    transparent: false,
    color: Color(0xFFFFFFFF),
  );

  static const transparentBackground = CanvasBackground(
    transparent: true,
    color: Color(0x00000000),
  );

  CanvasBackground copyWith({bool? transparent, Color? color}) {
    return CanvasBackground(
      transparent: transparent ?? this.transparent,
      color: color ?? this.color,
    );
  }

  Map<String, dynamic> toJson() {
    return {'transparent': transparent, 'color': color.toARGB32()};
  }

  factory CanvasBackground.fromJson(Object? raw) {
    if (raw is bool) {
      return CanvasBackground(transparent: raw, color: const Color(0xFFFFFFFF));
    }
    if (raw is Map) {
      final json = Map<String, dynamic>.from(raw);
      final transparentValue = json['transparent'] as bool? ?? false;
      final colorValue = json['color'];
      return CanvasBackground(
        transparent: transparentValue,
        color: colorValue is num
            ? Color(colorValue.toInt())
            : const Color(0xFFFFFFFF),
      );
    }
    return solidWhite;
  }
}

/// Complete editable document. All coordinates are document pixels.
@immutable
class SketchDocument {
  SketchDocument({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    required this.background,
    required this.layers,
    required this.activeLayerId,
    required this.createdAt,
    required this.updatedAt,
  }) : assert(layers.isNotEmpty, 'A document must have at least one layer');

  final String id;
  final String name;
  final int width;
  final int height;
  final CanvasBackground background;

  /// Bottom-to-top order. The last layer is painted last.
  final List<SketchLayer> layers;
  final String activeLayerId;
  final DateTime createdAt;
  final DateTime updatedAt;

  Size get size => Size(width.toDouble(), height.toDouble());

  Rect get bounds => Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());

  int get totalStrokes =>
      layers.fold(0, (sum, layer) => sum + layer.strokes.length);

  bool get isEmpty => layers.every((layer) => layer.strokes.isEmpty);

  SketchLayer? get activeLayer {
    for (final layer in layers) {
      if (layer.id == activeLayerId) return layer;
    }
    return null;
  }

  int get activeLayerIndex {
    final index = layers.indexWhere((layer) => layer.id == activeLayerId);
    return index == -1 ? layers.length - 1 : index;
  }

  SketchLayer? layerById(String id) {
    for (final layer in layers) {
      if (layer.id == id) return layer;
    }
    return null;
  }

  int indexOfLayer(String id) => layers.indexWhere((layer) => layer.id == id);

  /// Creates a fresh document with one empty layer.
  factory SketchDocument.blank({
    required String name,
    int width = 1600,
    int height = 1200,
    CanvasBackground background = CanvasBackground.solidWhite,
    String layerName = 'Layer 1',
  }) {
    final now = DateTime.now();
    final layer = SketchLayer(
      id: newId(),
      name: layerName,
      visible: true,
      locked: false,
      opacity: 1,
      strokes: const [],
    );
    return SketchDocument(
      id: newId(),
      name: name.trim().isEmpty ? 'Untitled' : name.trim(),
      width: width.clamp(1, 8192).toInt(),
      height: height.clamp(1, 8192).toInt(),
      background: background,
      layers: [layer],
      activeLayerId: layer.id,
      createdAt: now,
      updatedAt: now,
    );
  }

  SketchDocument copyWith({
    String? id,
    String? name,
    int? width,
    int? height,
    CanvasBackground? background,
    List<SketchLayer>? layers,
    String? activeLayerId,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return SketchDocument(
      id: id ?? this.id,
      name: name ?? this.name,
      width: width ?? this.width,
      height: height ?? this.height,
      background: background ?? this.background,
      layers: layers ?? this.layers,
      activeLayerId: activeLayerId ?? this.activeLayerId,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// Replaces one layer while keeping the stack order intact.
  SketchDocument withLayer(SketchLayer layer) {
    return copyWith(
      layers: [for (final item in layers) item.id == layer.id ? layer : item],
    );
  }

  SketchDocument withLayers(List<SketchLayer> value, {String? active}) {
    return copyWith(layers: value, activeLayerId: active);
  }

  Map<String, dynamic> toJson() {
    return {
      'format': kProjectFormatName,
      'version': kProjectFormatVersion,
      'document': {
        'id': id,
        'name': name,
        'width': width,
        'height': height,
        'background': background.toJson(),
        'layers': layers.map((layer) => layer.toJson()).toList(growable: false),
        'activeLayerId': activeLayerId,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      },
    };
  }

  String toJsonString({bool pretty = false}) {
    return pretty
        ? const JsonEncoder.withIndent('  ').convert(toJson())
        : jsonEncode(toJson());
  }

  /// Parses both the current format and the v1 flat project format.
  ///
  /// The caller supplies localized fallbacks so migrated projects blend into
  /// the current UI language.
  factory SketchDocument.fromJson(
    Map<String, dynamic> json, {
    String fallbackName = 'Imported project',
    String defaultLayerName = 'Layer 1',
  }) {
    final version = (json['version'] as num?)?.toInt();
    if (version != null && version > kProjectFormatVersion) {
      throw FormatException(
        'Project version $version is newer than supported version '
        '$kProjectFormatVersion',
      );
    }

    final rawDocument = json['document'];
    final documentJson = rawDocument is Map
        ? Map<String, dynamic>.from(rawDocument)
        : json;

    final layersRaw = documentJson['layers'];
    final now = DateTime.now();
    final parsedLayers = <SketchLayer>[];

    if (layersRaw is List) {
      for (var index = 0; index < layersRaw.length; index++) {
        final raw = layersRaw[index];
        if (raw is! Map) continue;
        try {
          parsedLayers.add(
            SketchLayer.fromJson(
              Map<String, dynamic>.from(raw),
              fallbackName: '$defaultLayerName ${index + 1}',
            ),
          );
        } catch (error) {
          debugPrint('Skipping corrupt layer: $error');
        }
      }
    }

    // v1: a single flat stroke list at the document root.
    if (parsedLayers.isEmpty) {
      final legacyStrokes = <Stroke>[];
      final rawStrokes = documentJson['strokes'];
      if (rawStrokes is List) {
        for (final raw in rawStrokes) {
          if (raw is! Map) continue;
          try {
            legacyStrokes.add(Stroke.fromJson(Map<String, dynamic>.from(raw)));
          } catch (error) {
            debugPrint('Skipping corrupt legacy stroke: $error');
          }
        }
      }
      parsedLayers.add(
        SketchLayer(
          id: 'legacy-layer-${documentJson['id'] ?? newId()}',
          name: defaultLayerName,
          visible: true,
          locked: false,
          opacity: 1,
          strokes: List<Stroke>.unmodifiable(legacyStrokes),
        ),
      );
    }

    final width = _int(documentJson['width'], 1600).clamp(1, 8192).toInt();
    final height = _int(documentJson['height'], 1200).clamp(1, 8192).toInt();
    final activeRaw = documentJson['activeLayerId'] as String?;
    final active = parsedLayers.any((layer) => layer.id == activeRaw)
        ? activeRaw!
        : parsedLayers.last.id;
    final createdAt = _date(documentJson['createdAt']) ?? now;
    final updatedAt = _date(documentJson['updatedAt']) ?? now;

    final background = documentJson.containsKey('background')
        ? CanvasBackground.fromJson(documentJson['background'])
        : const CanvasBackground(
            transparent: false,
            // Original Sketch painted artwork over a warm paper surface.
            color: Color(0xFFFBFBF9),
          );

    return SketchDocument(
      id: documentJson['id'] as String? ?? newId(),
      name: (documentJson['name'] as String?)?.trim().isNotEmpty == true
          ? (documentJson['name'] as String).trim()
          : fallbackName,
      width: width,
      height: height,
      background: background,
      layers: List<SketchLayer>.unmodifiable(parsedLayers),
      activeLayerId: active,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

int _int(Object? value, int fallback) {
  if (value is num && value.isFinite) return value.toInt();
  return fallback;
}

DateTime? _date(Object? value) {
  if (value is String) return DateTime.tryParse(value);
  return null;
}
