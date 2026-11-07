import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Spacing ramp in logical pixels. Values are design tokens, not a scale.
abstract final class RhineSpacing {
  static const double none = 0;
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 6;
  static const double md = 8;
  static const double lg = 10;
  static const double xl = 12;
  static const double xxl = 16;
  static const double xxxl = 20;
  static const double huge = 24;
  static const double giant = 32;
  static const double section = 40;
  static const double page = 56;

  /// Scale a design-unit spacing value for the landscape stage.
  static double scaled(double designValue, double stageScale, {double floor = 0}) {
    return math.max(designValue * stageScale, floor);
  }
}

/// Corner radii.
abstract final class RhineRadii {
  static const double none = 0;
  static const double xs = 2;
  static const double sm = 4;
  static const double md = 8;
  static const double lg = 12;
  static const double xl = 16;
  static const double xxl = 20;
  static const Radius sheetRadius = Radius.circular(20);
  static const Radius cardRadius = Radius.circular(12);

  static BorderRadius get card => BorderRadius.circular(lg);
  static BorderRadius get sheet => const BorderRadius.vertical(top: sheetRadius);
  static BorderRadius get pill => BorderRadius.circular(999);
}

/// Stroke widths.
abstract final class RhineBorders {
  static const double hairline = 1;
  static const double focus = 1.5;
  static const double strong = 2;
}

/// Fixed component geometry that does not change with the type ramp.
abstract final class RhineSizes {
  /// WCAG 2.5.5 / Material minimum interactive target.
  static const double minTouchTarget = 48;
  static const double minVisualTarget = 40;

  static const double iconSmall = 16;
  static const double icon = 20;
  static const double iconLarge = 24;

  static const double topBarCompact = 54;
  static const double topBarLandscape = 52;
  static const double topBar = 64;

  static const double navBarCompact = 46;
  static const double navBar = 50;

  static const double playerBarCompact = 64;
  static const double playerBarLandscape = 68;
  static const double playerBarFull = 92;

  static const double listRowCompact = 52;
  static const double listRowLandscape = 48;
  static const double listRow = 56;

  static const double pageInsetCompact = 12;
  static const double pageInset = 20;
  static const double contentMaxWidth = 1180;
  static const double dialogMaxWidth = 440;
  static const double sheetMaxWidth = 620;
  static const double toastMaxWidth = 360;

  /// Composite-component geometry. Screens and components read these tokens
  /// instead of repeating designer pixel values.
  static const double brandBlockCompact = 156;
  static const double brandBlock = 220;
  static const double topBarRuleCompact = 28;
  static const double topBarRule = 34;
  static const double navIndicatorWidth = 18;
  static const double tabIndicatorWidth = 24;
  static const double coverCompact = 40;
  static const double coverLarge = 52;
  static const double listSelectionBar = 22;
  static const double listNumberColumn = 30;
  static const double sheetHandleWidth = 36;
  static const double sheetHandleHeight = 4;
  static const double statusMaxWidth = 420;
  static const double actionMinWidth = 88;

  static const double progressTrack = 2;
  static const double tabIndicator = 2;
  static const double hairline = RhineBorders.hairline;
}
