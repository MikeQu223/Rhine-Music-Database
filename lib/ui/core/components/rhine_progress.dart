import 'package:flutter/material.dart';

import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// Thin playback/loading progress line in the Rhine palette.
///
/// Without [onSeek] this stays a display-only line. Supplying [onSeek] turns it
/// into a standard [Slider] with a 48dp touch target so the player bar can seek
/// by tap or drag. When [seekEnabled] is false, or [value] is unknown, the
/// slider is disabled and absorbs taps so the surrounding player-bar lyrics
/// gesture cannot mistake a seek attempt for a navigation tap.
class RhineProgress extends StatelessWidget {
  const RhineProgress({
    super.key,
    this.value,
    this.height = RhineSizes.progressTrack,
    this.color,
    this.trackColor,
    this.semanticLabel,
    this.semanticValue,
    this.onSeek,
    this.seekEnabled = true,
  });

  final double? value;
  final double height;
  final Color? color;
  final Color? trackColor;
  final String? semanticLabel;
  final String? semanticValue;
  final ValueChanged<double>? onSeek;
  final bool seekEnabled;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    if (onSeek == null) {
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

    final double ratio = (value ?? 0).clamp(0.0, 1.0).toDouble();
    final bool enabled = seekEnabled && value != null;
    final Widget slider = SizedBox(
      height: RhineSizes.minTouchTarget,
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: height,
          activeTrackColor: color ?? colors.ink,
          inactiveTrackColor: trackColor ?? colors.rule,
          thumbColor: color ?? colors.ink,
          disabledActiveTrackColor: colors.inkTertiary,
          disabledInactiveTrackColor: colors.rule,
          disabledThumbColor: colors.inkTertiary,
        ),
        child: Slider(
          value: ratio,
          label: semanticLabel ?? '播放进度',
          onChanged: enabled ? onSeek : null,
        ),
      ),
    );
    if (enabled) {
      return slider;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: () {},
      child: slider,
    );
  }
}
