import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../fluent_icons.dart';
import '../../strings.dart';
import '../../editor/drawing_controller.dart';
import '../widgets/sketch_panel.dart';

class ZoomControls extends StatelessWidget {
  const ZoomControls({
    super.key,
    required this.controller,
    this.compact = false,
  });

  final DrawingController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: controller.zoomPercentNotifier,
      builder: (context, zoomPercent, _) {
        final s = AppStrings.of(context);
        final theme = Theme.of(context);

        return SketchPanel(
          padding: const EdgeInsets.all(4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ValueListenableBuilder<int>(
                valueListenable: controller.rotationDegreesNotifier,
                builder: (context, degrees, _) {
                  if (degrees == 0 && !controller.viewport.isRotated) {
                    return const SizedBox.shrink();
                  }
                  return SketchIconButton(
                    icon: FluentIcons.compass_northwest_24_regular,
                    tooltip: '${s.rotationReset} ($degrees°)',
                    size: compact ? 38 : 40,
                    onTap: controller.resetRotation,
                  );
                },
              ),
              SketchIconButton(
                icon: FluentIcons.zoom_out_24_regular,
                tooltip: s.zoomOut,
                size: compact ? 38 : 40,
                onTap: () => controller.zoomOut(),
              ),
              Tooltip(
                message: s.zoomReset,
                child: InkWell(
                  onTap: controller.resetZoom,
                  borderRadius: BorderRadius.circular(10),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 54),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        s.zoomPercent(zoomPercent),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontFeatures: const [ui.FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SketchIconButton(
                icon: FluentIcons.zoom_in_24_regular,
                tooltip: s.zoomIn,
                size: compact ? 38 : 40,
                onTap: () => controller.zoomIn(),
              ),
              SketchIconButton(
                icon: FluentIcons.zoom_fit_24_regular,
                tooltip: s.zoomFit,
                size: compact ? 38 : 40,
                onTap: controller.fitToView,
              ),
            ],
          ),
        );
      },
    );
  }
}
