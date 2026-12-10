import 'package:flutter/material.dart';

import '../../editor/drawing_controller.dart';
import '../../editor/shape_geometry.dart';
import '../../strings.dart';
import '../color_picker_dialog.dart';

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
          ShapeKind.line: (Icons.horizontal_rule, s.shapeLine),
          ShapeKind.rectangle: (Icons.crop_square, s.shapeRectangle),
          ShapeKind.ellipse: (Icons.circle_outlined, s.shapeEllipse),
          ShapeKind.triangle: (Icons.change_history, s.shapeTriangle),
        };

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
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
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.shapeFill),
                  value: settings.fill,
                  onChanged: kind == ShapeKind.line
                      ? null
                      : (value) => controller.setShapeSettings(
                          settings.copyWith(fill: value),
                        ),
                ),
                if (settings.fill && kind != ShapeKind.line)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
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
                            icon: const Icon(Icons.link),
                            onPressed: () => controller.setShapeSettings(
                              settings.withFillColor(null),
                            ),
                          ),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.constrainShape),
                  value: controller.shapeConstrain,
                  onChanged: controller.setShapeConstrain,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
