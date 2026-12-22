import 'package:flutter/material.dart';

import '../../../fluent_icons.dart';
import '../../models/layer.dart';
import '../../strings.dart';
import '../widgets/sketch_panel.dart';

/// Regular and filled (selected) glyph of a blend mode.
(IconData, IconData) blendModeIcons(LayerBlendMode mode) => switch (mode) {
  LayerBlendMode.normal => (
    FluentIcons.circle_24_regular,
    FluentIcons.circle_24_filled,
  ),
  LayerBlendMode.multiply => (
    FluentIcons.dismiss_square_24_regular,
    FluentIcons.dismiss_square_24_filled,
  ),
  LayerBlendMode.darken => (
    FluentIcons.weather_moon_24_regular,
    FluentIcons.weather_moon_24_filled,
  ),
  LayerBlendMode.colorBurn => (
    FluentIcons.fire_24_regular,
    FluentIcons.fire_24_filled,
  ),
  LayerBlendMode.screen => (
    FluentIcons.brightness_high_24_regular,
    FluentIcons.brightness_high_24_filled,
  ),
  LayerBlendMode.lighten => (
    FluentIcons.weather_sunny_24_regular,
    FluentIcons.weather_sunny_24_filled,
  ),
  LayerBlendMode.colorDodge => (
    FluentIcons.flash_24_regular,
    FluentIcons.flash_24_filled,
  ),
  LayerBlendMode.overlay => (
    FluentIcons.square_multiple_24_regular,
    FluentIcons.square_multiple_24_filled,
  ),
  LayerBlendMode.softLight => (
    FluentIcons.brightness_low_24_regular,
    FluentIcons.brightness_low_24_filled,
  ),
  LayerBlendMode.hardLight => (
    FluentIcons.lightbulb_24_regular,
    FluentIcons.lightbulb_24_filled,
  ),
  LayerBlendMode.difference => (
    FluentIcons.subtract_circle_24_regular,
    FluentIcons.subtract_circle_24_filled,
  ),
  LayerBlendMode.exclusion => (
    FluentIcons.circle_half_fill_24_regular,
    FluentIcons.circle_half_fill_24_filled,
  ),
};

List<(String, List<LayerBlendMode>)> _groups(AppStrings s) => [
  (s.blendGroupNormal, const [LayerBlendMode.normal]),
  (
    s.blendGroupDarken,
    const [
      LayerBlendMode.multiply,
      LayerBlendMode.darken,
      LayerBlendMode.colorBurn,
    ],
  ),
  (
    s.blendGroupLighten,
    const [
      LayerBlendMode.screen,
      LayerBlendMode.lighten,
      LayerBlendMode.colorDodge,
    ],
  ),
  (
    s.blendGroupContrast,
    const [
      LayerBlendMode.overlay,
      LayerBlendMode.softLight,
      LayerBlendMode.hardLight,
    ],
  ),
  (
    s.blendGroupDifference,
    const [LayerBlendMode.difference, LayerBlendMode.exclusion],
  ),
];

/// Shows the current blend mode; opens a grouped list of all modes.
class BlendModeButton extends StatelessWidget {
  const BlendModeButton({
    super.key,
    required this.value,
    required this.onSelected,
  });

  final LayerBlendMode value;
  final ValueChanged<LayerBlendMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: s.blendMode,
      child: Material(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _open(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Icon(blendModeIcons(value).$1, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s.blendModeName(value),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Icon(FluentIcons.chevron_down_24_regular, size: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    final platform = Theme.of(context).platform;
    final touch =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final sheet = touch || MediaQuery.sizeOf(context).width < 900;
    final mode = sheet ? await _openSheet(context) : await _openMenu(context);
    if (mode != null && mode != value) onSelected(mode);
  }

  Future<LayerBlendMode?> _openSheet(BuildContext context) {
    final s = AppStrings.of(context);
    return showModalBottomSheet<LayerBlendMode>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SingleChildScrollView(
        padding: panelScrollPadding(context, horizontal: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (title, modes) in _groups(s)) ...[
              _GroupHeader(title),
              for (final mode in modes)
                _BlendModeTile(
                  mode: mode,
                  selected: mode == value,
                  onTap: () => Navigator.pop(context, mode),
                ),
            ],
          ],
        ),
      ),
    );
  }

  /// A popup anchored to the button; Esc and arrow keys work as in any menu.
  Future<LayerBlendMode?> _openMenu(BuildContext context) {
    final s = AppStrings.of(context);
    final button = context.findRenderObject()! as RenderBox;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final anchor =
        button.localToGlobal(Offset.zero, ancestor: overlay) & button.size;
    return showMenu<LayerBlendMode>(
      context: context,
      position: RelativeRect.fromRect(anchor, Offset.zero & overlay.size),
      constraints: const BoxConstraints(minWidth: 320, maxWidth: 360),
      items: [
        for (final (title, modes) in _groups(s)) ...[
          PopupMenuItem<LayerBlendMode>(
            enabled: false,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: _GroupHeader(title),
          ),
          for (final mode in modes)
            PopupMenuItem<LayerBlendMode>(
              value: mode,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: _BlendModeTile(mode: mode, selected: mode == value),
            ),
        ],
      ],
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Text(
        title,
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

class _BlendModeTile extends StatelessWidget {
  const _BlendModeTile({
    required this.mode,
    required this.selected,
    this.onTap,
  });

  final LayerBlendMode mode;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = AppStrings.of(context);
    final colors = Theme.of(context).colorScheme;
    final (regular, filled) = blendModeIcons(mode);
    return ListTile(
      key: ValueKey('blend-${mode.name}'),
      dense: true,
      minTileHeight: 48,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      selected: selected,
      selectedTileColor: colors.secondaryContainer,
      selectedColor: colors.onSecondaryContainer,
      autofocus: selected && onTap != null,
      leading: Icon(selected ? filled : regular, size: 22),
      title: Text(s.blendModeName(mode)),
      subtitle: Text(
        s.blendModeHint(mode),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: selected
          ? const Icon(FluentIcons.checkmark_24_regular, size: 18)
          : null,
      onTap: onTap,
    );
  }
}
