import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show clampDouble;

import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_typography.dart';

/// Window size classes, keyed on the shortest side as required by §3.5.
enum RhineWindowClass { compact, medium, expanded }

/// Breakpoints and layout constants shared by the shell and its tests.
abstract final class RhineBreakpoints {
  /// Shortest side < 600 dp: phone.
  static const double compactMax = 600;

  /// 600 dp <= shortest side < 840 dp: small tablet / foldable.
  static const double mediumMax = 840;

  /// Reference stage height from the Qt build.
  static const double stageHeight = 1080;

  static const double stageScaleMin = 0.75;
  static const double stageScaleMax = 1.25;

  /// Landscape split bounds (§3.5: 38%-42%).
  static const double splitMin = 0.38;
  static const double splitMax = 0.42;

  /// Tablet portrait split, 1:1.4 => 1 / 2.4.
  static const double tabletSplit = 0.4167;

  /// Landscape phone/tablet split.
  static const double landscapeSplit = 0.40;

  /// Smallest supported landscape window: the 800x360 acceptance surface.
  ///
  /// The three-row keyboard guarantee is derived from it, so the number lives
  /// here once instead of being repeated inside the shell or its tests.
  static const double minLandscapeHeight = 360;

  static RhineWindowClass classify(double shortestSide) {
    if (shortestSide < compactMax) {
      return RhineWindowClass.compact;
    }
    if (shortestSide < mediumMax) {
      return RhineWindowClass.medium;
    }
    return RhineWindowClass.expanded;
  }
}

/// Resolved layout facts for the current window.
///
/// Everything the shell needs is derived from a single [MediaQueryData] so the
/// exact same object can be built in widget tests via [RhineLayout.fromSize].
@immutable
class RhineLayout {
  const RhineLayout({
    required this.size,
    required this.viewPadding,
    required this.viewInsets,
    required this.windowClass,
    required this.orientation,
  });

  factory RhineLayout.fromSize(
    Size size, {
    EdgeInsets viewPadding = EdgeInsets.zero,
    EdgeInsets viewInsets = EdgeInsets.zero,
  }) {
    return RhineLayout(
      size: size,
      viewPadding: viewPadding,
      viewInsets: viewInsets,
      windowClass: RhineBreakpoints.classify(size.shortestSide),
      orientation: size.width > size.height ? Orientation.landscape : Orientation.portrait,
    );
  }

  factory RhineLayout.fromMediaQuery(MediaQueryData data) {
    return RhineLayout.fromSize(
      data.size,
      viewPadding: data.viewPadding,
      viewInsets: data.viewInsets,
    );
  }

  final Size size;
  final EdgeInsets viewPadding;
  final EdgeInsets viewInsets;
  final RhineWindowClass windowClass;
  final Orientation orientation;

  bool get isCompact => windowClass == RhineWindowClass.compact;
  bool get isMedium => windowClass == RhineWindowClass.medium;
  bool get isExpanded => windowClass == RhineWindowClass.expanded;
  bool get isTablet => windowClass != RhineWindowClass.compact;
  bool get isLandscape => orientation == Orientation.landscape;
  bool get isPortrait => orientation == Orientation.portrait;

  /// Two panes are used in landscape and on every tablet, including tablet
  /// portrait (1:1.4). A compact portrait window is always a single column.
  bool get twoPane => isLandscape || isTablet;

  /// Qt stage scale: clamp(height / 1080, .75, 1.25).
  double get stageScale {
    return clampDouble(
      size.height / RhineBreakpoints.stageHeight,
      RhineBreakpoints.stageScaleMin,
      RhineBreakpoints.stageScaleMax,
    );
  }

  /// Width expressed in 1080-stage design units.
  double get stageWidth => size.width / stageScale;

  double get splitFraction {
    final double base = isPortrait
        ? RhineBreakpoints.tabletSplit
        : RhineBreakpoints.landscapeSplit;
    return clampDouble(base, RhineBreakpoints.splitMin, RhineBreakpoints.splitMax);
  }

  double get primaryPaneWidth => twoPane ? size.width * splitFraction : size.width;
  double get secondaryPaneWidth => twoPane ? size.width - primaryPaneWidth : size.width;

  double get safeTop => viewPadding.top;
  double get safeBottom => viewPadding.bottom;
  double get safeLeft => viewPadding.left;
  double get safeRight => viewPadding.right;

  /// Height minus system bars. Keyboard insets are exposed separately.
  double get contentHeight {
    return math.max(0, size.height - viewPadding.top - viewPadding.bottom);
  }

  double get contentWidth {
    return math.max(0, size.width - viewPadding.left - viewPadding.right);
  }

  double get keyboardInset => viewInsets.bottom;
  bool get keyboardVisible => viewInsets.bottom > 0;

  /// 320x480 and 800x360 are the stress sizes; both are "tight" in height.
  bool get tightHeight => size.height < 420;

  /// Portrait navigation uses icon + short label; landscape keeps full labels.
  bool get navUsesShortLabels => isPortrait;

  RhineTypeScaleKind get typeScaleKind {
    if (isPortrait) {
      return RhineTypeScaleKind.portrait;
    }
    return isTablet ? RhineTypeScaleKind.tablet : RhineTypeScaleKind.landscape;
  }

  RhineLayout copyWith({
    Size? size,
    EdgeInsets? viewPadding,
    EdgeInsets? viewInsets,
    RhineWindowClass? windowClass,
    Orientation? orientation,
  }) {
    return RhineLayout(
      size: size ?? this.size,
      viewPadding: viewPadding ?? this.viewPadding,
      viewInsets: viewInsets ?? this.viewInsets,
      windowClass: windowClass ?? this.windowClass,
      orientation: orientation ?? this.orientation,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is RhineLayout
        && other.size == size
        && other.viewPadding == viewPadding
        && other.viewInsets == viewInsets
        && other.windowClass == windowClass
        && other.orientation == orientation;
  }

  @override
  int get hashCode => Object.hash(size, viewPadding, viewInsets, windowClass, orientation);

  @override
  String toString() {
    return 'RhineLayout(size: ' +
        size.toString() +
        ', class: ' +
        windowClass.name +
        ', orientation: ' +
        orientation.name +
        ', twoPane: ' +
        twoPane.toString() +
        ', split: ' +
        splitFraction.toStringAsFixed(3) +
        ', stageScale: ' +
        stageScale.toStringAsFixed(3) +
        ', keyboard: ' +
        keyboardInset.toString() +
        ')';
  }
}

/// Concrete component geometry for a [RhineLayout].
@immutable
class RhineMetrics {
  const RhineMetrics({
    required this.layout,
    required this.minTouchTarget,
    required this.topBarHeight,
    required this.navBarHeight,
    required this.playerBarHeight,
    required this.listRowHeight,
    required this.gutter,
    required this.pageInset,
    required this.twoPane,
    required this.splitFraction,
  });

  factory RhineMetrics.forLayout(RhineLayout layout) {
    final bool compact = layout.isCompact;
    final double topBar = compact
        ? (layout.isLandscape ? RhineSizes.topBarLandscape : RhineSizes.topBarCompact)
        : RhineSizes.topBar;
    final double navBar = compact ? RhineSizes.navBarCompact : RhineSizes.navBar;
    final double playerBar = compact
        ? (layout.isLandscape ? RhineSizes.playerBarLandscape : RhineSizes.playerBarCompact)
        : RhineSizes.playerBarFull;
    final double row = compact
        ? (layout.isLandscape ? RhineSizes.listRowLandscape : RhineSizes.listRowCompact)
        : RhineSizes.listRow;
    return RhineMetrics(
      layout: layout,
      minTouchTarget: RhineSizes.minTouchTarget,
      topBarHeight: topBar,
      navBarHeight: navBar,
      playerBarHeight: playerBar,
      listRowHeight: row,
      gutter: compact ? (layout.isLandscape ? RhineSpacing.lg : RhineSpacing.xl) : RhineSpacing.xxl,
      pageInset: compact ? RhineSizes.pageInsetCompact : RhineSizes.pageInset,
      twoPane: layout.twoPane,
      splitFraction: layout.splitFraction,
    );
  }

  final RhineLayout layout;
  final double minTouchTarget;
  final double topBarHeight;
  final double navBarHeight;
  final double playerBarHeight;
  final double listRowHeight;
  final double gutter;
  final double pageInset;
  final bool twoPane;
  final double splitFraction;

  /// Landscape + keyboard: chrome is hidden so at least three result rows stay
  /// visible above the IME (§3.5 keyboard rule).
  bool get immersiveKeyboard => layout.keyboardVisible && layout.isLandscape;

  double get effectiveHeaderHeight {
    if (immersiveKeyboard) {
      return 0;
    }
    return topBarHeight + (layout.isLandscape ? 0 : navBarHeight);
  }

  double get effectivePlayerBarHeight => immersiveKeyboard ? 0 : playerBarHeight;

  /// Height available to the body between the chrome bars.
  ///
  /// This is the pane height, not always the height a list inside a pane can
  /// use: the landscape index pane also hosts [navBarHeight] below its list, so
  /// a list there gets [resultViewportHeight] - [navBarHeight].
  double get resultViewportHeight {
    final double keyboard = layout.keyboardVisible ? layout.keyboardInset : 0;
    return math.max(
      0,
      layout.contentHeight - effectiveHeaderHeight - effectivePlayerBarHeight - keyboard,
    );
  }

  int get visibleRows => (resultViewportHeight / listRowHeight).floor();

  /// Tallest IME inset that still leaves three full result rows visible on the
  /// 800x360 landscape floor: 360 - 3 * [RhineSizes.listRowLandscape] = 216 dp.
  ///
  /// Product decision A: the three-row condition is guaranteed for common IMEs
  /// up to this value only. A taller IME — many Android keyboards report 240 dp
  /// — leaves 120 dp, i.e. two full rows plus a scrollable remainder. Rows are
  /// never compressed below [RhineSizes.minTouchTarget] and the interaction
  /// stays a scrolling list, so the limitation is documented and tested rather
  /// than simulated with a compressed-row or sheet variant.
  ///
  /// The arithmetic assumes [RhineLayout.contentHeight] == 360 dp, i.e. no
  /// status or gesture bar, and a text scale of 1.0. A 24 dp status bar leaves
  /// 336 dp, so the same 216 dp IME yields 120 dp = two rows; a larger text
  /// scale grows the rows instead of the viewport.
  static const double landscapeThreeRowKeyboardInset =
      RhineBreakpoints.minLandscapeHeight - 3 * RhineSizes.listRowLandscape;

  @override
  bool operator ==(Object other) {
    return other is RhineMetrics
        && other.layout == layout
        && other.minTouchTarget == minTouchTarget
        && other.topBarHeight == topBarHeight
        && other.navBarHeight == navBarHeight
        && other.playerBarHeight == playerBarHeight
        && other.listRowHeight == listRowHeight
        && other.gutter == gutter
        && other.pageInset == pageInset
        && other.twoPane == twoPane
        && other.splitFraction == splitFraction;
  }

  @override
  int get hashCode => Object.hash(
    layout,
    minTouchTarget,
    topBarHeight,
    navBarHeight,
    playerBarHeight,
    listRowHeight,
    gutter,
    pageInset,
    twoPane,
    splitFraction,
  );
}