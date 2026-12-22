import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../editor/drawing_controller.dart';
import '../models/text_item.dart';
import '../strings.dart';
import 'color_picker_dialog.dart';
import 'widgets/sketch_panel.dart';
import '../../fluent_icons.dart';

enum TextEditAction { commit, delete, transform }

typedef TextEditResult = ({TextEditAction action, String text, TextLook look});

/// Edits a new text, or [item]. Null when cancelled. Only the buttons close the
/// sheet, so typed text is not lost by a stray tap or swipe.
Future<TextEditResult?> showTextEditor(
  BuildContext context, {
  required DrawingController controller,
  TextItem? item,
}) {
  return showModalBottomSheet<TextEditResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => _TextEditor(controller: controller, item: item),
  );
}

class _TextEditor extends StatefulWidget {
  const _TextEditor({required this.controller, this.item});

  final DrawingController controller;
  final TextItem? item;

  @override
  State<_TextEditor> createState() => _TextEditorState();
}

class _TextEditorState extends State<_TextEditor> {
  static const double _previewSize = 22;

  late final TextEditingController _text = TextEditingController(
    text: widget.item?.text ?? '',
  );
  late TextLook _look = widget.item?.look ?? widget.controller.newTextLook;
  bool _removed = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _close(TextEditAction action) => Navigator.pop<TextEditResult>(context, (
    action: action,
    text: _text.text,
    look: _look,
  ));

  void _set(TextLook look) => setState(() => _look = look);

  /// Drops what the bundled fonts cannot draw.
  TextEditingValue _supportedOnly(TextEditingValue _, TextEditingValue value) {
    String clean(String text) => String.fromCharCodes(
      text.replaceAll('\t', ' ').runes.where(isSupportedRune),
    );
    final kept = clean(value.text);
    if (kept == value.text) return value;
    if (clean(value.text.replaceAll('\r', '')).length <
            value.text.replaceAll('\r', '').length &&
        !_removed) {
      setState(() => _removed = true);
    }
    final cursor = value.selection.isValid
        ? clean(value.text.substring(0, value.selection.end)).length
        : kept.length;
    return TextEditingValue(
      text: kept,
      selection: TextSelection.collapsed(offset: cursor),
    );
  }

  Future<void> _pickColor() async {
    final result = await showColorPicker(
      context,
      current: _look.color,
      recentColors: widget.controller.recentColors,
      paletteState: widget.controller.paletteState,
      onPaletteChanged: widget.controller.updatePaletteState,
      allowCanvasPick: false,
    );
    final color = result?.color;
    if (color != null && mounted) _set(_look.copyWith(color: color));
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label),
      Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        onChanged: onChanged,
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final theme = Theme.of(context);
    final media = MediaQuery.of(context);
    final existing = widget.item != null;
    final background = widget.controller.document.background;

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      child: Row(
        children: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          Expanded(
            child: Text(
              existing ? s.textEdit : s.textNew,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
          ),
          ValueListenableBuilder(
            valueListenable: _text,
            builder: (context, value, _) => FilledButton(
              onPressed: !existing && value.text.trim().isEmpty
                  ? null
                  : () => _close(TextEditAction.commit),
              child: Text(s.done),
            ),
          ),
        ],
      ),
    );

    // A readable preview of the style on the canvas colour.
    final field = TextField(
      controller: _text,
      autofocus: !existing,
      minLines: 2,
      maxLines: 4,
      keyboardType: TextInputType.multiline,
      textAlign: _look.align,
      style: _look
          .copyWith(
            size: _previewSize,
            letterSpacing: _look.letterSpacing * _previewSize / _look.size,
          )
          .style
          .copyWith(inherit: true),
      cursorColor: theme.colorScheme.primary,
      inputFormatters: [
        TextInputFormatter.withFunction(_supportedOnly),
        LengthLimitingTextInputFormatter(kMaxTextLength),
      ],
      decoration: InputDecoration(
        hintText: s.textHint,
        helperText: _removed ? s.textUnsupported : null,
        helperMaxLines: 3,
        filled: true,
        fillColor: background.transparent ? Colors.white : background.color,
        border: const OutlineInputBorder(),
      ),
    );

    final controls = <Widget>[
      field,
      const SizedBox(height: 12),
      Text(s.textFont),
      const SizedBox(height: 4),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final font in TextFont.values)
            ChoiceChip(
              avatar: const Icon(FluentIcons.text_font_24_regular, size: 18),
              showCheckmark: false,
              label: Text(
                font.label,
                style: TextStyle(fontFamily: font.family),
              ),
              selected: _look.font == font,
              onSelected: (_) => _set(_look.copyWith(font: font)),
            ),
        ],
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilterChip(
            avatar: const Icon(FluentIcons.text_bold_24_regular, size: 18),
            label: Text(s.textBold),
            selected: _look.bold,
            onSelected: (value) => _set(_look.copyWith(bold: value)),
          ),
          FilterChip(
            avatar: const Icon(FluentIcons.text_italic_24_regular, size: 18),
            label: Text(s.textItalic),
            selected: _look.italic,
            onSelected: (value) => _set(_look.copyWith(italic: value)),
          ),
          SegmentedButton<TextAlign>(
            selectedIcon: const Icon(FluentIcons.checkmark_24_regular),
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: TextAlign.left,
                icon: const Icon(FluentIcons.text_align_left_24_regular),
                tooltip: s.textAlignLeft,
              ),
              ButtonSegment(
                value: TextAlign.center,
                icon: const Icon(FluentIcons.text_align_center_24_regular),
                tooltip: s.textAlignCenter,
              ),
              ButtonSegment(
                value: TextAlign.right,
                icon: const Icon(FluentIcons.text_align_right_24_regular),
                tooltip: s.textAlignRight,
              ),
            ],
            selected: {_look.align},
            onSelectionChanged: (value) =>
                _set(_look.copyWith(align: value.first)),
          ),
          IconButton.outlined(
            tooltip: s.color,
            onPressed: _pickColor,
            icon: Icon(FluentIcons.circle_24_filled, color: _look.color),
          ),
        ],
      ),
      const SizedBox(height: 12),
      // Logarithmic, so small sizes are as easy to set as large ones.
      _slider(
        '${s.textSize}: ${_look.size.round()} px',
        math.log(_look.size),
        math.log(TextLook.minSize),
        math.log(TextLook.maxSize),
        (value) => _set(_look.copyWith(size: math.exp(value).roundToDouble())),
      ),
      _slider(
        '${s.textLineSpacing}: ${_look.lineHeight.toStringAsFixed(1)}',
        _look.lineHeight,
        TextLook.minLineHeight,
        TextLook.maxLineHeight,
        (value) => _set(_look.copyWith(lineHeight: (value * 10).round() / 10)),
      ),
      _slider(
        '${s.textLetterSpacing}: ${_look.letterSpacing.round()}',
        _look.letterSpacing,
        TextLook.minLetterSpacing,
        TextLook.maxLetterSpacing,
        (value) => _set(_look.copyWith(letterSpacing: value.roundToDouble())),
      ),
      if (existing)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => _close(TextEditAction.transform),
              icon: const Icon(FluentIcons.arrow_move_24_regular),
              label: Text(s.textTransform),
            ),
            OutlinedButton.icon(
              onPressed: () => _close(TextEditAction.delete),
              icon: const Icon(FluentIcons.delete_24_regular),
              label: Text(s.delete),
            ),
          ],
        ),
    ];

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.pop(context),
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () =>
            _close(TextEditAction.commit),
      },
      // Above the keyboard, with the buttons always in reach.
      child: Padding(
        padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: media.size.height * 0.85),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              header,
              Flexible(
                child: SingleChildScrollView(
                  padding: panelScrollPadding(context),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: controls,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
