import 'package:flutter/material.dart';

import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// Square, 48dp-minimum icon action used across the shell chrome.
///
/// The visual glyph stays at [RhineSizes.icon] while the hit area always meets
/// the 48dp touch-target gate. [selected] renders the tonal accent pill and is
/// exposed to accessibility services.
class RhineIconButton extends StatelessWidget {
  const RhineIconButton({
    super.key,
    required this.icon,
    required this.semanticLabel,
    required this.onPressed,
    this.selected = false,
    this.iconSize = RhineSizes.icon,
    this.color,
    this.selectedColor,
  });

  final IconData icon;
  final String semanticLabel;
  final VoidCallback? onPressed;
  final bool selected;
  final double iconSize;
  final Color? color;
  final Color? selectedColor;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final Color effectiveColor = onPressed == null
        ? colors.inkTertiary
        : selected
            ? (selectedColor ?? colors.accent)
            : (color ?? colors.ink);

    return Semantics(
      button: true,
      enabled: onPressed != null,
      selected: selected,
      onTap: onPressed,
      excludeSemantics: true,
      label: semanticLabel,
      child: Tooltip(
        message: semanticLabel,
        excludeFromSemantics: true,
        child: SizedBox(
          width: RhineSizes.minTouchTarget,
          height: RhineSizes.minTouchTarget,
          child: Material(
            type: MaterialType.transparency,
            child: Ink(
              decoration: BoxDecoration(
                color: selected ? colors.accentSoft : Colors.transparent,
                shape: BoxShape.circle,
              ),
              child: InkWell(
                onTap: onPressed,
                customBorder: const CircleBorder(),
                child: Center(
                  child: Icon(icon, size: iconSize, color: effectiveColor),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
