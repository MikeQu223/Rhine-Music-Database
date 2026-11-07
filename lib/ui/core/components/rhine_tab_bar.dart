import 'package:flutter/material.dart';

import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// One tab descriptor for [RhineTabBar].
@immutable
class RhineTab {
  const RhineTab({required this.label, this.count});

  final String label;
  final int? count;
}

/// Underlined tab strip used above the library table. Tabs are 48dp tall and
/// can scroll horizontally on narrow phones instead of shrinking the targets.
class RhineTabBar extends StatelessWidget {
  const RhineTabBar({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onSelected,
    this.scrollable = false,
  });

  final List<RhineTab> tabs;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    final bool scrollableMode = scrollable || tabs.length > 3;

    final List<Widget> items = <Widget>[
      for (int index = 0; index < tabs.length; index++)
        _RhineTabItem(
          tab: tabs[index],
          selected: index == selectedIndex,
          type: type,
          colors: colors,
          onTap: () => onSelected(index),
          expand: !scrollableMode,
        ),
    ];

    final Widget row = scrollableMode
        ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(mainAxisSize: MainAxisSize.min, children: items),
          )
        : Row(children: items);

    return Material(
      color: colors.canvas,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: colors.rule, width: RhineBorders.hairline)),
        ),
        child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.4, child: row),
      ),
    );
  }
}

class _RhineTabItem extends StatelessWidget {
  const _RhineTabItem({
    required this.tab,
    required this.selected,
    required this.type,
    required this.colors,
    required this.onTap,
    required this.expand,
  });

  final RhineTab tab;
  final bool selected;
  final RhineTypeScale type;
  final RhineColors colors;
  final VoidCallback onTap;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final String label = tab.count == null ? tab.label : tab.label + '  ' + tab.count.toString();
    final Widget content = Semantics(
      button: true,
      selected: selected,
      onTap: onTap,
      excludeSemantics: true,
      label: tab.label,
      value: tab.count?.toString(),
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: RhineSizes.minTouchTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: RhineSpacing.xl, vertical: RhineSpacing.sm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: (selected ? type.bodyStrong : type.subtitle).copyWith(
                    color: selected ? colors.ink : colors.inkTertiary,
                  ),
                ),
                const SizedBox(height: RhineSpacing.xs),
                Container(
                  height: RhineSizes.tabIndicator,
                  width: selected ? RhineSizes.tabIndicatorWidth : 0,
                  color: selected ? colors.accent : Colors.transparent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return expand ? Expanded(child: content) : content;
  }
}
