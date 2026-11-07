import 'package:flutter/material.dart';

import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// Thin playback/loading progress line in the Rhine palette.
class RhineProgress extends StatelessWidget {
  const RhineProgress({
    super.key,
    this.value,
    this.height = RhineSizes.progressTrack,
    this.color,
    this.trackColor,
    this.semanticLabel,
    this.semanticValue,
  });

  final double? value;
  final double height;
  final Color? color;
  final Color? trackColor;
  final String? semanticLabel;
  final String? semanticValue;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: LinearProgressIndicator(
        value: value,
        minHeight: height,
        color: color ?? colors.ink,
        backgroundColor: trackColor ?? colors.rule,
        semanticsLabel: semanticLabel,
        semanticsValue: semanticValue,
      ),
    );
  }
}
