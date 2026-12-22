import 'package:flutter/material.dart';

import '../../editor/drawing_controller.dart';
import '../../editor/symmetry.dart';
import '../../strings.dart';
import '../widgets/sketch_panel.dart';
import '../../../fluent_icons.dart';

/// Symmetry options, shown in a bottom sheet.
class SymmetryPanelBody extends StatelessWidget {
  const SymmetryPanelBody({
    super.key,
    required this.controller,
    required this.onChanged,
    required this.onMoveAxis,
  });

  final DrawingController controller;
  final ValueChanged<SymmetrySettings> onChanged;
  final VoidCallback onMoveAxis;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = AppStrings.of(context);
        final settings = controller.symmetry;
        final modes = {
          SymmetryMode.off: (FluentIcons.dismiss_24_regular, s.symmetryOff),
          SymmetryMode.vertical: (
            FluentIcons.flip_horizontal_24_regular,
            s.symmetryVertical,
          ),
          SymmetryMode.horizontal: (
            FluentIcons.flip_vertical_24_regular,
            s.symmetryHorizontal,
          ),
          SymmetryMode.quad: (FluentIcons.grid_24_regular, s.symmetryQuad),
          SymmetryMode.radial: (
            FluentIcons.arrow_rotate_clockwise_24_regular,
            s.symmetryRadial,
          ),
        };
        final maxSegments = SymmetrySettings.maxSegmentsFor(settings.mirror);

        return SafeArea(
          child: SingleChildScrollView(
            padding: panelScrollPadding(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.symmetry,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final entry in modes.entries)
                      ChoiceChip(
                        avatar: Icon(entry.value.$1, size: 18),
                        showCheckmark: false,
                        label: Text(entry.value.$2),
                        selected: settings.mode == entry.key,
                        onSelected: (_) =>
                            onChanged(settings.copyWith(mode: entry.key)),
                      ),
                  ],
                ),
                if (settings.mode == SymmetryMode.radial) ...[
                  const SizedBox(height: 12),
                  Text('${s.symmetrySegments}: ${settings.effectiveSegments}'),
                  Slider(
                    value: settings.effectiveSegments.toDouble(),
                    min: SymmetrySettings.minSegments.toDouble(),
                    max: maxSegments.toDouble(),
                    divisions: maxSegments - SymmetrySettings.minSegments,
                    onChanged: (value) =>
                        onChanged(settings.copyWith(segments: value.round())),
                  ),
                  SwitchListTile(
                    shape: standaloneTileShape(Theme.of(context).colorScheme),
                    tileColor: Theme.of(context)
                        .colorScheme
                        .surfaceContainerLow,
                    title: Text(s.symmetryMirror),
                    value: settings.mirror,
                    onChanged: (value) =>
                        onChanged(settings.copyWith(mirror: value)),
                  ),
                ],
                if (settings.isActive) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        icon: const Icon(FluentIcons.arrow_move_24_regular),
                        label: Text(s.symmetryMoveAxis),
                        onPressed: onMoveAxis,
                      ),
                      OutlinedButton.icon(
                        icon: const Icon(FluentIcons.target_24_regular),
                        label: Text(s.symmetryResetCenter),
                        onPressed: settings.center == null
                            ? null
                            : () => onChanged(settings.resetCenter()),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
