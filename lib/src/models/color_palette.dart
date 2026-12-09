import 'dart:ui';

import 'package:flutter/foundation.dart';

/// A named collection of color swatches.
@immutable
class ColorPalette {
  const ColorPalette({
    required this.id,
    required this.name,
    required this.colors,
    this.isBuiltIn = false,
  });

  final String id;
  final String name;
  final List<Color> colors;
  final bool isBuiltIn;

  ColorPalette copyWith({
    String? id,
    String? name,
    List<Color>? colors,
    bool? isBuiltIn,
  }) {
    return ColorPalette(
      id: id ?? this.id,
      name: name ?? this.name,
      colors: colors ?? this.colors,
      isBuiltIn: isBuiltIn ?? this.isBuiltIn,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'colors': colors.map((c) => c.toARGB32()).toList(growable: false),
    };
  }

  static ColorPalette? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    if (id is! String || id.trim().isEmpty) return null;
    if (name is! String || name.trim().isEmpty) return null;

    final colors = <Color>[];
    final rawColors = json['colors'];
    if (rawColors is List) {
      for (final item in rawColors) {
        if (item is num) {
          colors.add(_opaqueColor(Color(item.toInt())));
        }
      }
    }

    return ColorPalette(
      id: id,
      name: name.trim(),
      colors: List<Color>.unmodifiable(colors),
      isBuiltIn: false,
    );
  }
}

/// Starter palettes available out of the box.
const List<ColorPalette> builtInColorPalettes = [
  ColorPalette(
    id: 'basic',
    name: 'Basic',
    isBuiltIn: true,
    colors: [
      Color(0xFF1C1C1E),
      Color(0xFFFFFFFF),
      Color(0xFFFF3B30),
      Color(0xFFFF9500),
      Color(0xFFFFCC00),
      Color(0xFF34C759),
      Color(0xFF00C7BE),
      Color(0xFF007AFF),
      Color(0xFF5856D6),
      Color(0xFFAF52DE),
      Color(0xFFFF2D55),
      Color(0xFF8E8E93),
    ],
  ),
  ColorPalette(
    id: 'pastel',
    name: 'Pastel',
    isBuiltIn: true,
    colors: [
      Color(0xFFFFB3BA),
      Color(0xFFFFDFBA),
      Color(0xFFFFFFBA),
      Color(0xFFBAFFC9),
      Color(0xFFBAE1FF),
      Color(0xFFE0BBE4),
      Color(0xFFFEC8D8),
      Color(0xFFD4F0F0),
      Color(0xFFF6EAC2),
      Color(0xFFE2F0CB),
    ],
  ),
  ColorPalette(
    id: 'sketching',
    name: 'Sketching',
    isBuiltIn: true,
    colors: [
      Color(0xFF000000),
      Color(0xFF2C2C2E),
      Color(0xFF48484A),
      Color(0xFF636366),
      Color(0xFF8E8E93),
      Color(0xFFAEAEB2),
      Color(0xFFD1D1D6),
      Color(0xFFF2F2F7),
      Color(0xFF5C4033),
      Color(0xFF8B6F4E),
    ],
  ),
];

/// Persisted user favorites and custom color palettes.
@immutable
class ColorPaletteState {
  const ColorPaletteState({
    required this.favoriteColors,
    required this.customPalettes,
    required this.selectedPaletteId,
  });

  static const int maxFavorites = 24;

  final List<Color> favoriteColors;
  final List<ColorPalette> customPalettes;
  final String selectedPaletteId;

  static ColorPaletteState defaults() {
    return const ColorPaletteState(
      favoriteColors: [],
      customPalettes: [],
      selectedPaletteId: 'basic',
    );
  }

  List<ColorPalette> get allPalettes => [
    ...builtInColorPalettes,
    ...customPalettes,
  ];

  ColorPalette get activePalette {
    for (final palette in allPalettes) {
      if (palette.id == selectedPaletteId) return palette;
    }
    return builtInColorPalettes.first;
  }

  bool isFavorite(Color color) {
    final target = _opaqueColor(color).toARGB32();
    return favoriteColors.any((c) => c.toARGB32() == target);
  }

  ColorPaletteState copyWith({
    List<Color>? favoriteColors,
    List<ColorPalette>? customPalettes,
    String? selectedPaletteId,
  }) {
    return ColorPaletteState(
      favoriteColors: favoriteColors ?? this.favoriteColors,
      customPalettes: customPalettes ?? this.customPalettes,
      selectedPaletteId: selectedPaletteId ?? this.selectedPaletteId,
    );
  }

  ColorPaletteState addFavorite(Color color) {
    final opaque = _opaqueColor(color);
    final next = [
      opaque,
      ...favoriteColors.where((c) => c.toARGB32() != opaque.toARGB32()),
    ];
    return copyWith(
      favoriteColors: next.take(maxFavorites).toList(growable: false),
    );
  }

  ColorPaletteState removeFavorite(Color color) {
    final target = _opaqueColor(color).toARGB32();
    final next = favoriteColors
        .where((c) => c.toARGB32() != target)
        .toList(growable: false);
    return copyWith(favoriteColors: next);
  }

  ColorPaletteState toggleFavorite(Color color) {
    return isFavorite(color) ? removeFavorite(color) : addFavorite(color);
  }

  ColorPaletteState selectPalette(String id) {
    if (allPalettes.any((p) => p.id == id)) {
      return copyWith(selectedPaletteId: id);
    }
    return this;
  }

  ColorPaletteState createPalette(
    String id,
    String name, {
    List<Color> initialColors = const [],
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return this;
    final palette = ColorPalette(
      id: id,
      name: trimmed,
      colors: List<Color>.unmodifiable(initialColors.map(_opaqueColor)),
      isBuiltIn: false,
    );
    return copyWith(
      customPalettes: [...customPalettes, palette],
      selectedPaletteId: id,
    );
  }

  ColorPaletteState renamePalette(String id, String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return this;
    final next = customPalettes
        .map((p) => p.id == id ? p.copyWith(name: trimmed) : p)
        .toList(growable: false);
    return copyWith(customPalettes: next);
  }

  ColorPaletteState deletePalette(String id) {
    final next = customPalettes
        .where((p) => p.id != id)
        .toList(growable: false);
    final nextSelected = selectedPaletteId == id
        ? builtInColorPalettes.first.id
        : selectedPaletteId;
    return copyWith(customPalettes: next, selectedPaletteId: nextSelected);
  }

  ColorPaletteState addColorToPalette(String id, Color color) {
    final opaque = _opaqueColor(color);
    final next = customPalettes
        .map((p) {
          if (p.id != id) return p;
          if (p.colors.any((c) => c.toARGB32() == opaque.toARGB32())) return p;
          return p.copyWith(
            colors: List<Color>.unmodifiable([...p.colors, opaque]),
          );
        })
        .toList(growable: false);
    return copyWith(customPalettes: next);
  }

  ColorPaletteState removeColorFromPalette(String id, Color color) {
    final target = _opaqueColor(color).toARGB32();
    final next = customPalettes
        .map((p) {
          if (p.id != id) return p;
          return p.copyWith(
            colors: List<Color>.unmodifiable(
              p.colors.where((c) => c.toARGB32() != target),
            ),
          );
        })
        .toList(growable: false);
    return copyWith(customPalettes: next);
  }

  Map<String, dynamic> toJson() {
    return {
      'version': 1,
      'selectedPaletteId': selectedPaletteId,
      'favoriteColors': favoriteColors
          .map((c) => c.toARGB32())
          .toList(growable: false),
      'customPalettes': customPalettes
          .map((p) => p.toJson())
          .toList(growable: false),
    };
  }

  factory ColorPaletteState.fromJson(Map<String, dynamic> json) {
    final base = defaults();

    final favorites = <Color>[];
    final rawFavs = json['favoriteColors'];
    if (rawFavs is List) {
      final seen = <int>{};
      for (final raw in rawFavs) {
        if (raw is num) {
          final c = _opaqueColor(Color(raw.toInt()));
          if (seen.add(c.toARGB32())) {
            favorites.add(c);
          }
        }
      }
    }

    final custom = <ColorPalette>[];
    final rawPalettes = json['customPalettes'];
    if (rawPalettes is List) {
      for (final raw in rawPalettes) {
        if (raw is Map) {
          final parsed = ColorPalette.fromJson(Map<String, dynamic>.from(raw));
          if (parsed != null) custom.add(parsed);
        }
      }
    }

    final rawSelected = json['selectedPaletteId'];
    final selected = rawSelected is String ? rawSelected : base.selectedPaletteId;
    final state = ColorPaletteState(
      favoriteColors: favorites.take(maxFavorites).toList(growable: false),
      customPalettes: custom,
      selectedPaletteId: selected,
    );
    return state.allPalettes.any((p) => p.id == selected)
        ? state
        : state.copyWith(selectedPaletteId: base.selectedPaletteId);
  }
}

Color _opaqueColor(Color color) {
  return Color(0xFF000000 | (color.toARGB32() & 0x00FFFFFF));
}
