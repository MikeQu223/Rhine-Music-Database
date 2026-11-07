import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show clampDouble;

/// MediaQuery helpers shared by every screen of the shell.
///
/// The shell never calls `setPreferredOrientations`; orientation is observed
/// from [MediaQuery] (the activity keeps `configChanges` from the M0 scaffold)
/// and the layout rebuilds in place, preserving state.
abstract final class RhineMedia {
  /// Accessibility text scales below/above these bounds would make the dense
  /// index unusable; 2.0 still covers Android's maximum font size.
  static const double minTextScale = 0.8;
  static const double maxTextScale = 2.0;

  static MediaQueryData sanitize(
    MediaQueryData data, {
    double minTextScale = minTextScale,
    double maxTextScale = maxTextScale,
  }) {
    final double scale = data.textScaler.scale(1);
    final TextScaler scaler = (scale < minTextScale || scale > maxTextScale)
        ? TextScaler.linear(clampDouble(scale, minTextScale, maxTextScale))
        : data.textScaler;
    return data.copyWith(
      textScaler: scaler,
      padding: _nonNegative(data.padding),
      viewPadding: _nonNegative(data.viewPadding),
      viewInsets: _nonNegative(data.viewInsets),
      systemGestureInsets: _nonNegative(data.systemGestureInsets),
    );
  }

  static EdgeInsets _nonNegative(EdgeInsets insets) {
    return EdgeInsets.fromLTRB(
      math.max(0, insets.left),
      math.max(0, insets.top),
      math.max(0, insets.right),
      math.max(0, insets.bottom),
    );
  }

  static double textScale(BuildContext context) {
    return MediaQuery.textScalerOf(context).scale(1);
  }

  static double keyboardInset(BuildContext context) {
    return MediaQuery.viewInsetsOf(context).bottom;
  }

  static bool hasKeyboard(BuildContext context) {
    return keyboardInset(context) > 0;
  }

  static EdgeInsets safePadding(BuildContext context) {
    return MediaQuery.viewPaddingOf(context);
  }

  static bool reduceMotion(BuildContext context) {
    return MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  static double shortestSide(BuildContext context) {
    return MediaQuery.sizeOf(context).shortestSide;
  }
}

/// Applies [RhineMedia.sanitize] once near the root of the shell.
class RhineMediaQuery extends StatelessWidget {
  const RhineMediaQuery({
    super.key,
    required this.child,
    this.minTextScale = RhineMedia.minTextScale,
    this.maxTextScale = RhineMedia.maxTextScale,
  });

  final Widget child;
  final double minTextScale;
  final double maxTextScale;

  @override
  Widget build(BuildContext context) {
    final MediaQueryData data = MediaQuery.of(context);
    return MediaQuery(
      data: RhineMedia.sanitize(
        data,
        minTextScale: minTextScale,
        maxTextScale: maxTextScale,
      ),
      child: child,
    );
  }
}
