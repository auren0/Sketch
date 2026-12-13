import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../../fluent_icons.dart';
import '../../models/brush.dart';
import '../../models/stroke.dart';
import '../../rendering/stroke_renderer.dart';
import '../../strings.dart';
import '../../editor/drawing_controller.dart';
import '../tool_icons.dart';
import '../widgets/sketch_panel.dart';

class BrushPanelBody extends StatelessWidget {
  const BrushPanelBody({super.key, required this.controller});

  final DrawingController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = AppStrings.of(context);
        final theme = Theme.of(context);
        final brush = controller.currentBrush;
        final isPixel = brush.tool == EditorTool.pixel;

        return SingleChildScrollView(
          padding: panelScrollPadding(context),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(iconForTool(brush.tool), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      s.toolLabel(brush.tool),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                height: 74,
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.5,
                    ),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: CustomPaint(
                    painter: _BrushPreviewPainter(brush),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
              _PanelSlider(
                label: s.size,
                display: '${brush.size.round()} px',
                value: brush.size.clamp(1, 200).toDouble(),
                min: 1,
                max: 200,
                onChanged: controller.setBrushSize,
              ),
              _PanelSlider(
                label: s.opacity,
                display: '${(brush.opacity * 100).round()}%',
                value: brush.opacity,
                min: 0.01,
                max: 1,
                onChanged: controller.setBrushOpacity,
              ),
              _PanelSlider(
                label: s.hardness,
                display: isPixel ? '—' : '${(brush.hardness * 100).round()}%',
                value: brush.hardness,
                min: 0,
                max: 1,
                onChanged: isPixel ? null : controller.setBrushHardness,
              ),
              if (isPixel)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    s.hardnessPixelUnavailable,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              _PanelSlider(
                label: s.smoothing,
                display: '${(brush.smoothing * 100).round()}%',
                value: brush.smoothing.clamp(0, 1).toDouble(),
                min: 0,
                max: 1,
                onChanged: controller.setBrushSmoothing,
              ),
              if (brush.tool != EditorTool.eraser && !isPixel)
                _PanelSlider(
                  label: s.stabilization,
                  display: '${controller.stabilization.round()}',
                  value: controller.stabilization,
                  min: 0,
                  max: 100,
                  onChanged: controller.setStabilization,
                ),
              _PanelSlider(
                label: s.spacing,
                display: brush.spacing.toStringAsFixed(2),
                value: brush.spacing.clamp(0.03, 1.5).toDouble(),
                min: 0.03,
                max: 1.5,
                onChanged: controller.setBrushSpacing,
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                shape: standaloneTileShape(theme.colorScheme),
                tileColor: theme.colorScheme.surfaceContainerLow,
                value: brush.pressureEnabled,
                onChanged: brush.tool.supportsPressure
                    ? controller.setPressureEnabled
                    : null,
                title: Text(s.pressure, style: theme.textTheme.bodyLarge),
                subtitle: Text(
                  s.pressureHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                shape: standaloneTileShape(theme.colorScheme),
                tileColor: theme.colorScheme.surfaceContainerLow,
                value: brush.tiltEnabled,
                onChanged: brush.tool.supportsTilt
                    ? controller.setTiltEnabled
                    : null,
                title: Text(s.tilt, style: theme.textTheme.bodyLarge),
                subtitle: Text(
                  s.tiltHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: controller.resetCurrentBrush,
                      icon: const Icon(
                        FluentIcons.arrow_undo_24_regular,
                        size: 18,
                      ),
                      label: Text(s.resetBrush),
                    ),
                  ),
                ],
              ),
              PanelSectionTitle(text: s.presets),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (
                    var index = 0;
                    index < builtInBrushPresets.length;
                    index++
                  )
                    _PresetChip(
                      icon: iconForTool(builtInBrushPresets[index].spec.tool),
                      label: s.presetLabel(
                        builtInBrushPresets[index].id,
                        builtInBrushPresets[index].label,
                      ),
                      onTap: () => controller.applyBrushSpec(
                        builtInBrushPresets[index].spec,
                      ),
                    ),
                ],
              ),
              if (controller.recentBrushes.isNotEmpty) ...[
                PanelSectionTitle(text: s.recentBrushes),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final recent in controller.recentBrushes)
                      _PresetChip(
                        icon: iconForTool(recent.tool),
                        label:
                            '${s.toolLabel(recent.tool)} · ${recent.size.round()}',
                        color: recent.color,
                        onTap: () => controller.applyBrushSpec(
                          recent,
                          preserveColor: false,
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }
}

class _PanelSlider extends StatelessWidget {
  const _PanelSlider({
    required this.label,
    required this.display,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final String display;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
            Text(
              display,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max).toDouble(),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ActionChip(
      avatar: color == null
          ? Icon(icon, size: 16)
          : Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: colors.outlineVariant),
              ),
            ),
      label: Text(label),
      onPressed: onTap,
    );
  }
}

class _BrushPreviewPainter extends CustomPainter {
  const _BrushPreviewPainter(this.brush);

  final BrushSpec brush;

  @override
  void paint(Canvas canvas, Size size) {
    final previewSize = math.min(brush.size, size.height * 0.55);
    final spec = brush.copyWith(size: math.max(1, previewSize));

    if (brush.tool == EditorTool.eraser) {
      // A clear blend on an empty preview canvas would be invisible, so show
      // the eraser against a sample stroke.
      final sample = <StrokePoint>[];
      for (var index = 0; index <= 30; index++) {
        final t = index / 30;
        sample.add(
          StrokePoint(
            position: Offset(14 + t * (size.width - 28), size.height / 2),
            pressure: 1,
            tilt: 0,
          ),
        );
      }
      canvas.saveLayer(Offset.zero & size, Paint());
      StrokeRenderer.paintLive(
        canvas,
        brush: BrushSpec.defaults(EditorTool.ink).copyWith(
          size: math.min(14, size.height * 0.3),
          color: const Color(0xFF9A9AA0),
        ),
        points: sample,
        seed: 1,
      );
      StrokeRenderer.paintLive(canvas, brush: spec, points: sample, seed: 42);
      canvas.restore();
      return;
    }

    final points = <StrokePoint>[];
    const count = 70;

    for (var index = 0; index <= count; index++) {
      final t = index / count;
      points.add(
        StrokePoint(
          position: Offset(
            14 + t * (size.width - 28),
            size.height / 2 + math.sin(t * math.pi * 2.2) * size.height * 0.18,
          ),
          pressure: 0.45 + 0.55 * math.sin(t * math.pi),
          tilt: 0,
        ),
      );
    }

    StrokeRenderer.paintLive(canvas, brush: spec, points: points, seed: 42);
  }

  @override
  bool shouldRepaint(_BrushPreviewPainter oldDelegate) {
    return oldDelegate.brush.signature != brush.signature;
  }
}
