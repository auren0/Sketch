import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../fluent_icons.dart';
import '../models/document.dart';
import 'color_picker_dialog.dart';
import '../strings.dart';
import '../theme.dart';

class _CanvasPreset {
  const _CanvasPreset(this.id, this.width, this.height);
  final String id;
  final int width;
  final int height;
}

const _presets = [
  _CanvasPreset('square', 2000, 2000),
  _CanvasPreset('landscape', 2400, 1600),
  _CanvasPreset('portrait', 1600, 2400),
  _CanvasPreset('hd', 1920, 1080),
  _CanvasPreset('custom', 0, 0),
];

Future<SketchDocument?> showNewProjectSheet(
  BuildContext context, {
  required String initialName,
  required String layerName,
}) {
  return showModalBottomSheet<SketchDocument>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) =>
        _NewProjectSheet(initialName: initialName, layerName: layerName),
  );
}

class _NewProjectSheet extends StatefulWidget {
  const _NewProjectSheet({required this.initialName, required this.layerName});

  final String initialName;
  final String layerName;

  @override
  State<_NewProjectSheet> createState() => _NewProjectSheetState();
}

class _NewProjectSheetState extends State<_NewProjectSheet> {
  late final TextEditingController _name;
  late final TextEditingController _width;
  late final TextEditingController _height;

  String _presetId = 'landscape';
  bool _transparent = false;
  Color _background = Colors.white;
  String? _dimensionError;
  String? _nameError;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.initialName);
    _width = TextEditingController(text: '2400');
    _height = TextEditingController(text: '1600');
  }

  @override
  void dispose() {
    _name.dispose();
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  IconData _presetIcon(String id) => switch (id) {
    'square' => FluentIcons.square_24_regular,
    'landscape' => FluentIcons.rectangle_landscape_24_regular,
    'portrait' => FluentIcons.phone_24_regular,
    'hd' => FluentIcons.hd_24_regular,
    _ => FluentIcons.edit_24_regular,
  };

  String _presetLabel(AppStrings s, String id) {
    return switch (id) {
      'square' => s.presetSquare,
      'landscape' => s.presetLandscape,
      'portrait' => s.presetPortrait,
      'hd' => s.presetHd,
      _ => s.presetCustom,
    };
  }

  void _selectPreset(_CanvasPreset preset) {
    setState(() {
      _presetId = preset.id;
      if (preset.id != 'custom') {
        _width.text = '${preset.width}';
        _height.text = '${preset.height}';
      }
      _dimensionError = null;
    });
  }

  void _swapOrientation() {
    final width = _width.text;
    setState(() {
      _width.text = _height.text;
      _height.text = width;
      _presetId = 'custom';
    });
  }

  int? get _parsedWidth {
    final value = int.tryParse(_width.text);
    if (value == null || value < 64 || value > 4096) return null;
    return value;
  }

  int? get _parsedHeight {
    final value = int.tryParse(_height.text);
    if (value == null || value < 64 || value > 4096) return null;
    return value;
  }

  Future<void> _pickBackground() async {
    final result = await showColorPicker(
      context,
      current: _background,
      recentColors: const [Colors.white, kPaper, Colors.black],
    );
    if (!mounted || result == null) return;
    if (result.pickFromCanvas) return;
    final color = result.color;
    if (color == null) return;
    setState(() {
      _background = color;
      _transparent = false;
    });
  }

  void _create() {
    final s = AppStrings.of(context);
    final width = _parsedWidth;
    final height = _parsedHeight;
    final name = _name.text.trim();
    setState(() {
      _dimensionError = width == null || height == null
          ? s.invalidDimensions
          : null;
      _nameError = name.isEmpty ? s.projectNameRequired : null;
    });
    if (width == null || height == null || name.isEmpty) return;

    Navigator.pop(
      context,
      SketchDocument.blank(
        name: name,
        width: width,
        height: height,
        background: _transparent
            ? CanvasBackground.transparentBackground
            : CanvasBackground(transparent: false, color: _background),
        layerName: widget.layerName,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = AppStrings.of(context);
    final insets = MediaQuery.viewInsetsOf(context);

    return Padding(
      padding: EdgeInsets.only(bottom: insets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 6),
                Center(
                  child: Container(
                    width: 42,
                    height: 4,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.3,
                      ),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Icon(
                      FluentIcons.document_24_regular,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        s.newProject,
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: s.close,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(FluentIcons.dismiss_24_regular),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _name,
                  maxLength: 40,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: s.projectName,
                    errorText: _nameError,
                    prefixIcon: const Icon(FluentIcons.edit_24_regular),
                  ),
                  onChanged: (_) {
                    if (_nameError != null) setState(() => _nameError = null);
                  },
                ),
                const SizedBox(height: 6),
                Text(s.canvasSize, style: theme.textTheme.titleSmall),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final preset in _presets)
                      ChoiceChip(
                        avatar: Icon(_presetIcon(preset.id), size: 18),
                        label: Text(_presetLabel(s, preset.id)),
                        selected: _presetId == preset.id,
                        onSelected: (_) => _selectPreset(preset),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _width,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(4),
                        ],
                        decoration: InputDecoration(
                          labelText: s.width,
                          suffixText: 'px',
                        ),
                        onChanged: (_) => setState(() {
                          _presetId = 'custom';
                          _dimensionError = null;
                        }),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: IconButton(
                        tooltip: s.swapOrientation,
                        onPressed: _swapOrientation,
                        icon: const Icon(FluentIcons.arrow_sort_24_regular),
                      ),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _height,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(4),
                        ],
                        decoration: InputDecoration(
                          labelText: s.height,
                          suffixText: 'px',
                        ),
                        onChanged: (_) => setState(() {
                          _presetId = 'custom';
                          _dimensionError = null;
                        }),
                      ),
                    ),
                  ],
                ),
                if (_dimensionError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _dimensionError!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 18),
                Text(s.background, style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      avatar: const Icon(
                        FluentIcons.color_fill_24_regular,
                        size: 18,
                      ),
                      label: Text(s.solidBackground),
                      selected: !_transparent,
                      onSelected: (_) => setState(() => _transparent = false),
                    ),
                    ChoiceChip(
                      avatar: const Icon(FluentIcons.grid_24_regular, size: 18),
                      label: Text(s.transparentBackground),
                      selected: _transparent,
                      onSelected: (_) => setState(() => _transparent = true),
                    ),
                  ],
                ),
                if (!_transparent) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text(s.backgroundColor),
                      const SizedBox(width: 12),
                      InkWell(
                        onTap: _pickBackground,
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: _background,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: theme.colorScheme.outlineVariant,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        _hex(_background),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      FluentIcons.info_24_regular,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s.pixels(_parsedWidth ?? 0, _parsedHeight ?? 0),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _create,
                    icon: const Icon(FluentIcons.add_24_regular),
                    label: Text(s.createProject),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _hex(Color color) {
    final value = color.toARGB32() & 0x00FFFFFF;
    return '#${value.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }
}
