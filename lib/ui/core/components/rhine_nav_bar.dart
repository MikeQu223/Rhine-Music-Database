import 'package:flutter/material.dart';

import '../responsive/rhine_breakpoints.dart';
import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// One top-level destination of the four-part navigation.
@immutable
class RhineDestination {
  const RhineDestination({
    required this.label,
    required this.icon,
    this.shortLabel = '',
  });

  final String label;
  final String shortLabel;
  final IconData icon;

  String labelFor({required bool compact}) {
    return compact ? (shortLabel.isEmpty ? label : shortLabel) : label;
  }
}

/// Four-way primary navigation. Portrait keeps icon + short label, wide
/// layouts keep icon + full label; every item remains at least 48dp tall.
class RhineNavBar extends StatelessWidget {
  const RhineNavBar({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
    this.showLabels,
  });

  final List<RhineDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool? showLabels;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    final RhineLayout layout = context.rhineLayout;
    final RhineMetrics metrics = context.rhineMetrics;
    final bool labels = showLabels ?? true;
    final bool compactLabels = layout.navUsesShortLabels;

    return Material(
      color: colors.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.rule, width: RhineBorders.hairline)),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: metrics.navBarHeight),
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.4,
            child: Row(
              children: <Widget>[
                for (int index = 0; index < destinations.length; index++)
                  Expanded(
                    child: _RhineNavItem(
                      destination: destinations[index],
                      selected: index == selectedIndex,
                      showLabel: labels,
                      shortLabel: compactLabels,
                      type: type,
                      colors: colors,
                      onTap: () => onSelected(index),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RhineNavItem extends StatelessWidget {
  const _RhineNavItem({
    required this.destination,
    required this.selected,
    required this.showLabel,
    required this.shortLabel,
    required this.type,
    required this.colors,
    required this.onTap,
  });

  final RhineDestination destination;
  final bool selected;
  final bool showLabel;
  final bool shortLabel;
  final RhineTypeScale type;
  final RhineColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final String label = destination.labelFor(compact: shortLabel);
    final Color foreground = selected ? colors.accent : colors.inkTertiary;

    return Semantics(
      button: true,
      selected: selected,
      onTap: onTap,
      excludeSemantics: true,
      label: destination.label,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: RhineSizes.minTouchTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: RhineSpacing.xs,
              vertical: RhineSpacing.xxs,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(destination.icon, size: RhineSizes.icon, color: foreground),
                if (showLabel) ...<Widget>[
                  const SizedBox(height: RhineSpacing.xxs),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.label.copyWith(color: foreground),
                  ),
                ],
                const SizedBox(height: RhineSpacing.xxs),
                AnimatedContainer(
                  duration: context.rhineDuration(context.rhineMotion.base),
                  curve: Curves.easeOutCubic,
                  width: selected ? RhineSizes.navIndicatorWidth : 0,
                  height: RhineBorders.strong,
                  color: selected ? colors.accent : Colors.transparent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
