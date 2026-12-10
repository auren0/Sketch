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
  final bool brushSettingsOpen;
  final bool layersOpen;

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
    final compact = !vertical;

    final drawingTools = <Widget>[
      for (final tool in tools)
        SketchIconButton(
          icon: iconForTool(tool),
          tooltip: '${s.toolLabel(tool)}  •  ${_shortcut(tool)}',
          selected: _isSelected(tool),
          size: compact ? 42 : 46,
          onTap: () => controller.setTool(tool),
        ),
      SketchIconButton(
        icon: FluentIcons.eraser_24_regular,
        tooltip: '${s.toolLabel(EditorTool.eraser)}  •  E',
        selected: _isSelected(EditorTool.eraser),
        size: compact ? 42 : 46,
        onTap: () => controller.setTool(EditorTool.eraser),
      ),
      SketchIconButton(
        icon: Icons.format_color_fill,
        tooltip: '${s.bucketFill}  •  G',
        selected: controller.fillActive,
        size: compact ? 42 : 46,
        onTap: onFill,
      ),
      SketchIconButton(
        icon: Icons.highlight_alt,
        tooltip: '${s.selectTool}  •  M',
        selected: controller.selectActive,
        size: compact ? 42 : 46,
        onTap: controller.selectSelectionTool,
      ),
      SketchIconButton(
        icon: Icons.category_outlined,
        tooltip: s.shapes,
        selected: controller.shapeKind != null,
        size: compact ? 42 : 46,
        onTap: onShapes,
      ),
      SketchIconButton(
        icon: FluentIcons.eyedropper_24_regular,
        tooltip: '${s.toolLabel(EditorTool.eyedropper)}  •  I',
        selected: controller.selectedTool == EditorTool.eyedropper,
        size: compact ? 42 : 46,
        onTap: () => controller.setTool(EditorTool.eyedropper),
      ),
      _ColorButton(
        color: controller.currentColor,
        tooltip: s.color,
        onTap: onColorTap,
        size: compact ? 42 : 46,
      ),
    ];

    final editorPanels = <Widget>[
      SketchIconButton(
        icon: FluentIcons.paint_brush_24_regular,
        tooltip: s.brushSettings,
        selected: brushSettingsOpen,
        isPanel: true,
        size: compact ? 42 : 46,
        onTap: onBrushSettings,
      ),
      SketchIconButton(
        icon: FluentIcons.layer_24_regular,
        tooltip: s.layers,
        selected: layersOpen,
        isPanel: true,
        size: compact ? 42 : 46,
        onTap: onLayers,
      ),
    ];

    final children = <Widget>[
      ...drawingTools,
      PanelDivider(vertical: vertical),
      ...editorPanels,
    ];

    if (vertical) {
      return SketchPanel(
        padding: const EdgeInsets.all(4),
        child: SizedBox(
          width: 56,
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      );
    }

    return SketchPanel(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: SizedBox(
        height: 52,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }

  bool _isSelected(EditorTool tool) =>
      controller.shapeKind == null &&
      !controller.fillActive &&
      !controller.selectActive &&
      controller.selectedTool == tool;

  String _shortcut(EditorTool tool) {
    final index = tools.indexOf(tool);
    return index < 0 ? '' : '${index + 1}';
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
