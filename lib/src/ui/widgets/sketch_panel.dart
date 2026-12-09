import 'package:flutter/material.dart';

/// The floating panel language shared by the editor and library.
class SketchPanel extends StatelessWidget {
  const SketchPanel({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = 24,
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final borderRadius = BorderRadius.circular(radius);

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: const [
          BoxShadow(
            color: Color(0x1A000000),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        color: (color ?? colors.surface).withValues(alpha: 0.96),
        shape: RoundedRectangleBorder(
          borderRadius: borderRadius,
          side: BorderSide(
            color: colors.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class SketchIconButton extends StatelessWidget {
  const SketchIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.selected = false,
    this.isPanel = false,
    this.size = 44,
    this.iconSize = 20,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool selected;
  final bool isPanel;
  final double size;
  final double iconSize;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = onTap != null;

    final selectedBg = isPanel
        ? colors.secondaryContainer.withValues(alpha: 0.85)
        : colors.primaryContainer;
    final selectedFg = isPanel
        ? colors.onSecondaryContainer
        : colors.onPrimaryContainer;

    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        selected: selected,
        label: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: size,
            height: size,
            margin: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: selected ? selectedBg : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              border: isPanel && selected
                  ? Border.all(
                      color: colors.secondary.withValues(alpha: 0.4),
                      width: 1.5,
                    )
                  : null,
            ),
            child: Icon(
              icon,
              size: iconSize,
              color: !enabled
                  ? colors.onSurface.withValues(alpha: 0.28)
                  : selected
                  ? selectedFg
                  : (color ?? colors.onSurfaceVariant),
            ),
          ),
        ),
      ),
    );
  }
}

class PanelDivider extends StatelessWidget {
  const PanelDivider({super.key, this.vertical = true});

  /// When [vertical] is true (inside a vertical Column rail), the divider
  /// draws horizontally across the column. When false (inside a horizontal Row),
  /// the divider draws vertically between items.
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.outlineVariant
        .withValues(alpha: 0.55);
    if (vertical) {
      return Container(
        height: 1,
        margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        color: color,
      );
    }
    return Container(
      width: 1,
      height: 28,
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      color: color,
    );
  }
}

class PanelSectionTitle extends StatelessWidget {
  const PanelSectionTitle({super.key, required this.text, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
