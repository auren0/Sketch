import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../editor/canvas_ops.dart';
import '../../models/document.dart';
import '../../strings.dart';
import '../crop_overlay.dart';
import '../widgets/sketch_panel.dart';
import '../../../fluent_icons.dart';

enum CanvasAction {
  crop,
  resize,
  scale,
  flipHorizontal,
  flipVertical,
  rotateRight,
  rotateLeft,
  rotateHalf,
}

/// The "Canvas" sheet.
Future<CanvasAction?> showCanvasSheet(BuildContext context) {
  final s = AppStrings.of(context);
  return showModalBottomSheet<CanvasAction>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        padding: panelScrollPadding(context, horizontal: 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (action, icon, label) in [
              (CanvasAction.crop, FluentIcons.crop_24_regular, s.cropCanvas),
              (
                CanvasAction.resize,
                FluentIcons.resize_24_regular,
                s.canvasSize,
              ),
              (
                CanvasAction.scale,
                FluentIcons.resize_image_24_regular,
                s.scaleImage,
              ),
              (
                CanvasAction.flipHorizontal,
                FluentIcons.flip_horizontal_24_regular,
                s.flipHorizontal,
              ),
              (
                CanvasAction.flipVertical,
                FluentIcons.flip_vertical_24_regular,
                s.flipVertical,
              ),
              (
                CanvasAction.rotateRight,
                FluentIcons.arrow_rotate_clockwise_24_regular,
                s.rotateRight,
              ),
              (
                CanvasAction.rotateLeft,
                FluentIcons.arrow_rotate_counterclockwise_24_regular,
                s.rotateLeft,
              ),
              (
                CanvasAction.rotateHalf,
                FluentIcons.arrow_sync_24_regular,
                s.rotateHalf,
              ),
            ])
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                leading: Icon(icon),
                title: Text(label),
                onTap: () => Navigator.pop(context, action),
              ),
          ],
        ),
      ),
    ),
  );
}

Widget _numberField(
  TextEditingController controller,
  String label,
  ValueChanged<String> onChanged,
) {
  return TextField(
    controller: controller,
    decoration: InputDecoration(labelText: label),
    keyboardType: TextInputType.number,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(5),
    ],
    onChanged: onChanged,
  );
}

class CanvasSizeChoice {
  const CanvasSizeChoice(this.width, this.height, this.anchorX, this.anchorY);

  final int width;
  final int height;
  final int anchorX;
  final int anchorY;
}

/// Asks for a new canvas size (with an anchor) or, when [scale] is set, for a
/// new image size.
class CanvasSizeDialog extends StatefulWidget {
  const CanvasSizeDialog({
    super.key,
    required this.document,
    required this.scale,
  });

  final SketchDocument document;
  final bool scale;

  @override
  State<CanvasSizeDialog> createState() => _CanvasSizeDialogState();
}

class _CanvasSizeDialogState extends State<CanvasSizeDialog> {
  late final _width = TextEditingController(text: '${widget.document.width}');
  late final _height = TextEditingController(text: '${widget.document.height}');
  late final bool _free = canScaleFreely(widget.document);
  bool _lock = true;
  int _anchorX = 0;
  int _anchorY = 0;

  @override
  void dispose() {
    _width.dispose();
    _height.dispose();
    super.dispose();
  }

  void _changed(String value, {required bool isWidth}) {
    final side = int.tryParse(value);
    if (widget.scale && (_lock || !_free) && side != null) {
      final document = widget.document;
      final other = isWidth
          ? side * document.height / document.width
          : side * document.width / document.height;
      (isWidth ? _height : _width).text = '${other.round()}';
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final width = int.tryParse(_width.text) ?? 0;
    final height = int.tryParse(_height.text) ?? 0;
    final limits = canvasSideLimits(widget.document);
    final allowed = canvasSizeAllowed(widget.document, width, height);

    return AlertDialog(
      title: Text(widget.scale ? s.scaleImage : s.canvasSize),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 280,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${widget.document.width} × ${widget.document.height} → '
                '$width × $height',
              ),
              Row(
                children: [
                  Expanded(
                    child: _numberField(
                      _width,
                      s.width,
                      (v) => _changed(v, isWidth: true),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _numberField(
                      _height,
                      s.height,
                      (v) => _changed(v, isWidth: false),
                    ),
                  ),
                ],
              ),
              if (!allowed)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    s.canvasLimit(limits.min, limits.max),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (widget.scale) ...[
                const SizedBox(height: 12),
                CheckboxListTile(
                  shape: standaloneTileShape(Theme.of(context).colorScheme),
                  tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
                  title: Text(s.keepProportions),
                  value: _lock || !_free,
                  onChanged: _free
                      ? (value) {
                          _lock = value ?? true;
                          _changed(_width.text, isWidth: true);
                        }
                      : null,
                ),
              ] else ...[
                const SizedBox(height: 12),
                Text(s.anchor),
                for (final y in const [-1, 0, 1])
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final x in const [-1, 0, 1])
                        SketchIconButton(
                          icon: x == _anchorX && y == _anchorY
                              ? FluentIcons.radio_button_24_filled
                              : FluentIcons.circle_24_regular,
                          tooltip: '${s.anchor} ${y + 2}.${x + 2}',
                          selected: x == _anchorX && y == _anchorY,
                          onTap: () => setState(() {
                            _anchorX = x;
                            _anchorY = y;
                          }),
                        ),
                    ],
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: allowed
              ? () => Navigator.pop(
                  context,
                  CanvasSizeChoice(width, height, _anchorX, _anchorY),
                )
              : null,
          child: Text(s.apply),
        ),
      ],
    );
  }
}

/// Numeric crop input: offset and size inside the canvas.
class CropValuesDialog extends StatefulWidget {
  const CropValuesDialog({super.key, required this.rect});

  final Rect rect;

  @override
  State<CropValuesDialog> createState() => _CropValuesDialogState();
}

class _CropValuesDialogState extends State<CropValuesDialog> {
  late final List<TextEditingController> _fields = [
    for (final value in [
      widget.rect.left,
      widget.rect.top,
      widget.rect.width,
      widget.rect.height,
    ])
      TextEditingController(text: '${value.round()}'),
  ];

  @override
  void dispose() {
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final labels = ['X', 'Y', s.width, s.height];
    return AlertDialog(
      title: Text(s.cropCanvas),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 280,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 4; i++)
                _numberField(_fields[i], labels[i], (_) {}),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, [
            for (final field in _fields) int.tryParse(field.text) ?? 0,
          ]),
          child: Text(s.apply),
        ),
      ],
    );
  }
}

/// Size readout with apply and cancel while cropping.
class CropBar extends StatelessWidget {
  const CropBar({
    super.key,
    required this.crop,
    required this.onValues,
    required this.onApply,
  });

  final CropController crop;
  final VoidCallback onValues;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: crop,
      builder: (context, _) {
        if (!crop.active) return const SizedBox.shrink();
        final s = AppStrings.of(context);
        final r = crop.rect;
        return SketchPanel(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SketchIconButton(
                icon: FluentIcons.dismiss_24_regular,
                tooltip: s.cancel,
                onTap: crop.stop,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text('${r.width.round()} × ${r.height.round()}'),
              ),
              SketchIconButton(
                icon: FluentIcons.pin_24_regular,
                tooltip: s.cropValues,
                onTap: onValues,
              ),
              SketchIconButton(
                icon: FluentIcons.checkmark_24_regular,
                tooltip: s.apply,
                selected: true,
                onTap: onApply,
              ),
            ],
          ),
        );
      },
    );
  }
}
