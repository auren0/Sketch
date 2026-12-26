import 'dart:async';

import 'package:flutter/material.dart';

import '../../../fluent_icons.dart';
import '../../editor/drawing_controller.dart';
import '../../models/layer.dart';
import '../../models/layer_mask.dart';
import '../../strings.dart';
import '../widgets/sketch_panel.dart';
import 'layers_panel.dart';

const Color _white = Color(0xFFFFFFFF);
const Color _gray = Color(0xFF808080);
const Color _black = Color(0xFF000000);

List<(Color, String)> _shades(AppStrings s) => [
  (_white, s.maskWhite),
  (_gray, s.maskGray),
  (_black, s.maskBlack),
];

/// Adds a mask to the active layer or changes the one it has.
class MaskControls extends StatelessWidget {
  const MaskControls({
    super.key,
    required this.controller,
    required this.layer,
  });

  final DrawingController controller;
  final SketchLayer layer;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final theme = Theme.of(context);
    final mask = layer.mask;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
      child: mask == null
          ? Align(
              alignment: Alignment.centerLeft,
              child: _AddMaskButton(controller: controller, layer: layer),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<bool>(
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(
                            value: false,
                            tooltip: s.editLayerContent,
                            icon: Icon(
                              layer.isGroup
                                  ? FluentIcons.folder_24_regular
                                  : FluentIcons.layer_24_regular,
                              size: 18,
                            ),
                            label: _label(
                              layer.isGroup ? s.groupName : s.layer,
                            ),
                          ),
                          ButtonSegment(
                            value: true,
                            tooltip: s.editMask,
                            icon: const Icon(
                              FluentIcons.transparency_square_24_regular,
                              size: 18,
                            ),
                            label: _label(s.mask),
                          ),
                        ],
                        selected: {controller.editingMask},
                        onSelectionChanged: (value) =>
                            controller.setEditingMask(value.single),
                      ),
                    ),
                    _MaskMenu(controller: controller, layer: layer),
                  ],
                ),
                if (controller.editingMask) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.maskHint,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      MaskShades(controller: controller),
                    ],
                  ),
                ],
              ],
            ),
    );
  }

  static Widget _label(String text) =>
      Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
}

/// White, gray and black to paint with on a mask.
class MaskShades extends StatelessWidget {
  const MaskShades({super.key, required this.controller});

  final DrawingController controller;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final current = controller.currentColor.toARGB32();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (color, label) in _shades(AppStrings.of(context)))
          IconButton(
            tooltip: label,
            isSelected: current == color.toARGB32(),
            constraints: const BoxConstraints.tightFor(width: 40, height: 40),
            padding: const EdgeInsets.all(8),
            onPressed: () => controller.setColor(color),
            icon: DecoratedBox(
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: current == color.toARGB32()
                      ? colors.primary
                      : colors.outline,
                  width: current == color.toARGB32() ? 3 : 1,
                ),
              ),
              child: const SizedBox.square(dimension: 24),
            ),
          ),
      ],
    );
  }
}

PopupMenuItem<T> _item<T>(
  T value,
  IconData icon,
  String label, {
  bool enabled = true,
}) => PopupMenuItem(
  value: value,
  enabled: enabled,
  child: Row(
    children: [
      Icon(icon, size: 18),
      const SizedBox(width: 10),
      Flexible(child: Text(label)),
    ],
  ),
);

enum _NewMask { revealAll, hideAll, selection }

class _AddMaskButton extends StatelessWidget {
  const _AddMaskButton({required this.controller, required this.layer});

  final DrawingController controller;
  final SketchLayer layer;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    return MenuAnchorButton<_NewMask>(
      icon: FluentIcons.transparency_square_24_regular,
      label: s.addMask,
      itemBuilder: (context) => [
        _item(_NewMask.revealAll, FluentIcons.eye_24_regular, s.maskRevealAll),
        _item(_NewMask.hideAll, FluentIcons.eye_off_24_regular, s.maskHideAll),
        _item(
          _NewMask.selection,
          FluentIcons.lasso_24_regular,
          s.maskFromSelection,
        ),
      ],
      onSelected: (value) async {
        switch (value) {
          case _NewMask.revealAll:
            controller.addMask(layer.id, LayerMask.revealAll);
          case _NewMask.hideAll:
            controller.addMask(layer.id, LayerMask.hideAll);
          case _NewMask.selection:
            final messenger = ScaffoldMessenger.of(context);
            if (!await controller.addMaskFromSelection(layer.id)) {
              messenger.showSnackBar(
                SnackBar(content: Text(s.maskNoSelection)),
              );
            }
        }
      },
    );
  }
}

/// A button with text that opens a menu.
class MenuAnchorButton<T> extends StatelessWidget {
  const MenuAnchorButton({
    super.key,
    required this.icon,
    required this.label,
    required this.itemBuilder,
    required this.onSelected,
  });

  final IconData icon;
  final String label;
  final PopupMenuItemBuilder<T> itemBuilder;
  final PopupMenuItemSelected<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopupMenuButton<T>(
      tooltip: label,
      itemBuilder: itemBuilder,
      onSelected: onSelected,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18),
            const SizedBox(width: 8),
            Flexible(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 6),
            const Icon(FluentIcons.chevron_down_24_regular, size: 14),
          ],
        ),
      ),
    );
  }
}

enum _MaskAction { overlay, invert, toggle, apply, delete }

class _MaskMenu extends StatelessWidget {
  const _MaskMenu({required this.controller, required this.layer});

  final DrawingController controller;
  final SketchLayer layer;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final enabled = layer.mask!.enabled;
    return PopupMenuButton<_MaskAction>(
      tooltip: s.mask,
      icon: const Icon(FluentIcons.more_vertical_24_regular, size: 18),
      itemBuilder: (context) => [
        _item(
          _MaskAction.overlay,
          controller.showMaskOverlay
              ? FluentIcons.checkmark_24_regular
              : FluentIcons.color_fill_24_regular,
          s.maskOverlay,
          enabled: enabled,
        ),
        _item(
          _MaskAction.invert,
          FluentIcons.circle_half_fill_24_regular,
          s.invertMask,
        ),
        _item(
          _MaskAction.toggle,
          enabled ? FluentIcons.eye_off_24_regular : FluentIcons.eye_24_regular,
          enabled ? s.disableMask : s.enableMask,
        ),
        _item(
          _MaskAction.apply,
          FluentIcons.checkmark_24_regular,
          s.applyMask,
          enabled: enabled,
        ),
        _item(_MaskAction.delete, FluentIcons.delete_24_regular, s.deleteMask),
      ],
      onSelected: (value) {
        switch (value) {
          case _MaskAction.overlay:
            final show = !controller.showMaskOverlay;
            if (show) controller.setEditingMask(true);
            controller.setShowMaskOverlay(show);
          case _MaskAction.invert:
            controller.invertMask(layer.id);
          case _MaskAction.toggle:
            controller.toggleMaskEnabled(layer.id);
          case _MaskAction.apply:
            unawaited(_apply(ScaffoldMessenger.of(context), s));
          case _MaskAction.delete:
            controller.deleteMask(layer.id);
        }
      },
    );
  }

  Future<void> _apply(ScaffoldMessengerState messenger, AppStrings s) async {
    final result = await controller.applyMask(layer.id);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          result == LayerMergeResult.success
              ? s.maskApplied
              : layerMergeMessage(result, s),
        ),
      ),
    );
  }
}

/// Tells on the canvas that strokes go into a mask, with what is needed then.
class MaskBar extends StatelessWidget {
  const MaskBar({super.key, required this.controller});

  final DrawingController controller;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => controller.editingMask
            ? _bar(context, wide: constraints.maxWidth >= _wideWidth)
            : const SizedBox.shrink(),
      ),
    );
  }

  /// Narrower than this, as on a phone, only a short text fits.
  static const double _wideWidth = 460;

  Widget _bar(BuildContext context, {required bool wide}) {
    final s = AppStrings.of(context);
    final theme = Theme.of(context);
    return SketchPanel(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(width: 6),
            Icon(
              FluentIcons.transparency_square_24_regular,
              size: 18,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Text(
              wide ? s.editingMask : s.mask,
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(width: 4),
            MaskShades(controller: controller),
            SketchIconButton(
              icon: FluentIcons.color_fill_24_regular,
              tooltip: s.maskOverlay,
              selected: controller.showMaskOverlay,
              size: 42,
              onTap: () =>
                  controller.setShowMaskOverlay(!controller.showMaskOverlay),
            ),
            SketchIconButton(
              icon: FluentIcons.checkmark_24_regular,
              tooltip: s.editLayerContent,
              size: 42,
              onTap: () => controller.setEditingMask(false),
            ),
          ],
        ),
      ),
    );
  }
}

/// What a mask lets through, small.
class MaskThumbnailPainter extends CustomPainter {
  MaskThumbnailPainter({required this.controller, required this.layer});

  final DrawingController controller;
  final SketchLayer layer;

  @override
  void paint(Canvas canvas, Size size) {
    final mask = layer.mask;
    if (mask == null || size.isEmpty) return;
    final bounds = controller.document.bounds;
    final scale = size.shortestSide / bounds.longestSide;
    final area = Offset.zero & size;
    final fill = Paint()
      ..color = Color.fromARGB(255, mask.base, mask.base, mask.base);
    canvas.save();
    if (mask.inverted) {
      canvas.saveLayer(area, Paint()..colorFilter = _invert);
    }
    canvas.drawRect(area, fill);
    if (mask.strokes.isNotEmpty) {
      canvas
        ..translate(
          (size.width - bounds.width * scale) / 2,
          (size.height - bounds.height * scale) / 2,
        )
        ..scale(scale)
        ..clipRect(bounds);
      controller.paintLayerContent(
        canvas,
        mask.asLayer(layer.id),
        preferRaster: true,
      );
    }
    if (mask.inverted) canvas.restore();
    canvas.restore();
  }

  static const ColorFilter _invert = ColorFilter.matrix([
    -1, 0, 0, 0, 255, //
    0, -1, 0, 0, 255,
    0, 0, -1, 0, 255,
    0, 0, 0, 1, 0,
  ]);

  @override
  bool shouldRepaint(MaskThumbnailPainter oldDelegate) {
    final before = oldDelegate.layer.mask;
    final after = layer.mask;
    return oldDelegate.layer.id != layer.id ||
        before?.base != after?.base ||
        before?.inverted != after?.inverted ||
        !identical(before?.strokes, after?.strokes);
  }
}
