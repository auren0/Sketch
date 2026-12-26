import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../fluent_icons.dart';
import '../../models/layer.dart';
import '../../models/layer_mask.dart';
import '../../models/layer_tree.dart';
import '../../strings.dart';
import '../../editor/drawing_controller.dart';
import 'blend_mode_picker.dart';
import 'mask_controls.dart';

class LayersPanelBody extends StatefulWidget {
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
  State<LayersPanelBody> createState() => _LayersPanelBodyState();
}

class _LayersPanelBodyState extends State<LayersPanelBody> {
  /// Layers picked to be grouped, empty when only the active one counts.
  final Set<String> _chosen = {};

  DrawingController get controller => widget.controller;

  void _choose(String id) {
    final activeId = controller.document.activeLayerId;
    setState(() {
      if (_chosen.isEmpty) {
        _chosen.addAll([activeId, id]);
      } else if (!_chosen.remove(id)) {
        _chosen.add(id);
      }
    });
  }

  void _addGroup(BuildContext context) {
    final s = AppStrings.of(context);
    final done = _chosen.isEmpty
        ? controller.addGroup(name: s.groupName)
        : controller.groupLayers({..._chosen}, name: s.groupName);
    if (!done) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(s.groupTooDeep)));
    }
    setState(_chosen.clear);
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = widget.bottomInset;
    final onClose = widget.onClose;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = AppStrings.of(context);
        final theme = Theme.of(context);
        final document = controller.document;
        final active = controller.activeLayer;
        // Undo and deleting may have taken some of them away.
        _chosen.removeWhere((id) => document.layerById(id) == null);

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
                      tooltip: _chosen.isEmpty ? s.newGroup : s.groupLayers,
                      onPressed: () => _addGroup(context),
                      icon: const Icon(FluentIcons.folder_add_24_regular),
                    ),
                    IconButton(
                      tooltip: s.addLayer,
                      onPressed: () => controller.addLayer(
                        name: s.layerNumber(
                          document.layers.where((l) => !l.isGroup).length + 1,
                        ),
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
              if (_chosen.isNotEmpty)
                _ChosenBar(
                  count: _chosen.length,
                  onGroup: () => _addGroup(context),
                  onCancel: () => setState(_chosen.clear),
                )
              else if (constraints.maxHeight >= 420)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      s.dragLayersHint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 6),
              Expanded(
                child: _LayerList(
                  controller: controller,
                  chosen: _chosen,
                  onChoose: _choose,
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
                        MaskControls(controller: controller, layer: active),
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
    messenger.showSnackBar(
      SnackBar(content: Text(layerMergeMessage(result, s))),
    );
  }
}

/// What to tell about how a merge went.
String layerMergeMessage(LayerMergeResult result, AppStrings s) {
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

/// Takes the place of the hint while several layers are picked.
class _ChosenBar extends StatelessWidget {
  const _ChosenBar({
    required this.count,
    required this.onGroup,
    required this.onCancel,
  });

  final int count;
  final VoidCallback onGroup;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 6, 0),
      child: Row(
        children: [
          Expanded(
            child: Text(
              s.layersChosen(count),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          FilledButton.tonalIcon(
            onPressed: onGroup,
            icon: const Icon(FluentIcons.group_24_regular, size: 18),
            label: Text(s.groupLayers),
          ),
          IconButton(
            tooltip: s.cancel,
            onPressed: onCancel,
            icon: const Icon(FluentIcons.dismiss_24_regular, size: 18),
          ),
        ],
      ),
    );
  }
}

/// All layers from the topmost down, with the members of open groups below
/// their group. Rows are dragged next to others or onto a group.
class _LayerList extends StatefulWidget {
  const _LayerList({
    required this.controller,
    required this.chosen,
    required this.onChoose,
  });

  final DrawingController controller;
  final Set<String> chosen;
  final ValueChanged<String> onChoose;

  @override
  State<_LayerList> createState() => _LayerListState();
}

class _LayerListState extends State<_LayerList> {
  /// Where the dragged row would go.
  (String, LayerDrop)? _drop;
  EdgeDraggingAutoScroller? _scroller;

  void _setDrop((String, LayerDrop)? value) {
    if (_drop != value) setState(() => _drop = value);
  }

  bool _allows(String id, String targetId, LayerDrop place) =>
      LayerTree.move(widget.controller.document.layers, id, targetId, place) !=
      null;

  /// The place for a row held over [target] at [part] of its height, null when
  /// it cannot go there.
  LayerDrop? _placeAt(String id, SketchLayer target, double part) {
    final LayerDrop place;
    if (!target.isGroup) {
      place = part < 0.5 ? LayerDrop.above : LayerDrop.below;
    } else if (part < 0.28) {
      place = LayerDrop.above;
    } else {
      // Below an open group is where its first member is.
      place = part > 0.72 && target.collapsed
          ? LayerDrop.below
          : LayerDrop.into;
    }
    return _allows(id, target.id, place) ? place : null;
  }

  Widget _target(SketchLayer layer, Widget child) {
    return Builder(
      key: ValueKey(layer.id),
      builder: (context) => DragTarget<String>(
        onMove: (details) {
          final box = context.findRenderObject()! as RenderBox;
          final y = box.globalToLocal(details.offset).dy;
          final place = _placeAt(details.data, layer, y / box.size.height);
          _setDrop(place == null ? null : (layer.id, place));
        },
        onLeave: (_) {
          if (_drop?.$1 == layer.id) _setDrop(null);
        },
        onAcceptWithDetails: _accept,
        builder: (context, _, _) => child,
      ),
    );
  }

  void _accept(DragTargetDetails<String> details) {
    final drop = _drop;
    if (drop == null) return;
    _setDrop(null);
    widget.controller.moveLayerTo(details.data, drop.$1, drop.$2);
  }

  /// Scrolls the list while a row is held at its edge.
  void _dragged(BuildContext rowContext, DragUpdateDetails details) {
    _scroller ??= EdgeDraggingAutoScroller(
      Scrollable.of(rowContext),
      velocityScalar: 25,
    );
    _scroller!.startAutoScrollIfNecessary(
      Rect.fromCenter(center: details.globalPosition, width: 1, height: 56),
    );
  }

  void _dragEnded() {
    _scroller?.stopAutoScroll();
    _scroller = null;
    if (mounted) _setDrop(null);
  }

  @override
  void dispose() {
    _scroller?.stopAutoScroll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final layers = controller.document.layers;
    final rows = [
      for (final layer in layers.reversed)
        if (!LayerTree.ancestors(layers, layer).any((g) => g.collapsed)) layer,
    ];
    final lowest = rows.lastWhere((l) => l.parentId == null);
    final belowAll = (lowest.id, LayerDrop.below);
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      children: [
        for (final layer in rows)
          _target(
            layer,
            _LayerRow(
              controller: controller,
              layer: layer,
              depth: LayerTree.depthOf(layers, layer),
              active: layer.id == controller.document.activeLayerId,
              chosen: widget.chosen.contains(layer.id),
              choosing: widget.chosen.isNotEmpty,
              drop: _drop?.$1 == layer.id ? _drop!.$2 : null,
              onChoose: () => widget.onChoose(layer.id),
              onDragged: _dragged,
              onDragEnded: _dragEnded,
            ),
          ),
        // The only way to below an open group that is the lowest entry.
        DragTarget<String>(
          onMove: (details) => _setDrop(
            _allows(details.data, lowest.id, LayerDrop.below) ? belowAll : null,
          ),
          onLeave: (_) => _setDrop(null),
          onAcceptWithDetails: _accept,
          builder: (context, _, _) => SizedBox(
            height: 36,
            child: lowest.isGroup && !lowest.collapsed && _drop == belowAll
                ? const Align(
                    alignment: Alignment.topCenter,
                    child: _DropLine(indent: 0),
                  )
                : null,
          ),
        ),
      ],
    );
  }
}

/// Shows between which rows a dragged one will be put.
class _DropLine extends StatelessWidget {
  const _DropLine({required this.indent});

  final double indent;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: EdgeInsets.only(left: indent),
      height: 4,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}

class _LayerRow extends StatelessWidget {
  const _LayerRow({
    required this.controller,
    required this.layer,
    required this.depth,
    required this.active,
    required this.chosen,
    required this.choosing,
    required this.drop,
    required this.onChoose,
    required this.onDragged,
    required this.onDragEnded,
  });

  final DrawingController controller;
  final SketchLayer layer;
  final int depth;
  final bool active;

  /// Picked together with others; [choosing] when any layer is.
  final bool chosen;
  final bool choosing;

  /// Where a dragged row would be put next to this one.
  final LayerDrop? drop;
  final VoidCallback onChoose;
  final void Function(BuildContext context, DragUpdateDetails details)
  onDragged;
  final VoidCallback onDragEnded;

  static const double _step = 12;

  /// Deeper rows are not indented further, their name would no longer fit.
  static const int _maxSteps = 4;

  /// A name narrower than this gets the place of the lock button, which is in
  /// the menu too, and narrower than [_crampedName] smaller pictures.
  static const double _roomyName = 86;
  static const double _crampedName = 60;

  void _tap() {
    final keyboard = HardwareKeyboard.instance;
    if (choosing || keyboard.isControlPressed || keyboard.isMetaPressed) {
      onChoose();
    } else {
      controller.setActiveLayer(layer.id);
    }
  }

  void _edit({required bool mask}) {
    if (choosing) return onChoose();
    controller
      ..setActiveLayer(layer.id)
      ..setEditingMask(mask);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final indent = math.min(depth, _maxSteps) * _step;
    final into = drop == LayerDrop.into;

    return Stack(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(indent, 2, 0, 2),
          child: Material(
            color: active
                ? colors.primaryContainer
                : chosen
                ? colors.secondaryContainer
                : Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: into || chosen
                  ? BorderSide(color: colors.primary, width: into ? 3 : 1.5)
                  : BorderSide.none,
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: _tap,
              onLongPress: onChoose,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                child: LayoutBuilder(
                  builder: (context, constraints) =>
                      _content(context, constraints.maxWidth),
                ),
              ),
            ),
          ),
        ),
        if (drop == LayerDrop.above)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _DropLine(indent: indent),
          ),
        if (drop == LayerDrop.below && !(layer.isGroup && !layer.collapsed))
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: _DropLine(indent: indent),
          ),
      ],
    );
  }

  Widget _content(BuildContext context, double width) {
    final s = AppStrings.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final mask = layer.mask;

    // Handle, picture, gap, visibility and menu, then what only some have.
    final nameWidth =
        width -
        (24 + 48 + 10 + 34 + 48) -
        (layer.isGroup ? 26 : 0) -
        (layer.clipped ? 18 : 0) -
        (mask != null ? 44 : 0);
    final cramped = nameWidth < _crampedName;
    final members = layer.isGroup
        ? controller.document.layers.where((l) => l.parentId == layer.id).length
        : layer.strokes.length;

    return Row(
      children: [
        _DragHandle(
          layer: layer,
          onDragged: onDragged,
          onDragEnded: onDragEnded,
        ),
        const SizedBox(width: 2),
        if (layer.isGroup)
          SizedBox(
            width: 26,
            height: 48,
            child: Tooltip(
              message: layer.collapsed ? s.expandGroup : s.collapseGroup,
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () =>
                    controller.setGroupCollapsed(layer.id, !layer.collapsed),
                child: Icon(
                  layer.collapsed
                      ? FluentIcons.chevron_right_24_regular
                      : FluentIcons.chevron_down_24_regular,
                  size: 16,
                ),
              ),
            ),
          ),
        if (layer.clipped)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Tooltip(
              message: s.clipLayer,
              child: Icon(
                FluentIcons.arrow_down_left_24_regular,
                size: 14,
                color: colors.primary,
              ),
            ),
          ),
        Opacity(
          opacity: controller.document.isShown(layer) ? 1 : 0.45,
          child: _picture(
            context,
            size: cramped ? 36 : 48,
            isTarget: active && !controller.editingMask,
            tooltip: mask == null ? null : s.editLayerContent,
            onTap: mask == null ? null : () => _edit(mask: false),
            child: layer.isGroup
                ? Icon(
                    layer.collapsed
                        ? FluentIcons.folder_24_regular
                        : FluentIcons.folder_open_24_regular,
                    color: active ? colors.onPrimaryContainer : null,
                  )
                : CustomPaint(
                    painter: LayerThumbnailPainter(
                      controller: controller,
                      layer: layer,
                      isDark: theme.brightness == Brightness.dark,
                    ),
                    child: const SizedBox.expand(),
                  ),
          ),
        ),
        if (mask != null) ...[
          const SizedBox(width: 4),
          _picture(
            context,
            size: cramped ? 32 : 40,
            isTarget: active && controller.editingMask,
            tooltip: s.editMask,
            onTap: () => _edit(mask: true),
            child: Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: MaskThumbnailPainter(
                    controller: controller,
                    layer: layer,
                  ),
                ),
                if (!mask.enabled)
                  ColoredBox(
                    color: colors.errorContainer.withValues(alpha: 0.75),
                    child: Icon(
                      FluentIcons.eye_off_24_regular,
                      size: 18,
                      color: colors.onErrorContainer,
                    ),
                  ),
              ],
            ),
          ),
        ],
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
                        color: active ? colors.onPrimaryContainer : null,
                        fontWeight: active ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                  if (controller.document.isLocked(layer)) ...[
                    const SizedBox(width: 4),
                    Icon(
                      FluentIcons.lock_closed_24_regular,
                      size: 13,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                  if (layer.alphaLock && !cramped) ...[
                    const SizedBox(width: 4),
                    const _AlphaLockBadge(),
                  ],
                  if (!layer.visible && !cramped) ...[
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
                  '$members',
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
        if (nameWidth - 34 >= _roomyName)
          _TinyIcon(
            icon: layer.locked
                ? FluentIcons.lock_closed_24_regular
                : FluentIcons.lock_open_24_regular,
            tooltip: layer.locked ? s.unlockLayer : s.lockLayer,
            onTap: () => controller.toggleLayerLock(layer.id),
          ),
        SizedBox(
          width: cramped ? 34 : 48,
          child: _LayerMenu(controller: controller, layer: layer),
        ),
      ],
    );
  }

  /// A small picture; the outlined one is what drawing goes into.
  Widget _picture(
    BuildContext context, {
    required double size,
    required bool isTarget,
    required Widget child,
    String? tooltip,
    VoidCallback? onTap,
  }) {
    final colors = Theme.of(context).colorScheme;
    final picture = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isTarget
              ? colors.primary
              : colors.outlineVariant.withValues(alpha: 0.7),
          width: isTarget ? 2 : 1,
        ),
      ),
      child: ClipRRect(borderRadius: BorderRadius.circular(9), child: child),
    );
    if (onTap == null) return picture;
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: picture,
      ),
    );
  }
}

/// Starts dragging a row. Kept alive meanwhile: the list may scroll the row
/// away, and it is the one that hears about the end of the drag.
class _DragHandle extends StatefulWidget {
  const _DragHandle({
    required this.layer,
    required this.onDragged,
    required this.onDragEnded,
  });

  final SketchLayer layer;
  final void Function(BuildContext context, DragUpdateDetails details)
  onDragged;
  final VoidCallback onDragEnded;

  @override
  State<_DragHandle> createState() => _DragHandleState();
}

class _DragHandleState extends State<_DragHandle>
    with AutomaticKeepAliveClientMixin {
  bool _dragging = false;

  @override
  bool get wantKeepAlive => _dragging;

  void _setDragging(bool value) {
    _dragging = value;
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Draggable<String>(
      data: widget.layer.id,
      maxSimultaneousDrags: 1,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: () => _setDragging(true),
      onDragUpdate: (details) => widget.onDragged(context, details),
      onDragEnd: (_) {
        _setDragging(false);
        widget.onDragEnded();
      },
      feedback: _DragLabel(layer: widget.layer),
      child: SizedBox(
        width: 22,
        height: 48,
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: Icon(
            FluentIcons.arrow_sort_24_regular,
            size: 18,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// What is next to the pointer while a layer is dragged.
class _DragLabel extends StatelessWidget {
  const _DragLabel({required this.layer});

  final SketchLayer layer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Transform.translate(
      offset: const Offset(12, -20),
      child: Material(
        elevation: 6,
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                layer.isGroup
                    ? FluentIcons.folder_24_regular
                    : FluentIcons.layer_24_regular,
                size: 18,
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  layer.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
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
      padding: const EdgeInsets.all(4),
      icon: const Icon(FluentIcons.more_vertical_24_regular, size: 18),
      itemBuilder: (context) => [
        _item('rename', FluentIcons.edit_24_regular, s.renameLayer),
        _item('duplicate', FluentIcons.copy_24_regular, s.duplicateLayer),
        if (layer.isGroup)
          _item('mergeGroup', FluentIcons.merge_24_regular, s.mergeGroup)
        else
          _item('merge', FluentIcons.merge_24_regular, s.mergeDown),
        _item('up', FluentIcons.arrow_up_24_regular, s.moveLayerUp),
        _item('down', FluentIcons.arrow_down_24_regular, s.moveLayerDown),
        const PopupMenuDivider(),
        _item('group', FluentIcons.group_24_regular, s.groupLayers),
        if (layer.isGroup)
          _item('ungroup', FluentIcons.group_dismiss_24_regular, s.ungroup),
        if (_groups.isNotEmpty)
          _item(
            'into',
            FluentIcons.folder_arrow_right_24_regular,
            s.moveToGroup,
          ),
        if (layer.parentId != null)
          _item(
            'out',
            FluentIcons.folder_arrow_up_24_regular,
            s.moveOutOfGroup,
          ),
        const PopupMenuDivider(),
        _item(
          'clip',
          layer.clipped
              ? FluentIcons.checkmark_24_regular
              : FluentIcons.arrow_down_left_24_regular,
          s.clipLayer,
        ),
        if (layer.mask == null)
          _item('mask', FluentIcons.transparency_square_24_regular, s.addMask),
        _item(
          'lock',
          layer.locked
              ? FluentIcons.lock_open_24_regular
              : FluentIcons.lock_closed_24_regular,
          layer.locked ? s.unlockLayer : s.lockLayer,
        ),
        const PopupMenuDivider(),
        if (!layer.isGroup)
          _item('clear', FluentIcons.broom_24_regular, s.clearLayer),
        _item('delete', FluentIcons.delete_24_regular, s.deleteLayer),
      ],
      onSelected: (value) => _onSelected(context, value),
    );
  }

  /// Groups this layer could be moved into, topmost first.
  List<SketchLayer> get _groups {
    final layers = controller.document.layers;
    return [
      for (final group in layers.reversed)
        if (LayerTree.accepts(layers, group.id, layer.id)) group,
    ];
  }

  PopupMenuItem<String> _item(String value, IconData icon, String label) {
    return PopupMenuItem(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 10),
          Flexible(child: Text(label)),
        ],
      ),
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
      case 'mergeGroup':
        await _mergeGroup(context, s);
        break;
      case 'group':
        if (!controller.groupLayers({layer.id}, name: s.groupName)) {
          _showMessage(context, s.groupTooDeep);
        }
        break;
      case 'ungroup':
        _ungroup(context, s);
        break;
      case 'into':
        await _moveToGroup(context, s);
        break;
      case 'out':
        controller.moveOutOfGroup(layer.id);
        break;
      case 'clip':
        if (!layer.clipped && !controller.canClipLayer(layer.id)) {
          _showMessage(context, s.clipNothingBelow);
        } else {
          controller.toggleLayerClipped(layer.id);
        }
        break;
      case 'mask':
        controller.addMask(layer.id, LayerMask.revealAll);
        break;
      case 'lock':
        controller.toggleLayerLock(layer.id);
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
      _showMessage(context, layerMergeMessage(preview, s));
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
      messenger.showSnackBar(
        SnackBar(content: Text(layerMergeMessage(result, s))),
      );
    }
  }

  Future<void> _mergeGroup(BuildContext context, AppStrings s) async {
    final messenger = ScaffoldMessenger.of(context);
    final approved = await _confirm(
      context,
      title: s.mergeGroupTitle,
      body: controller.mergeGroupMakesImage(layer.id)
          ? s.mergeGroupImageBody
          : s.mergeGroupBody,
      confirm: s.mergeGroup,
    );
    if (approved == true) {
      final result = await controller.mergeGroup(layer.id);
      messenger.showSnackBar(
        SnackBar(content: Text(layerMergeMessage(result, s))),
      );
    }
  }

  void _ungroup(BuildContext context, AppStrings s) {
    if (!controller.ungroupLayer(layer.id)) {
      _showMessage(context, s.lastLayerCannotDelete);
    }
  }

  Future<void> _moveToGroup(BuildContext context, AppStrings s) async {
    final groups = _groups;
    final groupId = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s.moveToGroup),
        contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
        children: [
          for (final group in groups)
            ListTile(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              leading: const Icon(FluentIcons.folder_24_regular),
              title: Text(
                group.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => Navigator.pop(context, group.id),
            ),
        ],
      ),
    );
    if (groupId != null) {
      controller.moveLayerTo(layer.id, groupId, LayerDrop.into);
    }
  }

  Future<void> _deleteGroup(BuildContext context, AppStrings s) async {
    final withLayers = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.deleteLayerTitle(layer.name)),
        content: Text(s.deleteGroupBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(context, false),
            icon: const Icon(FluentIcons.group_dismiss_24_regular, size: 18),
            label: Text(s.ungroup),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            icon: const Icon(FluentIcons.delete_24_regular, size: 18),
            label: Text(s.deleteWithLayers),
          ),
        ],
      ),
    );
    if (withLayers == null || !context.mounted) return;
    if (!withLayers) return _ungroup(context, s);
    if (!controller.deleteLayer(layer.id)) {
      _showMessage(context, s.lastLayerCannotDelete);
    }
  }

  Future<void> _clear(BuildContext context, AppStrings s) async {
    if (layer.strokes.isEmpty) return;
    if (controller.document.isLocked(layer)) {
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
    if (layer.isGroup) return _deleteGroup(context, s);
    if (!controller.canDeleteLayer(layer.id)) {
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
          const SizedBox(width: 8),
          FilterChip(
            tooltip: s.clipLayer,
            showCheckmark: false,
            label: const Icon(FluentIcons.arrow_down_left_24_regular, size: 18),
            selected: layer.clipped,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            onSelected: layer.clipped || controller.canClipLayer(layer.id)
                ? (_) => controller.toggleLayerClipped(layer.id)
                : null,
          ),
          if (!layer.isGroup) ...[
            const SizedBox(width: 8),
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
