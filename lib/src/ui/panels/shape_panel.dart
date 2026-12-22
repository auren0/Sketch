import 'dart:async';

import 'package:flutter/material.dart';

import '../../editor/drawing_controller.dart';
import '../../editor/shape_geometry.dart';
import '../../settings.dart';
import '../../strings.dart';
import '../color_picker_dialog.dart';
import '../widgets/sketch_panel.dart';
import '../../../fluent_icons.dart';

/// Options of the shapes tool, shown in a bottom sheet.
class ShapePanelBody extends StatelessWidget {
  const ShapePanelBody({super.key, required this.controller});

  final DrawingController controller;

  Future<void> _pickFillColor(BuildContext context) async {
    final result = await showColorPicker(
      context,
      current: controller.shapeSettings.fillColor ?? controller.currentColor,
      recentColors: controller.recentColors,
      paletteState: controller.paletteState,
      onPaletteChanged: controller.updatePaletteState,
      allowCanvasPick: false,
    );
    final color = result?.color;
    if (color != null) {
      controller.setShapeSettings(
        controller.shapeSettings.withFillColor(color),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = AppStrings.of(context);
        final settings = controller.shapeSettings;
        final kind = controller.shapeKind;
        final kinds = {
          ShapeKind.line: (
            FluentIcons.line_horizontal_1_24_regular,
            s.shapeLine,
          ),
          ShapeKind.rectangle: (
            FluentIcons.square_24_regular,
            s.shapeRectangle,
          ),
          ShapeKind.ellipse: (FluentIcons.circle_24_regular, s.shapeEllipse),
          ShapeKind.triangle: (
            FluentIcons.triangle_24_regular,
            s.shapeTriangle,
          ),
        };

        return SafeArea(
          child: SingleChildScrollView(
            padding: panelScrollPadding(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final entry in kinds.entries)
                      ChoiceChip(
                        avatar: Icon(entry.value.$1, size: 18),
                        showCheckmark: false,
                        label: Text(entry.value.$2),
                        selected: kind == entry.key,
                        onSelected: (_) => controller.setShapeKind(entry.key),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text('${s.strokeWidth}: ${settings.width.round()} px'),
                Slider(
                  value: settings.width.clamp(1, 100).toDouble(),
                  min: 1,
                  max: 100,
                  onChanged: (value) => controller.setShapeSettings(
                    settings.copyWith(width: value),
                  ),
                ),
                SwitchListTile(
                  shape: standaloneTileShape(Theme.of(context).colorScheme),
                  tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
                  title: Text(s.shapeFill),
                  value: settings.fill,
                  onChanged: kind == ShapeKind.line
                      ? null
                      : (value) => controller.setShapeSettings(
                          settings.copyWith(fill: value),
                        ),
                ),
                if (settings.fill && kind != ShapeKind.line) ...[
                  const SizedBox(height: 8),
                  ListTile(
                    shape: standaloneTileShape(Theme.of(context).colorScheme),
                    tileColor: Theme.of(context)
                        .colorScheme
                        .surfaceContainerLow,
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor:
                          settings.fillColor ?? controller.currentColor,
                    ),
                    title: Text(s.fillColor),
                    subtitle: settings.fillColor == null
                        ? Text(s.sameAsStroke)
                        : null,
                    onTap: () => _pickFillColor(context),
                    trailing: settings.fillColor == null
                        ? null
                        : IconButton(
                            tooltip: s.sameAsStroke,
                            icon: const Icon(FluentIcons.link_24_regular),
                            onPressed: () => controller.setShapeSettings(
                              settings.withFillColor(null),
                            ),
                          ),
                  ),
                ],
                const SizedBox(height: 8),
                SwitchListTile(
                  shape: standaloneTileShape(Theme.of(context).colorScheme),
                  tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
                  title: Text(s.constrainShape),
                  value: controller.shapeConstrain,
                  onChanged: controller.setShapeConstrain,
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  shape: standaloneTileShape(Theme.of(context).colorScheme),
                  tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
                  title: Text(s.snapping),
                  value: controller.snap.enabled,
                  onChanged: (value) {
                    controller.setSnapping(value);
                    unawaited(AppScope.maybeOf(context)?.setSnapping(value));
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
