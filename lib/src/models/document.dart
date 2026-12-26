import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'ids.dart';
import 'layer.dart';
import 'layer_tree.dart';
import 'raster.dart';
import 'stroke.dart';
import 'text_item.dart';

/// Current native project format version.
///
/// v1 was the original flat `DrawingProject` JSON. v2 adds document settings
/// and a layer stack. v3 stores stroke points in a compact packed form
/// (`pq`). v4 adds images in layers, v5 text objects and v6 layer groups, masks
/// and clipping; each is written only when a document needs it, so other
/// projects stay readable by older builds.
/// Older versions are read and migrated automatically on open.
const int kProjectFormatVersion = 6;
const int kTextFormatVersion = 5;
const int kImageFormatVersion = 4;
const int kVectorFormatVersion = 3;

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

  Iterable<RasterItem> get rasterItems =>
      layers.expand((layer) => layer.items.whereType<RasterItem>());

  bool get hasRaster => rasterItems.isNotEmpty;

  bool get hasText =>
      layers.any((layer) => layer.items.any((s) => s is TextItem));

  bool get needsGroupFormat => layers.any((l) => l.needsGroupFormat);

  /// The oldest format that keeps everything of this document.
  int get formatVersion => needsGroupFormat
      ? kProjectFormatVersion
      : hasText
      ? kTextFormatVersion
      : needsProtectedFormat
      ? kImageFormatVersion
      : kVectorFormatVersion;

  /// Whether older builds would show this project wrongly or lose settings by
  /// saving it.
  bool get needsProtectedFormat =>
      needsGroupFormat ||
      hasText ||
      hasRaster ||
      layers.any(
        (l) =>
            l.blendMode != LayerBlendMode.normal ||
            l.alphaLock ||
            l.strokes.any((s) => s.atop),
      );

  /// Unique images by hash.
  Map<String, RasterAsset> get rasterAssets => {
    for (final item in rasterItems) item.asset.hash: item.asset,
  };

  /// Pixels counted against [rasterPixelBudget].
  int get rasterPixels =>
      {for (final item in rasterItems) item.asset.hash: item.pixelCount}.values
          .fold(0, (sum, pixels) => sum + pixels);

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

  /// Whether [layer] and all groups around it are visible.
  bool isShown(SketchLayer layer) =>
      layer.visible &&
      LayerTree.ancestors(layers, layer).every((group) => group.visible);

  /// Whether [layer] or a group around it is locked.
  bool isLocked(SketchLayer layer) =>
      layer.locked ||
      LayerTree.ancestors(layers, layer).any((group) => group.locked);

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
      'version': formatVersion,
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

  /// [toJson] with the images embedded, for self-contained files. A missing
  /// image throws when [requireAll] is set and is left out otherwise.
  Future<Map<String, dynamic>> toPortableJson({bool requireAll = true}) async {
    final json = toJson();
    final assets = <String, String>{};
    for (final asset in rasterAssets.values) {
      final bytes = await asset.read();
      if (bytes != null) {
        assets[asset.hash] = base64Encode(bytes);
      } else if (requireAll) {
        throw StateError('Image ${asset.hash} is missing');
      }
    }
    if (assets.isNotEmpty) json['assets'] = assets;
    return json;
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
    RasterAsset Function(String hash)? resolveAsset,
  }) {
    final assets = _embeddedAssets(json['assets']);
    RasterAsset resolve(String hash) =>
        assets[hash] ??= resolveAsset?.call(hash) ?? RasterAsset(hash);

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
              resolveAsset: resolve,
            ),
          );
        } catch (error) {
          debugPrint('Skipping corrupt layer: $error');
        }
      }
    }

    // v1: a single flat stroke list at the document root.
    if (parsedLayers.every((layer) => layer.isGroup)) {
      parsedLayers.clear();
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
      layers: List<SketchLayer>.unmodifiable(LayerTree.repaired(parsedLayers)),
      activeLayerId: active,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }
}

Map<String, RasterAsset> _embeddedAssets(Object? raw) {
  final assets = <String, RasterAsset>{};
  if (raw is! Map) return assets;
  for (final entry in raw.entries) {
    try {
      final bytes = base64Decode(entry.value as String);
      final asset = RasterAsset.fromBytes(bytes);
      if (asset.hash == entry.key) assets[asset.hash] = asset;
    } catch (error) {
      debugPrint('Skipping corrupt embedded image: $error');
    }
  }
  return assets;
}

int _int(Object? value, int fallback) {
  if (value is num && value.isFinite) return value.toInt();
  return fallback;
}

DateTime? _date(Object? value) {
  if (value is String) return DateTime.tryParse(value);
  return null;
}
