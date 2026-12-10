import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// Every tool that can be selected in the editor.
///
/// Brush kinds are intentionally data-driven. Adding a brush means extending
/// [BrushSpec.defaults] and the renderer switch, not changing the document
/// model: strokes already persist every property needed to reproduce them.
enum EditorTool {
  pencil,
  ink,
  marker,
  highlighter,
  airbrush,
  pixel,
  eraser,
  eyedropper;

  bool get isBrush => this != eraser && this != eyedropper;

  bool get isEraser => this == eraser;

  bool get isDrawingTool => this != eyedropper;

  /// Whether a brush of this kind benefits from a pressure signal.
  bool get supportsPressure => this != pixel && this != eyedropper;

  /// Whether tilt can meaningfully modulate the brush.
  bool get supportsTilt => this == pencil || this == airbrush || this == ink;

  bool get supportsHardness => this != pixel && this != eyedropper;
}

/// Serialized, immutable parameters of a single brush.
@immutable
class BrushSpec {
  const BrushSpec({
    required this.tool,
    required this.size,
    required this.opacity,
    required this.hardness,
    required this.smoothing,
    required this.spacing,
    required this.pressureEnabled,
    required this.tiltEnabled,
    required this.color,
  });

  final EditorTool tool;

  /// Diameter in document pixels.
  final double size;

  /// 0..1. Group opacity of a whole stroke, not of every segment.
  final double opacity;

  /// 0..1. 1 = crisp edge, 0 = very soft.
  final double hardness;

  /// 0..1 input stabilization. Higher values lag slightly but remove jitter.
  final double smoothing;

  /// Distance between generated samples as a fraction of [size].
  final double spacing;

  final bool pressureEnabled;
  final bool tiltEnabled;
  final Color color;

  static const double minSize = 1;
  static const double maxSize = 300;

  BrushSpec copyWith({
    EditorTool? tool,
    double? size,
    double? opacity,
    double? hardness,
    double? smoothing,
    double? spacing,
    bool? pressureEnabled,
    bool? tiltEnabled,
    Color? color,
  }) {
    return BrushSpec(
      tool: tool ?? this.tool,
      size: (size ?? this.size).clamp(minSize, maxSize).toDouble(),
      opacity: (opacity ?? this.opacity).clamp(0.01, 1.0).toDouble(),
      hardness: (hardness ?? this.hardness).clamp(0.0, 1.0).toDouble(),
      smoothing: (smoothing ?? this.smoothing).clamp(0.0, 1.0).toDouble(),
      spacing: (spacing ?? this.spacing).clamp(0.03, 2.0).toDouble(),
      pressureEnabled: pressureEnabled ?? this.pressureEnabled,
      tiltEnabled: tiltEnabled ?? this.tiltEnabled,
      color: color ?? this.color,
    );
  }

  /// Stable key used to de-duplicate recent brushes. Geometry, opacity and
  /// colour are all part of the identity.
  String get signature {
    return [
      tool.name,
      size.toStringAsFixed(2),
      opacity.toStringAsFixed(3),
      hardness.toStringAsFixed(3),
      smoothing.toStringAsFixed(3),
      spacing.toStringAsFixed(3),
      pressureEnabled ? 'p' : '-',
      tiltEnabled ? 't' : '-',
      color.toARGB32(),
    ].join(':');
  }

  Map<String, dynamic> toJson() {
    return {
      'tool': tool.name,
      'size': size,
      'opacity': opacity,
      'hardness': hardness,
      'smoothing': smoothing,
      'spacing': spacing,
      'pressure': pressureEnabled,
      'tilt': tiltEnabled,
      'color': color.toARGB32(),
    };
  }

  factory BrushSpec.fromJson(Map<String, dynamic> json) {
    final tool = _toolFromName(json['tool'] as String?, EditorTool.ink);
    final fallback = defaults(tool);
    return BrushSpec(
      tool: tool,
      size: _double(json['size'], fallback.size),
      opacity: _double(json['opacity'], fallback.opacity),
      hardness: _double(json['hardness'], fallback.hardness),
      smoothing: _double(json['smoothing'], fallback.smoothing),
      spacing: _double(json['spacing'], fallback.spacing),
      pressureEnabled: json['pressure'] as bool? ?? fallback.pressureEnabled,
      tiltEnabled: json['tilt'] as bool? ?? fallback.tiltEnabled,
      color: _color(json['color'], fallback.color),
    ).copyWith();
  }

  static BrushSpec defaults(EditorTool tool) {
    return switch (tool) {
      EditorTool.pencil => const BrushSpec(
        tool: EditorTool.pencil,
        size: 3,
        opacity: 0.82,
        hardness: 0.55,
        smoothing: 0,
        spacing: 0.2,
        pressureEnabled: true,
        tiltEnabled: true,
        color: Color(0xFF1C1C1E),
      ),
      EditorTool.ink => const BrushSpec(
        tool: EditorTool.ink,
        size: 5,
        opacity: 1,
        hardness: 1,
        smoothing: 0,
        spacing: 0.1,
        pressureEnabled: true,
        tiltEnabled: true,
        color: Color(0xFF1C1C1E),
      ),
      EditorTool.marker => const BrushSpec(
        tool: EditorTool.marker,
        size: 20,
        opacity: 0.78,
        hardness: 0.92,
        smoothing: 0,
        spacing: 0.08,
        pressureEnabled: false,
        tiltEnabled: false,
        color: Color(0xFFFF3B30),
      ),
      EditorTool.highlighter => const BrushSpec(
        tool: EditorTool.highlighter,
        size: 32,
        opacity: 0.32,
        hardness: 0.8,
        smoothing: 0,
        spacing: 0.08,
        pressureEnabled: false,
        tiltEnabled: false,
        color: Color(0xFFFFCC00),
      ),
      EditorTool.airbrush => const BrushSpec(
        tool: EditorTool.airbrush,
        size: 46,
        opacity: 0.28,
        hardness: 0.1,
        smoothing: 0,
        spacing: 0.06,
        pressureEnabled: true,
        tiltEnabled: true,
        color: Color(0xFF007AFF),
      ),
      EditorTool.pixel => const BrushSpec(
        tool: EditorTool.pixel,
        size: 8,
        opacity: 1,
        hardness: 1,
        smoothing: 0,
        spacing: 0.5,
        pressureEnabled: false,
        tiltEnabled: false,
        color: Color(0xFF1C1C1E),
      ),
      EditorTool.eraser => const BrushSpec(
        tool: EditorTool.eraser,
        size: 26,
        opacity: 1,
        hardness: 0.9,
        smoothing: 0,
        spacing: 0.08,
        pressureEnabled: true,
        tiltEnabled: false,
        color: Color(0xFF000000),
      ),
      EditorTool.eyedropper => const BrushSpec(
        tool: EditorTool.eyedropper,
        size: 1,
        opacity: 1,
        hardness: 1,
        smoothing: 0,
        spacing: 0.1,
        pressureEnabled: false,
        tiltEnabled: false,
        color: Color(0xFF1C1C1E),
      ),
    };
  }
}

/// A named starting point shown in the brush panel.
@immutable
class BrushPreset {
  const BrushPreset({
    required this.id,
    required this.label,
    required this.spec,
  });

  final String id;

  /// English fallback, localized by the UI when a known id exists.
  final String label;
  final BrushSpec spec;
}

/// Built-in presets. They cover the same engines as the tool rail, but with
/// useful alternate settings (fine vs bold ink, hard vs soft pencil, ...).
final List<BrushPreset> builtInBrushPresets = [
  BrushPreset(
    id: 'pencil_soft',
    label: 'Soft pencil',
    spec: BrushSpec.defaults(EditorTool.pencil),
  ),
  BrushPreset(
    id: 'pencil_hard',
    label: 'Hard pencil',
    spec: BrushSpec.defaults(EditorTool.pencil)
        .copyWith(size: 2, opacity: 0.95, hardness: 0.95),
  ),
  BrushPreset(
    id: 'ink_fine',
    label: 'Fine ink',
    spec: BrushSpec.defaults(EditorTool.ink).copyWith(size: 2.5),
  ),
  BrushPreset(
    id: 'ink_bold',
    label: 'Bold ink',
    spec: BrushSpec.defaults(EditorTool.ink).copyWith(size: 11),
  ),
  BrushPreset(
    id: 'marker_broad',
    label: 'Broad marker',
    spec: BrushSpec.defaults(EditorTool.marker).copyWith(size: 28),
  ),
  BrushPreset(
    id: 'highlighter',
    label: 'Highlighter',
    spec: BrushSpec.defaults(EditorTool.highlighter),
  ),
  BrushPreset(
    id: 'airbrush_soft',
    label: 'Soft airbrush',
    spec: BrushSpec.defaults(EditorTool.airbrush),
  ),
  BrushPreset(
    id: 'pixel',
    label: 'Pixel brush',
    spec: BrushSpec.defaults(EditorTool.pixel),
  ),
];

/// Settings of the geometric shapes tool.
@immutable
class ShapeSettings {
  const ShapeSettings({this.width = 5, this.fill = false, this.fillColor});

  /// Outline width in document pixels.
  final double width;
  final bool fill;

  /// Null fills with the outline colour.
  final Color? fillColor;

  ShapeSettings copyWith({double? width, bool? fill}) {
    return ShapeSettings(
      width: (width ?? this.width)
          .clamp(BrushSpec.minSize, BrushSpec.maxSize)
          .toDouble(),
      fill: fill ?? this.fill,
      fillColor: fillColor,
    );
  }

  ShapeSettings withFillColor(Color? color) {
    return ShapeSettings(width: width, fill: fill, fillColor: color);
  }

  Map<String, dynamic> toJson() {
    return {'width': width, 'fill': fill, 'fillColor': fillColor?.toARGB32()};
  }

  factory ShapeSettings.fromJson(Object? json) {
    if (json is! Map) return const ShapeSettings();
    final color = json['fillColor'];
    return ShapeSettings(
      fill: json['fill'] == true,
      fillColor: color is num ? Color(color.toInt()) : null,
    ).copyWith(width: _double(json['width'], 5));
  }
}

/// Settings of the bucket fill tool.
@immutable
class FillSettings {
  const FillSettings({
    this.tolerance = 12,
    this.gap = 0,
    this.sampleAll = true,
  });

  static const int maxGap = 8;

  /// Colour tolerance 0..100.
  final double tolerance;

  /// Gap closing radius in canvas pixels.
  final int gap;

  /// Take boundaries from all visible layers instead of the active one.
  final bool sampleAll;

  FillSettings copyWith({double? tolerance, int? gap, bool? sampleAll}) {
    return FillSettings(
      tolerance: (tolerance ?? this.tolerance).clamp(0.0, 100.0).toDouble(),
      gap: (gap ?? this.gap).clamp(0, maxGap),
      sampleAll: sampleAll ?? this.sampleAll,
    );
  }

  Map<String, dynamic> toJson() {
    return {'tolerance': tolerance, 'gap': gap, 'sampleAll': sampleAll};
  }

  factory FillSettings.fromJson(Object? json) {
    if (json is! Map) return const FillSettings();
    return const FillSettings().copyWith(
      tolerance: _double(json['tolerance'], 12),
      gap: _double(json['gap'], 0).round(),
      sampleAll: json['sampleAll'] != false,
    );
  }
}

/// Persisted brush configuration shared by all projects.
@immutable
class BrushState {
  const BrushState({
    required this.specs,
    required this.recentColors,
    required this.recentBrushes,
    this.stabilization = 0,
    this.shapes = const ShapeSettings(),
    this.fill = const FillSettings(),
  });

  static const int maxRecentColors = 20;

  /// Input stabilization 0..100 for drawing brushes; 0 follows the pointer.
  final double stabilization;
  final ShapeSettings shapes;
  final FillSettings fill;

  final Map<EditorTool, BrushSpec> specs;
  final List<Color> recentColors;
  final List<BrushSpec> recentBrushes;

  static BrushState defaults() {
    return BrushState(
      specs: {
        for (final tool in EditorTool.values) tool: BrushSpec.defaults(tool),
      },
      recentColors: const [
        Color(0xFF1C1C1E),
        Color(0xFFFF3B30),
        Color(0xFF007AFF),
        Color(0xFF34C759),
        Color(0xFFFFCC00),
      ],
      recentBrushes: const [],
    );
  }

  BrushSpec specFor(EditorTool tool) {
    return specs[tool] ?? BrushSpec.defaults(tool);
  }

  BrushState copyWith({
    Map<EditorTool, BrushSpec>? specs,
    List<Color>? recentColors,
    List<BrushSpec>? recentBrushes,
    double? stabilization,
    ShapeSettings? shapes,
    FillSettings? fill,
  }) {
    return BrushState(
      stabilization: (stabilization ?? this.stabilization)
          .clamp(0.0, 100.0)
          .toDouble(),
      shapes: shapes ?? this.shapes,
      fill: fill ?? this.fill,
      specs: specs ?? this.specs,
      recentColors: recentColors ?? this.recentColors,
      recentBrushes: recentBrushes ?? this.recentBrushes,
    );
  }

  BrushState withSpec(BrushSpec spec) {
    return copyWith(specs: {...specs, spec.tool: spec});
  }

  BrushState withRecentColor(Color color) {
    final opaque = Color(0xFF000000 | (color.toARGB32() & 0x00FFFFFF));
    final next = [
      opaque,
      ...recentColors.where((item) => item.toARGB32() != opaque.toARGB32()),
    ];
    return copyWith(
      recentColors: next.take(maxRecentColors).toList(growable: false),
    );
  }

  BrushState withRecentBrush(BrushSpec spec) {
    final next = [
      spec,
      ...recentBrushes.where((item) => item.signature != spec.signature),
    ];
    return copyWith(recentBrushes: next.take(10).toList(growable: false));
  }

  Map<String, dynamic> toJson() {
    return {
      'version': 1,
      'stabilization': stabilization,
      'shapes': shapes.toJson(),
      'fill': fill.toJson(),
      'specs': {
        for (final entry in specs.entries) entry.key.name: entry.value.toJson(),
      },
      'recentColors': recentColors.map((color) => color.toARGB32()).toList(),
      'recentBrushes': recentBrushes
          .map((brush) => brush.toJson())
          .toList(growable: false),
    };
  }

  factory BrushState.fromJson(Map<String, dynamic> json) {
    final base = defaults();
    final rawSpecs = json['specs'];
    final specs = <EditorTool, BrushSpec>{};

    for (final tool in EditorTool.values) {
      specs[tool] = base.specFor(tool);
    }

    if (rawSpecs is Map) {
      for (final entry in rawSpecs.entries) {
        final tool = _toolFromName(entry.key.toString(), EditorTool.ink);
        final raw = entry.value;
        if (raw is Map) {
          try {
            final parsed = BrushSpec.fromJson(Map<String, dynamic>.from(raw));
            specs[tool] = parsed.copyWith(tool: tool);
          } catch (error) {
            debugPrint('Skipping invalid brush settings for $tool: $error');
          }
        }
      }
    }

    final colors = <Color>[];
    final rawColors = json['recentColors'];
    if (rawColors is List) {
      for (final raw in rawColors) {
        if (raw is num) colors.add(Color(raw.toInt()));
      }
    }

    final brushes = <BrushSpec>[];
    final rawBrushes = json['recentBrushes'];
    if (rawBrushes is List) {
      for (final raw in rawBrushes) {
        if (raw is Map) {
          try {
            brushes.add(BrushSpec.fromJson(Map<String, dynamic>.from(raw)));
          } catch (error) {
            debugPrint('Skipping invalid recent brush: $error');
          }
        }
      }
    }

    return BrushState(
      specs: specs,
      recentColors: colors.isEmpty
          ? base.recentColors
          : colors.take(maxRecentColors).toList(growable: false),
      recentBrushes: brushes,
      stabilization: _double(
        json['stabilization'],
        0,
      ).clamp(0.0, 100.0).toDouble(),
      shapes: ShapeSettings.fromJson(json['shapes']),
      fill: FillSettings.fromJson(json['fill']),
    );
  }
}

EditorTool _toolFromName(String? name, EditorTool fallback) {
  return switch (name) {
    'pen' => EditorTool.ink,
    'pencil' => EditorTool.pencil,
    'ink' => EditorTool.ink,
    'marker' => EditorTool.marker,
    'highlighter' => EditorTool.highlighter,
    'airbrush' => EditorTool.airbrush,
    'pixel' => EditorTool.pixel,
    'eraser' => EditorTool.eraser,
    'eyedropper' => EditorTool.eyedropper,
    _ => fallback,
  };
}

double _double(Object? value, double fallback) {
  final number = value is num ? value.toDouble() : null;
  return number == null || !number.isFinite ? fallback : number;
}

Color _color(Object? value, Color fallback) {
  if (value is num) return Color(value.toInt());
  return fallback;
}

/// Deterministic pseudo-random generator used by airbrush/pencil textures.
/// Keeping our own generator makes stroke rendering identical after a reload.
class StrokeRandom {
  StrokeRandom(int seed) : _state = seed == 0 ? 1 : seed & 0x7fffffff;

  int _state;

  int get state => _state;
  void restoreState(int s) => _state = s == 0 ? 1 : s & 0x7fffffff;

  StrokeRandom clone() {
    final copy = StrokeRandom(1);
    copy._state = _state;
    return copy;
  }

  double next() {
    _state = (_state * 1103515245 + 12345) & 0x7fffffff;
    return _state / 0x7fffffff;
  }

  double range(double min, double max) => min + (max - min) * next();

  /// Approximately normal distribution in [-1, 1] without dart:math Random.
  double signed() {
    final value = next() + next() - 1;
    return value.clamp(-1.0, 1.0).toDouble();
  }

  static int seedFrom(Offset point) {
    return (point.dx * 73856093).round() ^
        (point.dy * 19349663).round() ^
        (math.pi * 1000003).round();
  }
}
