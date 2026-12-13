import 'package:flutter/material.dart';

import '../../editor/drawing_controller.dart';
import '../../models/brush.dart';
import '../../strings.dart';
import '../widgets/sketch_panel.dart';

/// Options of the bucket fill tool, shown in a bottom sheet.
class FillPanelBody extends StatelessWidget {
  const FillPanelBody({super.key, required this.controller});

  final DrawingController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final s = AppStrings.of(context);
        final settings = controller.fillSettings;
        return SafeArea(
          child: SingleChildScrollView(
            padding: panelScrollPadding(context),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.bucketFill,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                Text('${s.fillTolerance}: ${settings.tolerance.round()}%'),
                Slider(
                  value: settings.tolerance,
                  max: 100,
                  onChanged: (value) => controller.setFillSettings(
                    settings.copyWith(tolerance: value),
                  ),
                ),
                Text('${s.fillGapClosing}: ${settings.gap} px'),
                Slider(
                  value: settings.gap.toDouble(),
                  max: FillSettings.maxGap.toDouble(),
                  divisions: FillSettings.maxGap,
                  onChanged: (value) => controller.setFillSettings(
                    settings.copyWith(gap: value.round()),
                  ),
                ),
                SwitchListTile(
                  shape: standaloneTileShape(Theme.of(context).colorScheme),
                  tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
                  title: Text(s.fillSampleAll),
                  value: settings.sampleAll,
                  onChanged: (value) => controller.setFillSettings(
                    settings.copyWith(sampleAll: value),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
