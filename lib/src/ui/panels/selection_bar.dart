import 'package:flutter/material.dart';

import '../../editor/selection_controller.dart';
import '../../strings.dart';
import '../widgets/sketch_panel.dart';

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
                (SelectionShape.rectangle, Icons.crop_square, s.selectRect),
                (SelectionShape.lasso, Icons.gesture, s.selectLasso),
              ])
                button(
                  icon,
                  label,
                  () => selection.setShape(shape),
                  selected: selection.shape == shape,
                ),
              button(Icons.select_all, s.selectAll, selection.selectAll),
              const PanelDivider(vertical: false),
              for (final (mode, icon, label) in [
                (
                  SelectionMode.replace,
                  Icons.radio_button_unchecked,
                  s.selectReplace,
                ),
                (SelectionMode.add, Icons.add_box_outlined, s.selectAdd),
                (
                  SelectionMode.subtract,
                  Icons.indeterminate_check_box_outlined,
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
                Icons.layers_outlined,
                s.selectAllLayers,
                () => selection.setAllLayers(!selection.allLayers),
                selected: selection.allLayers,
              ),
              button(
                Icons.swap_horizontal_circle_outlined,
                s.invertSelection,
                selection.invert,
              ),
              button(
                Icons.content_paste,
                s.pasteSelection,
                selection.hasClipboard ? onPaste : null,
              ),
            ]),
            if (any) ...[
              const SizedBox(height: 4),
              row([
                if (selection.isPending) ...[
                  button(Icons.close, s.cancelTransform, selection.cancel),
                  button(
                    Icons.check,
                    s.applyTransform,
                    selection.apply,
                    selected: true,
                  ),
                  const PanelDivider(vertical: false),
                ],
                button(
                  Icons.delete_outline,
                  s.deleteSelection,
                  selection.delete,
                ),
                button(
                  Icons.library_add_outlined,
                  s.duplicateSelection,
                  onDuplicate,
                ),
                button(
                  Icons.flip,
                  s.flipHorizontal,
                  () => selection.flip(horizontal: true),
                ),
                button(
                  Icons.flip_camera_android_outlined,
                  s.flipVertical,
                  () => selection.flip(horizontal: false),
                ),
                button(
                  selection.proportional
                      ? Icons.lock_outline
                      : Icons.lock_open_outlined,
                  s.keepProportions,
                  selection.requiresProportional
                      ? null
                      : () =>
                            selection.setProportional(!selection.proportional),
                  selected: selection.proportional,
                ),
                const PanelDivider(vertical: false),
                button(Icons.content_copy, s.copySelection, onCopy),
                button(Icons.content_cut, s.cutSelection, onCut),
                button(Icons.deselect, s.deselect, selection.deselect),
              ]),
            ],
          ],
        );
      },
    );
  }
}
