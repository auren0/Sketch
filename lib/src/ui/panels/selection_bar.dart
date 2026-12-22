import 'package:flutter/material.dart';

import '../../editor/selection_controller.dart';
import '../../strings.dart';
import '../widgets/sketch_panel.dart';
import '../../../fluent_icons.dart';

/// Options and actions of the selection tool, in two scrollable rows.
class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.selection,
    required this.onPaste,
    required this.onDuplicate,
    required this.onCopy,
    required this.onCut,
  });

  final SelectionController selection;
  final VoidCallback onPaste;
  final VoidCallback onDuplicate;
  final VoidCallback onCopy;
  final VoidCallback onCut;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([selection, selection.editor]),
      builder: (context, _) {
        if (!selection.editor.selectActive) return const SizedBox.shrink();
        final s = AppStrings.of(context);

        Widget button(
          IconData icon,
          String tooltip,
          VoidCallback? onTap, {
          bool selected = false,
        }) {
          return SketchIconButton(
            icon: icon,
            tooltip: tooltip,
            selected: selected,
            size: 42,
            onTap: onTap,
          );
        }

        Widget row(List<Widget> children) => SketchPanel(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(mainAxisSize: MainAxisSize.min, children: children),
          ),
        );

        final any = selection.hasSelection;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            row([
              for (final (shape, icon, label) in [
                (
                  SelectionShape.rectangle,
                  FluentIcons.square_24_regular,
                  s.selectRect,
                ),
                (
                  SelectionShape.lasso,
                  FluentIcons.lasso_24_regular,
                  s.selectLasso,
                ),
              ])
                button(
                  icon,
                  label,
                  () => selection.setShape(shape),
                  selected: selection.shape == shape,
                ),
              button(
                FluentIcons.select_all_on_24_regular,
                s.selectAll,
                selection.selectAll,
              ),
              const PanelDivider(vertical: false),
              for (final (mode, icon, label) in [
                (
                  SelectionMode.replace,
                  FluentIcons.circle_24_regular,
                  s.selectReplace,
                ),
                (
                  SelectionMode.add,
                  FluentIcons.add_square_24_regular,
                  s.selectAdd,
                ),
                (
                  SelectionMode.subtract,
                  FluentIcons.subtract_square_24_regular,
                  s.selectSubtract,
                ),
              ])
                button(
                  icon,
                  label,
                  () => selection.setMode(mode),
                  selected: selection.mode == mode,
                ),
              const PanelDivider(vertical: false),
              button(
                FluentIcons.layer_24_regular,
                s.selectAllLayers,
                () => selection.setAllLayers(!selection.allLayers),
                selected: selection.allLayers,
              ),
              button(
                FluentIcons.arrow_swap_24_regular,
                s.invertSelection,
                selection.invert,
              ),
              button(
                FluentIcons.clipboard_paste_24_regular,
                s.pasteSelection,
                selection.hasClipboard ? onPaste : null,
              ),
            ]),
            if (any) ...[
              const SizedBox(height: 4),
              row([
                if (selection.isPending) ...[
                  button(
                    FluentIcons.dismiss_24_regular,
                    s.cancelTransform,
                    selection.cancel,
                  ),
                  button(
                    FluentIcons.checkmark_24_regular,
                    s.applyTransform,
                    selection.apply,
                    selected: true,
                  ),
                  const PanelDivider(vertical: false),
                ],
                button(
                  FluentIcons.delete_24_regular,
                  s.deleteSelection,
                  selection.delete,
                ),
                button(
                  FluentIcons.collections_add_24_regular,
                  s.duplicateSelection,
                  onDuplicate,
                ),
                button(
                  FluentIcons.flip_horizontal_24_regular,
                  s.flipHorizontal,
                  () => selection.flip(horizontal: true),
                ),
                button(
                  FluentIcons.flip_vertical_24_regular,
                  s.flipVertical,
                  () => selection.flip(horizontal: false),
                ),
                button(
                  selection.proportional
                      ? FluentIcons.lock_closed_24_regular
                      : FluentIcons.lock_open_24_regular,
                  s.keepProportions,
                  selection.requiresProportional
                      ? null
                      : () =>
                            selection.setProportional(!selection.proportional),
                  selected: selection.proportional,
                ),
                const PanelDivider(vertical: false),
                button(FluentIcons.copy_24_regular, s.copySelection, onCopy),
                button(FluentIcons.cut_24_regular, s.cutSelection, onCut),
                button(
                  FluentIcons.select_all_off_24_regular,
                  s.deselect,
                  selection.deselect,
                ),
              ]),
            ],
          ],
        );
      },
    );
  }
}
