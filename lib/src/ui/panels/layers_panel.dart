import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../fluent_icons.dart';
import '../../models/layer.dart';
import '../../strings.dart';
import '../../editor/drawing_controller.dart';
import 'blend_mode_picker.dart';

class LayersPanelBody extends StatelessWidget {
  const LayersPanelBody({
    super.key,
    required this.controller,
    this.bottomInset = 0,
    this.onClose,
  });

  final DrawingController controller;
  final double bottomInset;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = AppStrings.of(context);
        final theme = Theme.of(context);
        final document = controller.document;
        final display = document.layers.reversed.toList(growable: false);
        final active = controller.activeLayer;

        // A phone held sideways leaves little height: the layer list comes
        // first, and the settings below it scroll.
        return LayoutBuilder(
          builder: (context, constraints) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 6, 8),
                child: Row(
                  children: [
                    const Icon(FluentIcons.layer_24_regular, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(s.layers, style: theme.textTheme.titleMedium),
                    ),
                    PopupMenuButton<bool>(
                      tooltip: s.mergeVisible,
                      icon: const Icon(FluentIcons.merge_24_regular),
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: false,
                          child: Row(
                            children: [
                              const Icon(
                                FluentIcons.merge_24_regular,
                                size: 18,
                              ),
                              const SizedBox(width: 10),
                              Flexible(child: Text(s.mergeVisible)),
                            ],
                          ),
                        ),
                        PopupMenuItem(
                          value: true,
                          child: Row(
                            children: [
                              const Icon(FluentIcons.copy_24_regular, size: 18),
                              const SizedBox(width: 10),
                              Flexible(child: Text(s.mergeVisibleCopy)),
                            ],
                          ),
                        ),
                      ],
                      onSelected: (asCopy) => _mergeVisible(context, asCopy),
                    ),
                    IconButton(
                      tooltip: s.addLayer,
                      onPressed: () => controller.addLayer(
                        name: s.layerNumber(document.layers.length + 1),
                      ),
                      icon: const Icon(FluentIcons.add_24_regular),
                    ),
                    if (onClose != null)
                      IconButton(
                        tooltip: s.close,
                        onPressed: onClose,
                        icon: const Icon(
                          FluentIcons.dismiss_24_regular,
                          size: 18,
                        ),
                      ),
                  ],
                ),
              ),
              if (constraints.maxHeight >= 420)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      s.dragToReorder,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 6),
              Expanded(
                child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  itemCount: display.length,
                  onReorderItem: controller.reorderLayersFromDisplay,
                  itemBuilder: (context, index) {
                    final layer = display[index];
                    return _LayerRow(
                      key: ValueKey(layer.id),
                      controller: controller,
                      layer: layer,
                      index: index,
                      active: layer.id == document.activeLayerId,
                    );
                  },
                ),
              ),
              if (active != null) ...[
                const Divider(height: 1),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: constraints.maxHeight * 0.45,
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      children: [
                        _OpacityControl(controller: controller, layer: active),
                        _BlendControls(controller: controller, layer: active),
                      ],
                    ),
                  ),
                ),
              ],
              SizedBox(height: bottomInset),
            ],
          ),
        );
      },
    );
  }

  Future<void> _mergeVisible(BuildContext context, bool asCopy) async {
    final s = AppStrings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final result = await controller.mergeVisible(
      copyName: asCopy ? s.mergedLayer : null,
    );
    messenger.showSnackBar(SnackBar(content: Text(_mergeMessage(result, s))));
  }
}

String _mergeMessage(LayerMergeResult result, AppStrings s) {
  return switch (result) {
    LayerMergeResult.success => s.mergeSuccess,
    LayerMergeResult.noLayerBelow => s.mergeNoLayerBelow,
    LayerMergeResult.layerHidden => s.mergeHidden,
    LayerMergeResult.layerLocked => s.mergeLocked,
    LayerMergeResult.nothing => s.mergeNothing,
    LayerMergeResult.busy => s.mergeBusy,
    LayerMergeResult.outdated => s.mergeOutdated,
    LayerMergeResult.overBudget => s.imageLimitReached,
    LayerMergeResult.tooLarge => s.mergeTooLarge,
  };
}

class _LayerRow extends StatelessWidget {
  const _LayerRow({
    super.key,
    required this.controller,
    required this.layer,
    required this.index,
    required this.active,
  });

  final DrawingController controller;
  final SketchLayer layer;
  final int index;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: active ? colors.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => controller.setActiveLayer(layer.id),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: [
                ReorderableDelayedDragStartListener(
                  index: index,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Icon(
                      FluentIcons.arrow_sort_24_regular,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: active
                          ? colors.primary
                          : colors.outlineVariant.withValues(alpha: 0.7),
                      width: active ? 2 : 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: CustomPaint(
                      painter: LayerThumbnailPainter(
                        controller: controller,
                        layer: layer,
                        isDark: theme.brightness == Brightness.dark,
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              layer.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: active
                                    ? colors.onPrimaryContainer
                                    : null,
                                fontWeight: active ? FontWeight.w600 : null,
                              ),
                            ),
                          ),
                          if (layer.locked) ...[
                            const SizedBox(width: 4),
                            Icon(
                              FluentIcons.lock_closed_24_regular,
                              size: 13,
                              color: colors.onSurfaceVariant,
                            ),
                          ],
                          if (layer.alphaLock) ...[
                            const SizedBox(width: 4),
                            const _AlphaLockBadge(),
                          ],
                          if (!layer.visible) ...[
                            const SizedBox(width: 4),
                            Icon(
                              FluentIcons.eye_off_24_regular,
                              size: 13,
                              color: colors.onSurfaceVariant,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          '${layer.strokes.length}',
                          '${(layer.opacity * 100).round()}%',
                          if (layer.blendMode != LayerBlendMode.normal)
                            s.blendModeName(layer.blendMode),
                        ].join(' • '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: active
                              ? colors.onPrimaryContainer.withValues(alpha: 0.7)
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                _TinyIcon(
                  icon: layer.visible
                      ? FluentIcons.eye_24_regular
                      : FluentIcons.eye_off_24_regular,
                  tooltip: layer.visible ? s.hideLayer : s.showLayer,
                  onTap: () => controller.toggleLayerVisibility(layer.id),
                ),
                _TinyIcon(
                  icon: layer.locked
                      ? FluentIcons.lock_closed_24_regular
                      : FluentIcons.lock_open_24_regular,
                  tooltip: layer.locked ? s.unlockLayer : s.lockLayer,
                  onTap: () => controller.toggleLayerLock(layer.id),
                ),
                _LayerMenu(controller: controller, layer: layer),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TinyIcon extends StatelessWidget {
  const _TinyIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
      padding: EdgeInsets.zero,
      onPressed: onTap,
      icon: Icon(icon, size: 17),
    );
  }
}

class _LayerMenu extends StatelessWidget {
  const _LayerMenu({required this.controller, required this.layer});

  final DrawingController controller;
  final SketchLayer layer;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);

    return PopupMenuButton<String>(
      tooltip: s.more,
      icon: const Icon(FluentIcons.more_vertical_24_regular, size: 18),
      itemBuilder: (context) => [
        PopupMenuItem(
          value: 'rename',
          child: _menuRow(FluentIcons.edit_24_regular, s.renameLayer),
        ),
        PopupMenuItem(
          value: 'duplicate',
          child: _menuRow(FluentIcons.copy_24_regular, s.duplicateLayer),
        ),
        PopupMenuItem(
          value: 'merge',
          child: _menuRow(FluentIcons.merge_24_regular, s.mergeDown),
        ),
        PopupMenuItem(
          value: 'up',
          child: _menuRow(FluentIcons.arrow_up_24_regular, s.moveLayerUp),
        ),
        PopupMenuItem(
          value: 'down',
          child: _menuRow(FluentIcons.arrow_down_24_regular, s.moveLayerDown),
        ),
        PopupMenuDivider(),
        PopupMenuItem(
          value: 'clear',
          child: _menuRow(FluentIcons.broom_24_regular, s.clearLayer),
        ),
        PopupMenuItem(
          value: 'delete',
          child: _menuRow(FluentIcons.delete_24_regular, s.deleteLayer),
        ),
      ],
      onSelected: (value) => _onSelected(context, value),
    );
  }

  Widget _menuRow(IconData icon, String label) {
    return Row(
      children: [Icon(icon, size: 18), const SizedBox(width: 10), Text(label)],
    );
  }

  Future<void> _onSelected(BuildContext context, String value) async {
    final s = AppStrings.of(context);
    switch (value) {
      case 'rename':
        await _rename(context, s);
        break;
      case 'duplicate':
        controller.duplicateLayer(layer.id);
        break;
      case 'merge':
        await _merge(context, s);
        break;
      case 'up':
        controller.moveLayer(layer.id, 1);
        break;
      case 'down':
        controller.moveLayer(layer.id, -1);
        break;
      case 'clear':
        await _clear(context, s);
        break;
      case 'delete':
        await _delete(context, s);
        break;
    }
  }

  Future<void> _rename(BuildContext context, AppStrings s) async {
    final controllerText = TextEditingController(text: layer.name);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.renameLayerTitle),
        content: TextField(
          controller: controllerText,
          autofocus: true,
          maxLength: 40,
          decoration: InputDecoration(labelText: s.nameLabel),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controllerText.text),
            child: Text(s.apply),
          ),
        ],
      ),
    );
    controllerText.dispose();
    if (result != null && result.trim().isNotEmpty) {
      controller.renameLayer(layer.id, result);
    }
  }

  Future<void> _merge(BuildContext context, AppStrings s) async {
    // The row is gone after the merge, so keep the messenger.
    final messenger = ScaffoldMessenger.of(context);
    final preview = controller.previewMergeDown(layer.id);
    if (preview != LayerMergeResult.success) {
      _showMessage(context, _mergeMessage(preview, s));
      return;
    }
    final approved = await _confirm(
      context,
      title: s.mergeDownTitle,
      body: controller.mergeDownMakesImage(layer.id)
          ? s.mergeDownImageBody
          : s.mergeDownBody,
      confirm: s.mergeDown,
    );
    if (approved == true) {
      final result = await controller.mergeDown(layer.id);
      messenger.showSnackBar(SnackBar(content: Text(_mergeMessage(result, s))));
    }
  }

  Future<void> _clear(BuildContext context, AppStrings s) async {
    if (layer.strokes.isEmpty) return;
    if (layer.locked) {
      _showMessage(context, s.layerLocked);
      return;
    }
    final approved = await _confirm(
      context,
      title: s.clearLayerTitle(layer.name),
      body: s.clearLayerBody,
      confirm: s.clear,
    );
    if (approved == true) controller.clearLayer(layer.id);
  }

  Future<void> _delete(BuildContext context, AppStrings s) async {
    if (controller.document.layers.length <= 1) {
      _showMessage(context, s.lastLayerCannotDelete);
      return;
    }
    final approved = await _confirm(
      context,
      title: s.deleteLayerTitle(layer.name),
      body: s.deleteLayerBody(layer.name),
      confirm: s.delete,
    );
    if (approved == true) controller.deleteLayer(layer.id);
  }

  Future<bool?> _confirm(
    BuildContext context, {
    required String title,
    required String body,
    required String confirm,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppStrings.of(context).cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(confirm),
          ),
        ],
      ),
    );
  }

  void _showMessage(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

class _OpacityControl extends StatelessWidget {
  const _OpacityControl({required this.controller, required this.layer});

  final DrawingController controller;
  final SketchLayer layer;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(s.layerOpacity, style: theme.textTheme.bodyMedium),
              ),
              Text(
                '${(layer.opacity * 100).round()}%',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          Slider(
            value: layer.opacity.clamp(0.0, 1.0).toDouble(),
            onChanged: (value) => controller.setLayerOpacity(
              layer.id,
              value,
              recordHistory: false,
            ),
            onChangeStart: (_) => controller.beginHistoryGroup('Layer opacity'),
            onChangeEnd: (_) => controller.endHistoryGroup(),
          ),
        ],
      ),
    );
  }
}

/// Marks a layer whose transparency is locked, apart from the layer lock.
class _AlphaLockBadge extends StatelessWidget {
  const _AlphaLockBadge();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: AppStrings.of(context).alphaLock,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: colors.tertiaryContainer,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              FluentIcons.lock_closed_24_regular,
              size: 11,
              color: colors.onTertiaryContainer,
            ),
            Text(
              'α',
              style: TextStyle(
                fontSize: 11,
                height: 1.2,
                color: colors.onTertiaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Blend mode and alpha lock of the active layer.
class _BlendControls extends StatelessWidget {
  const _BlendControls({required this.controller, required this.layer});

  final DrawingController controller;
  final SketchLayer layer;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: BlendModeButton(
              value: layer.blendMode,
              onSelected: (mode) =>
                  controller.setLayerBlendMode(layer.id, mode),
            ),
          ),
          const SizedBox(width: 10),
          FilterChip(
            tooltip: s.alphaLock,
            avatar: const Icon(FluentIcons.lock_closed_24_regular, size: 16),
            showCheckmark: false,
            label: const Text('α'),
            selected: layer.alphaLock,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            onSelected: (_) => controller.toggleAlphaLock(layer.id),
          ),
        ],
      ),
    );
  }
}

/// Live, cache-backed layer thumbnail. Repaints only when relevant layer content changes.
class LayerThumbnailPainter extends CustomPainter {
  LayerThumbnailPainter({
    required this.controller,
    required this.layer,
    required this.isDark,
  });

  final DrawingController controller;
  final SketchLayer layer;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final checkerA = isDark ? const Color(0xFF2A2A2E) : const Color(0xFFFFFFFF);
    final checkerB = isDark ? const Color(0xFF222226) : const Color(0xFFE6E6E2);

    const cell = 7.0;
    final lightPaint = Paint()..color = checkerA;
    final darkPaint = Paint()..color = checkerB;
    for (var y = 0.0; y < size.height; y += cell) {
      for (var x = 0.0; x < size.width; x += cell) {
        final even = (((x / cell).floor() + (y / cell).floor()) % 2) == 0;
        canvas.drawRect(
          Rect.fromLTWH(x, y, cell, cell),
          even ? lightPaint : darkPaint,
        );
      }
    }

    if (layer.strokes.isEmpty) return;

    final document = controller.document;
    final scale = math.min(
      size.width / document.width,
      size.height / document.height,
    );
    final dx = (size.width - document.width * scale) / 2;
    final dy = (size.height - document.height * scale) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale);
    canvas.clipRect(document.bounds);
    if (layer.needsIsolation) {
      canvas.saveLayer(document.bounds, Paint());
      controller.paintLayerContent(canvas, layer, preferRaster: true);
      canvas.restore();
    } else {
      controller.paintLayerContent(canvas, layer, preferRaster: true);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant LayerThumbnailPainter oldDelegate) {
    return oldDelegate.layer.id != layer.id ||
        oldDelegate.isDark != isDark ||
        oldDelegate.layer.opacity != layer.opacity ||
        oldDelegate.layer.visible != layer.visible ||
        !identical(oldDelegate.layer.strokes, layer.strokes);
  }
}
