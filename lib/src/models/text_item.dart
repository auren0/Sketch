import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'boxed_item.dart';
import 'stroke.dart';
import 'text_coverage.dart';

const int kMaxTextLength = 5000;

/// Bundled fonts only, so a text looks the same on every device. All cover
/// Latin and Cyrillic. Italics are separate families, to pick the file
/// explicitly instead of relying on style matching.
enum TextFont {
  montserrat('Montserrat', 'Montserrat', 'MontserratItalic'),
  raleway('Raleway', 'Raleway', 'RalewayItalic'),
  robotoMono('Roboto Mono', 'RobotoMono', 'RobotoMonoItalic'),
  lora('Lora', 'Lora', 'LoraItalic'),

  /// Has no italic file; it is slanted while painting.
  caveat('Caveat', 'Caveat', null);

  const TextFont(this.label, this.family, this.italicFamily);

  final String label;
  final String family;
  final String? italicFamily;
}

/// Whether the bundled fonts can draw [rune].
bool isSupportedRune(int rune) {
  if (rune == 0x0A) return true;
  var low = 0;
  var high = kTextCoverage.length ~/ 2 - 1;
  while (low <= high) {
    final middle = (low + high) ~/ 2;
    if (rune < kTextCoverage[middle * 2]) {
      high = middle - 1;
    } else if (rune > kTextCoverage[middle * 2 + 1]) {
      low = middle + 1;
    } else {
      return true;
    }
  }
  return false;
}

/// Everything about a text except its content and placement.
@immutable
class TextLook {
  const TextLook({
    this.font = TextFont.montserrat,
    this.size = 64,
    this.color = const Color(0xFF000000),
    this.bold = false,
    this.italic = false,
    this.align = TextAlign.left,
    this.lineHeight = 1.2,
    this.letterSpacing = 0,
  });

  static const double minSize = 4;
  static const double maxSize = 1000;
  static const double minLineHeight = 0.8;
  static const double maxLineHeight = 3;
  static const double minLetterSpacing = -10;
  static const double maxLetterSpacing = 50;

  final TextFont font;

  /// Font size in document pixels.
  final double size;
  final Color color;
  final bool bold;
  final bool italic;

  /// Left, center or right.
  final TextAlign align;

  /// Line height as a multiple of [size].
  final double lineHeight;
  final double letterSpacing;

  TextLook copyWith({
    TextFont? font,
    double? size,
    Color? color,
    bool? bold,
    bool? italic,
    TextAlign? align,
    double? lineHeight,
    double? letterSpacing,
  }) => TextLook(
    font: font ?? this.font,
    size: size ?? this.size,
    color: color ?? this.color,
    bold: bold ?? this.bold,
    italic: italic ?? this.italic,
    align: align ?? this.align,
    lineHeight: lineHeight ?? this.lineHeight,
    letterSpacing: letterSpacing ?? this.letterSpacing,
  );

  /// The Flutter style of this look, also used by the text editor.
  TextStyle get style {
    final slanted = italic ? font.italicFamily : null;
    return TextStyle(
      inherit: false,
      fontFamily: slanted ?? font.family,
      // Covers every supported rune, so no system font is ever used.
      fontFamilyFallback: [
        if (slanted != null) 'MontserratItalic',
        'Montserrat',
      ],
      fontSize: size,
      height: lineHeight,
      letterSpacing: letterSpacing,
      color: color,
      fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
      // The variable files; the static ones ignore it.
      fontVariations: [FontVariation('wght', bold ? 700 : 400)],
      textBaseline: TextBaseline.alphabetic,
    );
  }

  bool get fakeItalic => italic && font.italicFamily == null;

  @override
  bool operator ==(Object other) =>
      other is TextLook &&
      other.font == font &&
      other.size == size &&
      other.color == color &&
      other.bold == bold &&
      other.italic == italic &&
      other.align == align &&
      other.lineHeight == lineHeight &&
      other.letterSpacing == letterSpacing;

  @override
  int get hashCode => Object.hash(
    font,
    size,
    color,
    bold,
    italic,
    align,
    lineHeight,
    letterSpacing,
  );
}

/// An editable text in a layer, painted as vector glyphs at any scale.
class TextItem extends BoxedItem {
  TextItem({
    required super.id,
    required this.text,
    required this.look,
    required this.center,
    super.scaleX,
    super.scaleY,
    super.rotation,
    super.atop,
  }) : super(color: look.color);

  static const String type = 'text';

  final String text;
  final TextLook look;

  @override
  final Offset center;

  /// Laid out once; items are immutable.
  late final TextPainter painter = _layout();

  TextPainter _layout() {
    final drawable = String.fromCharCodes([
      for (final rune in text.runes) isSupportedRune(rune) ? rune : 0x3F,
    ]);
    final style = look.style;
    return TextPainter(
      text: TextSpan(text: drawable, style: style),
      textAlign: look.align,
      textDirection: TextDirection.ltr,
      // Even lines, whatever glyphs they hold.
      strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
    )..layout();
  }

  @override
  Size get boxSize => painter.size;

  /// Italics and tall scripts reach outside the layout box.
  @override
  double get inkMargin => look.size * 0.35;

  /// -1, 0 or 1: the side that stays put when the content changes.
  static int _side(TextAlign align) => switch (align) {
    TextAlign.center => 0,
    TextAlign.right || TextAlign.end => 1,
    _ => -1,
  };

  /// A new text whose aligned side and first line are at [point].
  factory TextItem.at(
    Offset point, {
    required String text,
    required TextLook look,
    String? id,
  }) {
    final item = TextItem(
      id: id ?? newStrokeId(),
      text: text,
      look: look,
      center: Offset.zero,
    );
    final size = item.boxSize;
    return item.copyWith(
      center:
          point +
          Offset(
            -_side(look.align) * size.width / 2,
            size.height / 2 - look.size * look.lineHeight / 2,
          ),
    );
  }

  /// New content or style; the top edge and the aligned side stay in place.
  TextItem edited(String text, TextLook look) {
    final next = copyWith(text: text, look: look);
    final side = _side(look.align);
    Offset anchor(Size size) {
      final x = side * size.width / 2 * scaleX;
      final y = -size.height / 2 * scaleY;
      final cos = math.cos(rotation);
      final sin = math.sin(rotation);
      return Offset(x * cos - y * sin, x * sin + y * cos);
    }

    return next.copyWith(
      center: center + anchor(boxSize) - anchor(next.boxSize),
    );
  }

  /// [size] and [points] mean nothing for a text.
  @override
  TextItem copyWith({
    String? id,
    double? size,
    List<StrokePoint>? points,
    bool? atop,
    String? text,
    TextLook? look,
    Offset? center,
    double? scaleX,
    double? scaleY,
    double? rotation,
  }) => TextItem(
    id: id ?? this.id,
    text: text ?? this.text,
    look: look ?? this.look,
    center: center ?? this.center,
    scaleX: scaleX ?? this.scaleX,
    scaleY: scaleY ?? this.scaleY,
    rotation: rotation ?? this.rotation,
    atop: atop ?? this.atop,
  );

  @override
  TextItem placed({
    required Offset center,
    required double scaleX,
    required double scaleY,
    required double rotation,
  }) => copyWith(
    center: center,
    scaleX: scaleX,
    scaleY: scaleY,
    rotation: rotation,
  );

  @override
  Map<String, dynamic> toJson() => {
    'type': type,
    'id': id,
    'text': text,
    'font': look.font.name,
    'size': look.size,
    'color': look.color.toARGB32(),
    if (look.bold) 'bold': true,
    if (look.italic) 'italic': true,
    if (look.align != TextAlign.left) 'align': look.align.name,
    'lh': look.lineHeight,
    if (look.letterSpacing != 0) 'ls': look.letterSpacing,
    'x': center.dx,
    'y': center.dy,
    'sx': scaleX,
    'sy': scaleY,
    'r': rotation,
    if (atop) 'atop': true,
  };

  factory TextItem.fromJson(Map<String, dynamic> json) {
    final text = json['text'];
    if (text is! String || text.isEmpty) {
      throw const FormatException('Invalid text item');
    }
    double number(String key, double fallback) {
      final value = json[key];
      return value is num && value.isFinite ? value.toDouble() : fallback;
    }

    double scale(String key) {
      final value = number(key, 1);
      return value == 0 ? 1 : value;
    }

    final color = json['color'];
    return TextItem(
      id: json['id'] as String? ?? newStrokeId(),
      text: text.substring(0, math.min(text.length, kMaxTextLength)),
      look: TextLook(
        font: TextFont.values.firstWhere(
          (font) => font.name == json['font'],
          orElse: () => TextFont.montserrat,
        ),
        size: number('size', 64).clamp(TextLook.minSize, TextLook.maxSize),
        color: Color(color is num ? color.toInt() : 0xFF000000),
        bold: json['bold'] == true,
        italic: json['italic'] == true,
        align: switch (json['align']) {
          'center' => TextAlign.center,
          'right' => TextAlign.right,
          _ => TextAlign.left,
        },
        lineHeight: number(
          'lh',
          1.2,
        ).clamp(TextLook.minLineHeight, TextLook.maxLineHeight),
        letterSpacing: number(
          'ls',
          0,
        ).clamp(TextLook.minLetterSpacing, TextLook.maxLetterSpacing),
      ),
      center: Offset(number('x', 0), number('y', 0)),
      scaleX: scale('sx'),
      scaleY: scale('sy'),
      rotation: number('r', 0),
      atop: json['atop'] == true,
    );
  }
}
