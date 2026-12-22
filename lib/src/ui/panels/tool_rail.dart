import 'package:flutter/material.dart';

import '../../../fluent_icons.dart';
import '../../editor/drawing_controller.dart';
import '../../models/brush.dart';
import '../../strings.dart';
import '../tool_icons.dart';
import '../widgets/sketch_panel.dart';

class ToolRail extends StatelessWidget {
  const ToolRail({
    super.key,
    required this.controller,
    required this.axis,
    required this.onColorTap,
    required this.onBrushSettings,
    required this.onLayers,
    required this.onShapes,
    required this.onFill,
    required this.onText,
    required this.onSymmetry,
    this.brushSettingsOpen = false,
    this.layersOpen = false,
  });

  final DrawingController controller;
  final Axis axis;
  final VoidCallback onColorTap;
  final VoidCallback onBrushSettings;
  final VoidCallback onLayers;
  final VoidCallback onShapes;
  final VoidCallback onFill;
  final VoidCallback onSymmetry;
  final VoidCallback onText;
  final bool brushSettingsOpen;
  final bool layersOpen;

  static const double _buttonSize = 44;
  static const double _itemGap = 2;

  static const List<EditorTool> tools = [
    EditorTool.pencil,
    EditorTool.ink,
    EditorTool.marker,
    EditorTool.highlighter,
    EditorTool.airbrush,
    EditorTool.pixel,
  ];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final s = AppStrings.of(context);
    final vertical = axis == Axis.vertical;
    const buttonSize = _buttonSize;

    final drawingGroup = <Widget>[
      for (final tool in tools)
        SketchIconButton(
          icon: iconForTool(tool),
          tooltip: '${s.toolLabel(tool)}  •  ${_shortcut(tool)}',
          selected: _isSelected(tool),
          size: buttonSize,
          onTap: () => controller.setTool(tool),
        ),
      SketchIconButton(
        icon: FluentIcons.eraser_24_regular,
        tooltip: '${s.toolLabel(EditorTool.eraser)}  •  E',
        selected: _isSelected(EditorTool.eraser),
        size: buttonSize,
        onTap: () => controller.setTool(EditorTool.eraser),
      ),
    ];

    final creationGroup = <Widget>[
      SketchIconButton(
        icon: FluentIcons.color_fill_24_regular,
        tooltip: '${s.bucketFill}  •  G',
        selected: controller.fillActive,
        size: buttonSize,
        onTap: onFill,
      ),
      SketchIconButton(
        icon: FluentIcons.shapes_24_regular,
        tooltip: s.shapes,
        selected: controller.shapeKind != null,
        size: buttonSize,
        onTap: onShapes,
      ),
      SketchIconButton(
        icon: FluentIcons.text_t_24_regular,
        tooltip: '${s.textTool}  •  T',
        selected: controller.textActive,
        size: buttonSize,
        onTap: onText,
      ),
    ];

    final transformGroup = <Widget>[
      SketchIconButton(
        icon: FluentIcons.select_object_24_regular,
        tooltip: '${s.selectTool}  •  M',
        selected: controller.selectActive,
        size: buttonSize,
        onTap: controller.selectSelectionTool,
      ),
      SketchIconButton(
        icon: FluentIcons.flip_horizontal_24_regular,
        tooltip: s.symmetry,
        selected: controller.symmetry.isActive,
        size: buttonSize,
        onTap: onSymmetry,
      ),
    ];

    final colorGroup = <Widget>[
      SketchIconButton(
        icon: FluentIcons.eyedropper_24_regular,
        tooltip: '${s.toolLabel(EditorTool.eyedropper)}  •  I',
        selected: controller.selectedTool == EditorTool.eyedropper,
        size: buttonSize,
        onTap: () => controller.setTool(EditorTool.eyedropper),
      ),
      _ColorButton(
        color: controller.currentColor,
        tooltip: s.color,
        onTap: onColorTap,
        size: buttonSize,
      ),
    ];

    final panelGroup = <Widget>[
      SketchIconButton(
        icon: FluentIcons.options_24_regular,
        tooltip: s.brushSettings,
        selected: brushSettingsOpen,
        isPanel: true,
        size: buttonSize,
        onTap: onBrushSettings,
      ),
    ];

    // Pinned outside the scrolling area: it never has to be searched for.
    final layersButton = SketchIconButton(
      icon: FluentIcons.layer_24_regular,
      tooltip: s.layers,
      label: s.layers,
      selected: layersOpen,
      isPanel: true,
      size: buttonSize,
      onTap: onLayers,
    );

    final groups = [
      drawingGroup,
      creationGroup,
      transformGroup,
      colorGroup,
      panelGroup,
    ];
    final children = <Widget>[];
    for (var g = 0; g < groups.length; g++) {
      if (g > 0) children.add(PanelDivider(vertical: vertical));
      final group = groups[g];
      for (var i = 0; i < group.length; i++) {
        if (i > 0) {
          children.add(
            vertical
                ? const SizedBox(height: _itemGap)
                : const SizedBox(width: _itemGap),
          );
        }
        children.add(group[i]);
      }
    }

    final pinnedDivider = Center(
      widthFactor: 1,
      heightFactor: 1,
      child: PanelDivider(vertical: vertical),
    );
    final pinned = Center(widthFactor: 1, heightFactor: 1, child: layersButton);
    final scroller = Flexible(
      child: _ScrollHints(
        axis: axis,
        child: Flex(
          direction: axis,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
    final content = Flex(
      direction: axis,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [scroller, pinnedDivider, pinned],
    );

    return SketchPanel(
      padding: vertical
          ? const EdgeInsets.all(4)
          : const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: vertical
          ? SizedBox(width: 56, child: content)
          : SizedBox(height: 52, child: content),
    );
  }

  bool _isSelected(EditorTool tool) =>
      controller.shapeKind == null &&
      !controller.fillActive &&
      !controller.selectActive &&
      !controller.textActive &&
      controller.selectedTool == tool;

  String _shortcut(EditorTool tool) {
    final index = tools.indexOf(tool);
    return index < 0 ? '' : '${index + 1}';
  }
}

/// Scrolls the rail and shows that there is more of it: a thin scrollbar and
/// a fading arrow at each edge that still hides buttons.
class _ScrollHints extends StatefulWidget {
  const _ScrollHints({required this.axis, required this.child});

  final Axis axis;
  final Widget child;

  @override
  State<_ScrollHints> createState() => _ScrollHintsState();
}

class _ScrollHintsState extends State<_ScrollHints> {
  final ScrollController _scroll = ScrollController();
  bool _before = false;
  bool _after = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _update(ScrollMetrics metrics) {
    final before = metrics.extentBefore > 0.5;
    final after = metrics.extentAfter > 0.5;
    if (before != _before || after != _after) {
      setState(() {
        _before = before;
        _after = after;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) => _update(notification.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) => _update(notification.metrics),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            // One scrollbar only: desktop platforms would add their own.
            ScrollConfiguration(
              behavior: ScrollConfiguration.of(context)
                  .copyWith(scrollbars: false),
              child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                thickness: 3,
                radius: const Radius.circular(2),
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: widget.axis,
                  child: widget.child,
                ),
              ),
            ),
            if (_before) _edge(context, start: true),
            if (_after) _edge(context, start: false),
          ],
        ),
      ),
    );
  }

  Widget _edge(BuildContext context, {required bool start}) {
    final colors = Theme.of(context).colorScheme;
    final vertical = widget.axis == Axis.vertical;
    final outer = vertical
        ? (start ? Alignment.topCenter : Alignment.bottomCenter)
        : (start ? Alignment.centerLeft : Alignment.centerRight);
    return Positioned(
      left: vertical || start ? 0 : null,
      right: vertical || !start ? 0 : null,
      top: !vertical || start ? 0 : null,
      bottom: !vertical || !start ? 0 : null,
      width: vertical ? null : 24,
      height: vertical ? 24 : null,
      child: IgnorePointer(
        child: DecoratedBox(
          key: ValueKey<String>(start ? 'rail-more-start' : 'rail-more-end'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: outer,
              end: -outer,
              colors: [colors.surface, colors.surface.withValues(alpha: 0)],
            ),
          ),
          child: Align(
            alignment: outer,
            child: Icon(
              vertical
                  ? (start
                        ? FluentIcons.chevron_up_24_regular
                        : FluentIcons.chevron_down_24_regular)
                  : (start
                        ? FluentIcons.chevron_left_24_regular
                        : FluentIcons.chevron_right_24_regular),
              size: 18,
              color: colors.primary,
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorButton extends StatelessWidget {
  const _ColorButton({
    required this.color,
    required this.tooltip,
    required this.onTap,
    required this.size,
  });

  final Color color;
  final String tooltip;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            width: size,
            height: size,
            child: Center(
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: colors.onSurface.withValues(alpha: 0.35),
                    width: 2,
                  ),
                  boxShadow: const [
                    BoxShadow(color: Color(0x22000000), blurRadius: 4),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
