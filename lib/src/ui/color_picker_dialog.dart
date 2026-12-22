import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../fluent_icons.dart';
import '../models/color_palette.dart';
import '../models/ids.dart';
import '../strings.dart';

class ColorPickerResult {
  const ColorPickerResult.color(this.color) : pickFromCanvas = false;
  const ColorPickerResult.pickFromCanvas()
    : color = null,
      pickFromCanvas = true;

  final Color? color;
  final bool pickFromCanvas;
}

Future<ColorPickerResult?> showColorPicker(
  BuildContext context, {
  required Color current,
  required List<Color> recentColors,
  ColorPaletteState? paletteState,
  ValueChanged<ColorPaletteState>? onPaletteChanged,
  bool allowCanvasPick = true,
}) {
  return showDialog<ColorPickerResult>(
    context: context,
    builder: (context) => _ColorPickerDialog(
      current: current,
      recentColors: recentColors,
      paletteState: paletteState,
      onPaletteChanged: onPaletteChanged,
      allowCanvasPick: allowCanvasPick,
    ),
  );
}

class _ColorPickerDialog extends StatefulWidget {
  const _ColorPickerDialog({
    required this.current,
    required this.recentColors,
    this.paletteState,
    this.onPaletteChanged,
    this.allowCanvasPick = true,
  });

  final bool allowCanvasPick;
  final Color current;
  final List<Color> recentColors;
  final ColorPaletteState? paletteState;
  final ValueChanged<ColorPaletteState>? onPaletteChanged;

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late HSVColor _hsv;
  late final TextEditingController _hexController;
  late final FocusNode _hexFocus;
  String? _hexError;
  bool _updatingText = false;
  ColorPaletteState? _paletteState;

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(widget.current);
    _hexController = TextEditingController(text: _hexOf(widget.current));
    _hexFocus = FocusNode()..addListener(_onHexFocusChanged);
    _paletteState = widget.paletteState;
  }

  void _updatePalettes(ColorPaletteState next) {
    setState(() => _paletteState = next);
    widget.onPaletteChanged?.call(next);
  }

  void _applyAndClose(Color color) {
    Navigator.pop(context, ColorPickerResult.color(color));
  }

  Future<String?> _promptPaletteName({
    required String title,
    String initial = '',
  }) {
    return showDialog<String>(
      context: context,
      builder: (_) => _PaletteNameDialog(title: title, initial: initial),
    );
  }

  Future<void> _createPalette(AppStrings s) async {
    final palettes = _paletteState;
    if (palettes == null) return;
    final name = await _promptPaletteName(title: s.newPalette);
    if (!mounted || name == null) return;
    _updatePalettes(
      palettes.createPalette(newId(), name, initialColors: [_color]),
    );
  }

  Future<void> _renamePalette(AppStrings s, ColorPalette palette) async {
    final palettes = _paletteState;
    if (palettes == null || palette.isBuiltIn) return;
    final name = await _promptPaletteName(
      title: s.renamePalette,
      initial: palette.name,
    );
    if (!mounted || name == null) return;
    _updatePalettes(palettes.renamePalette(palette.id, name));
  }

  @override
  void dispose() {
    _hexController.dispose();
    _hexFocus
      ..removeListener(_onHexFocusChanged)
      ..dispose();
    super.dispose();
  }

  void _onHexFocusChanged() {
    if (!_hexFocus.hasFocus) {
      _applyHex(_hexController.text, showError: false);
    }
  }

  Color get _color => _hsv.toColor();

  void _setHsv(HSVColor value) {
    setState(() {
      _hsv = value;
      _hexError = null;
      if (!_hexFocus.hasFocus) {
        _updatingText = true;
        _hexController.text = _hexOf(value.toColor());
        _updatingText = false;
      }
    });
  }

  void _applyHex(String raw, {bool showError = true}) {
    if (_updatingText) return;
    final parsed = _parseHex(raw);
    if (parsed == null) {
      if (showError && mounted) setState(() => _hexError = 'invalid');
      return;
    }
    _setHsv(HSVColor.fromColor(parsed));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = AppStrings.of(context);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(FluentIcons.color_24_regular),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      s.colorPicker,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _SaturationValueField(
                hsv: _hsv,
                onChanged: (saturation, value) {
                  _setHsv(_hsv.withSaturation(saturation).withValue(value));
                },
              ),
              const SizedBox(height: 14),
              _HueSlider(
                hue: _hsv.hue,
                onChanged: (hue) => _setHsv(_hsv.withHue(hue)),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: _color,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: theme.colorScheme.outlineVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _hexController,
                      focusNode: _hexFocus,
                      textCapitalization: TextCapitalization.characters,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp(r'[#0-9a-fA-F]'),
                        ),
                        LengthLimitingTextInputFormatter(9),
                      ],
                      decoration: InputDecoration(
                        labelText: s.hex,
                        errorText: _hexError == null ? null : s.invalidHex,
                        suffixIcon: IconButton(
                          tooltip: s.apply,
                          icon: const Icon(FluentIcons.checkmark_24_regular),
                          onPressed: () => _applyHex(_hexController.text),
                        ),
                      ),
                      onSubmitted: _applyHex,
                      onChanged: (value) {
                        if (value.replaceAll('#', '').length >= 6) {
                          _applyHex(value, showError: false);
                        }
                      },
                    ),
                  ),
                ],
              ),
              if (widget.recentColors.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  s.recentColors,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final color in widget.recentColors)
                      _ColorSwatchButton(
                        color: color,
                        selected: color.toARGB32() == _color.toARGB32(),
                        tooltip: _paletteState == null
                            ? s.color
                            : (_paletteState!.isFavorite(color)
                                  ? s.removeFromFavorites
                                  : s.addToFavorites),
                        onTap: () => _applyAndClose(color),
                        onSecondaryAction: _paletteState == null
                            ? null
                            : () => _updatePalettes(
                                _paletteState!.toggleFavorite(color),
                              ),
                      ),
                  ],
                ),
              ],
              if (_paletteState != null) ...[
                const SizedBox(height: 14),
                _FavoritesSection(
                  palettes: _paletteState!,
                  selectedColor: _color,
                  onApplyColor: _applyAndClose,
                  onToggleCurrent: () =>
                      _updatePalettes(_paletteState!.toggleFavorite(_color)),
                  onRemoveFavorite: (c) =>
                      _updatePalettes(_paletteState!.removeFavorite(c)),
                ),
                const SizedBox(height: 14),
                _PalettesSection(
                  palettes: _paletteState!,
                  selectedColor: _color,
                  onSelectPalette: (id) =>
                      _updatePalettes(_paletteState!.selectPalette(id)),
                  onCreatePalette: () => _createPalette(s),
                  onRenamePalette: (p) => _renamePalette(s, p),
                  onDeletePalette: (p) =>
                      _updatePalettes(_paletteState!.deletePalette(p.id)),
                  onAddCurrentColor: (p) => _updatePalettes(
                    _paletteState!.addColorToPalette(p.id, _color),
                  ),
                  onRemoveColor: (p, c) => _updatePalettes(
                    _paletteState!.removeColorFromPalette(p.id, c),
                  ),
                  onApplyColor: _applyAndClose,
                ),
              ],
              const SizedBox(height: 16),
              if (widget.allowCanvasPick)
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.pop(
                      context,
                      const ColorPickerResult.pickFromCanvas(),
                    ),
                    icon: const Icon(FluentIcons.eyedropper_24_regular),
                    label: Text(s.pickFromCanvas),
                  ),
                ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(s.cancel),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () =>
                        Navigator.pop(context, ColorPickerResult.color(_color)),
                    child: Text(s.apply),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _hexOf(Color color) {
    final argb = color.toARGB32();
    return '#${(argb & 0x00FFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  Color? _parseHex(String raw) {
    var value = raw.trim().replaceAll('#', '');
    if (value.length == 3) {
      value = value.split('').map((char) => '$char$char').join();
    }
    if (value.length == 8) value = value.substring(2);
    if (value.length != 6) return null;
    final parsed = int.tryParse(value, radix: 16);
    if (parsed == null) return null;
    return Color(0xFF000000 | parsed);
  }
}

/// Owns its text controller so it lives until the closing animation ends.
class _PaletteNameDialog extends StatefulWidget {
  const _PaletteNameDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_PaletteNameDialog> createState() => _PaletteNameDialogState();
}

class _PaletteNameDialogState extends State<_PaletteNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: s.paletteName),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(s.apply)),
      ],
    );
  }
}

class _SaturationValueField extends StatelessWidget {
  const _SaturationValueField({required this.hsv, required this.onChanged});

  final HSVColor hsv;
  final void Function(double saturation, double value) onChanged;

  @override
  Widget build(BuildContext context) {
    final border = BorderRadius.circular(14);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, 180);

        void update(Offset position) {
          final saturation = (position.dx / size.width).clamp(0.0, 1.0);
          final value = 1 - (position.dy / size.height).clamp(0.0, 1.0);
          onChanged(saturation.toDouble(), value.toDouble());
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanDown: (details) => update(details.localPosition),
          onPanUpdate: (details) => update(details.localPosition),
          child: ClipRRect(
            borderRadius: border,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _SaturationValuePainter(hue: hsv.hue),
                    ),
                  ),
                  Positioned(
                    left: hsv.saturation * size.width - 9,
                    top: (1 - hsv.value) * size.height - 9,
                    child: IgnorePointer(
                      child: Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: hsv.toColor(),
                          border: Border.all(color: Colors.white, width: 2),
                          boxShadow: const [
                            BoxShadow(color: Colors.black45, blurRadius: 3),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SaturationValuePainter extends CustomPainter {
  const _SaturationValuePainter({required this.hue});

  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [Colors.white, HSVColor.fromAHSV(1, hue, 1, 1).toColor()],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_SaturationValuePainter oldDelegate) =>
      oldDelegate.hue != hue;
}

class _HueSlider extends StatelessWidget {
  const _HueSlider({required this.hue, required this.onChanged});

  final double hue;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const height = 26.0;
        final width = constraints.maxWidth;

        void update(Offset position) {
          onChanged((position.dx / width).clamp(0.0, 0.999).toDouble() * 360);
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanDown: (details) => update(details.localPosition),
          onPanUpdate: (details) => update(details.localPosition),
          child: SizedBox(
            height: height,
            width: width,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(height / 2),
                      gradient: const LinearGradient(
                        colors: [
                          Color(0xFFFF0000),
                          Color(0xFFFFFF00),
                          Color(0xFF00FF00),
                          Color(0xFF00FFFF),
                          Color(0xFF0000FF),
                          Color(0xFFFF00FF),
                          Color(0xFFFF0000),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: (hue / 360) * width - 7,
                  child: IgnorePointer(
                    child: Container(
                      width: 14,
                      height: height + 4,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: Colors.black26),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _FavoritesSection extends StatelessWidget {
  const _FavoritesSection({
    required this.palettes,
    required this.selectedColor,
    required this.onApplyColor,
    required this.onToggleCurrent,
    required this.onRemoveFavorite,
  });

  final ColorPaletteState palettes;
  final Color selectedColor;
  final ValueChanged<Color> onApplyColor;
  final VoidCallback onToggleCurrent;
  final ValueChanged<Color> onRemoveFavorite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = AppStrings.of(context);
    final isFav = palettes.isFavorite(selectedColor);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                s.favoriteColors,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: isFav ? s.removeFromFavorites : s.addToFavorites,
              icon: Icon(
                isFav
                    ? FluentIcons.star_24_filled
                    : FluentIcons.star_24_regular,
                size: 20,
                color: isFav ? theme.colorScheme.primary : null,
              ),
              onPressed: onToggleCurrent,
            ),
          ],
        ),
        if (palettes.favoriteColors.isNotEmpty) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final color in palettes.favoriteColors)
                _ColorSwatchButton(
                  color: color,
                  selected: color.toARGB32() == selectedColor.toARGB32(),
                  tooltip: s.removeFromFavorites,
                  onTap: () => onApplyColor(color),
                  onSecondaryAction: () => onRemoveFavorite(color),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _PalettesSection extends StatelessWidget {
  const _PalettesSection({
    required this.palettes,
    required this.selectedColor,
    required this.onSelectPalette,
    required this.onCreatePalette,
    required this.onRenamePalette,
    required this.onDeletePalette,
    required this.onAddCurrentColor,
    required this.onRemoveColor,
    required this.onApplyColor,
  });

  final ColorPaletteState palettes;
  final Color selectedColor;
  final ValueChanged<String> onSelectPalette;
  final VoidCallback onCreatePalette;
  final ValueChanged<ColorPalette> onRenamePalette;
  final ValueChanged<ColorPalette> onDeletePalette;
  final ValueChanged<ColorPalette> onAddCurrentColor;
  final void Function(ColorPalette palette, Color color) onRemoveColor;
  final ValueChanged<Color> onApplyColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = AppStrings.of(context);
    final active = palettes.activePalette;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                s.palettes,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (!active.isBuiltIn) ...[
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: s.addColor,
                icon: const Icon(FluentIcons.add_24_regular, size: 18),
                onPressed: () => onAddCurrentColor(active),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: s.renamePalette,
                icon: const Icon(FluentIcons.edit_24_regular, size: 18),
                onPressed: () => onRenamePalette(active),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: s.deletePalette,
                icon: Icon(
                  FluentIcons.delete_24_regular,
                  size: 18,
                  color: theme.colorScheme.error,
                ),
                onPressed: () => onDeletePalette(active),
              ),
            ],
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: s.newPalette,
              icon: const Icon(
                FluentIcons.text_bullet_list_add_24_regular,
                size: 20,
              ),
              onPressed: onCreatePalette,
            ),
          ],
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final palette in palettes.allPalettes) ...[
                ChoiceChip(
                  avatar: const Icon(FluentIcons.color_24_regular, size: 18),
                  label: Text(
                    palette.isBuiltIn
                        ? s.paletteTitle(palette.id, palette.name)
                        : palette.name,
                  ),
                  selected: palette.id == active.id,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => onSelectPalette(palette.id),
                ),
                const SizedBox(width: 6),
              ],
            ],
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final color in active.colors)
              _ColorSwatchButton(
                color: color,
                selected: color.toARGB32() == selectedColor.toARGB32(),
                tooltip: active.isBuiltIn ? s.color : s.removeColor,
                onTap: () => onApplyColor(color),
                onSecondaryAction: active.isBuiltIn
                    ? null
                    : () => onRemoveColor(active, color),
              ),
          ],
        ),
      ],
    );
  }
}

class _ColorSwatchButton extends StatelessWidget {
  const _ColorSwatchButton({
    required this.color,
    required this.selected,
    required this.tooltip,
    required this.onTap,
    this.onSecondaryAction,
  });

  final Color color;
  final bool selected;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback? onSecondaryAction;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        selected: selected,
        child: GestureDetector(
          onSecondaryTap: onSecondaryAction,
          child: InkWell(
            onTap: onTap,
            onLongPress: onSecondaryAction,
            borderRadius: BorderRadius.circular(20),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : Colors.black26,
                  width: selected ? 3 : 1,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
