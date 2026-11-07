import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

import '../support/rhine_test_sizes.dart';

const Map<String, RhineWindowClass> expectedClasses = <String, RhineWindowClass>{
  '320x480 portrait': RhineWindowClass.compact,
  '360x800 portrait': RhineWindowClass.compact,
  '411x891 portrait': RhineWindowClass.compact,
  '800x360 landscape': RhineWindowClass.compact,
  '891x411 landscape': RhineWindowClass.compact,
  '1024x768 landscape': RhineWindowClass.medium,
  '1280x800 landscape': RhineWindowClass.medium,
};

const Map<String, bool> expectedTwoPane = <String, bool>{
  '320x480 portrait': false,
  '360x800 portrait': false,
  '411x891 portrait': false,
  '800x360 landscape': true,
  '891x411 landscape': true,
  '1024x768 landscape': true,
  '1280x800 landscape': true,
};

/// Literal stage scales per gate surface (reviewer blocker: the expectation
/// must not re-type the implementation formula). Every surface clamps to the
/// 0.75 floor except 411x891 portrait, where 891 / 1080 == 0.825 sits between
/// the floor and the 1.25 ceiling.
const Map<String, double> expectedStageScale = <String, double>{
  '320x480 portrait': 0.75,
  '360x800 portrait': 0.75,
  '411x891 portrait': 0.825,
  '800x360 landscape': 0.75,
  '891x411 landscape': 0.75,
  '1024x768 landscape': 0.75,
  '1280x800 landscape': 0.75,
};

void main() {
  group('RhineBreakpoints', () {
    test('classifies on the shortest side', () {
      expect(RhineBreakpoints.classify(320), RhineWindowClass.compact);
      expect(RhineBreakpoints.classify(599.9), RhineWindowClass.compact);
      expect(RhineBreakpoints.classify(600), RhineWindowClass.medium);
      expect(RhineBreakpoints.classify(839.9), RhineWindowClass.medium);
      expect(RhineBreakpoints.classify(840), RhineWindowClass.expanded);
    });

    test('stage and split constants match the plan', () {
      expect(RhineBreakpoints.stageHeight, 1080);
      expect(RhineBreakpoints.stageScaleMin, 0.75);
      expect(RhineBreakpoints.stageScaleMax, 1.25);
      expect(RhineBreakpoints.splitMin, 0.38);
      expect(RhineBreakpoints.splitMax, 0.42);
      expect(RhineBreakpoints.tabletSplit, closeTo(1 / 2.4, 0.0001));
      expect(RhineBreakpoints.minLandscapeHeight, 360);
    });
  });

  group('RhineLayout on the gate sizes', () {
    for (final RhineTestSurface surface in rhineTestSurfaces) {
      final RhineLayout layout = RhineLayout.fromSize(surface.size);
      test(surface.label, () {
        expect(layout.windowClass, expectedClasses[surface.label]);
        expect(layout.twoPane, expectedTwoPane[surface.label]);
        expect(layout.splitFraction, inInclusiveRange(0.38, 0.42));
        expect(layout.stageScale, closeTo(expectedStageScale[surface.label]!, 1e-9));
        expect(layout.size, surface.size);
        if (layout.twoPane) {
          expect(
            layout.primaryPaneWidth + layout.secondaryPaneWidth,
            closeTo(surface.size.width, 0.001),
          );
          expect(layout.secondaryPaneWidth, greaterThan(layout.primaryPaneWidth));
          if (layout.isLandscape) {
            expect(layout.splitFraction, closeTo(0.40, 1e-9));
          }
        } else {
          expect(layout.primaryPaneWidth, surface.size.width);
        }
      });
    }

    test('portrait orientation is detected from the size', () {
      expect(RhineLayout.fromSize(const Size(320, 480)).isPortrait, isTrue);
      expect(RhineLayout.fromSize(const Size(320, 480)).isLandscape, isFalse);
      expect(RhineLayout.fromSize(const Size(800, 360)).isLandscape, isTrue);
      expect(RhineLayout.fromSize(const Size(800, 360)).isPortrait, isFalse);
    });

    test('expanded windows use the wider split and scale up', () {
      final RhineLayout layout = RhineLayout.fromSize(const Size(1280, 900));
      expect(layout.windowClass, RhineWindowClass.expanded);
      expect(layout.isExpanded, isTrue);
      expect(layout.twoPane, isTrue);
      expect(layout.splitFraction, closeTo(0.40, 1e-9));
      expect(layout.stageScale, closeTo(900 / 1080, 1e-9));
      expect(layout.typeScaleKind, RhineTypeScaleKind.tablet);
    });

    test('tablet portrait stays two-pane at 1:1.4', () {
      final RhineLayout layout = RhineLayout.fromSize(const Size(600, 800));
      expect(layout.windowClass, RhineWindowClass.medium);
      expect(layout.isPortrait, isTrue);
      expect(layout.twoPane, isTrue);
      expect(layout.splitFraction, closeTo(0.4167, 1e-9));
      expect(layout.primaryPaneWidth, closeTo(600 * 0.4167, 0.001));
      expect(layout.typeScaleKind, RhineTypeScaleKind.portrait);
      expect(layout.navUsesShortLabels, isTrue);
    });

    test('stage scale clamps at both ends', () {
      expect(
        RhineLayout.fromSize(const Size(1280, 1600)).stageScale,
        1.25,
      );
      expect(
        RhineLayout.fromSize(const Size(1920, 1080)).stageScale,
        1.0,
      );
      expect(
        RhineLayout.fromSize(const Size(1920, 1080)).stageWidth,
        1920,
      );
    });

    test('safe padding is removed from content size but kept in edges', () {
      final RhineLayout layout = RhineLayout.fromSize(
        const Size(360, 800),
        viewPadding: const EdgeInsets.only(top: 24, bottom: 16),
      );
      expect(layout.safeTop, 24);
      expect(layout.safeBottom, 16);
      expect(layout.contentHeight, 760);
      expect(layout.contentWidth, 360);
    });

    test('keyboard inset is reported without shrinking contentHeight', () {
      final RhineLayout layout = RhineLayout.fromSize(
        const Size(360, 800),
        viewInsets: const EdgeInsets.only(bottom: 300),
      );
      expect(layout.keyboardInset, 300);
      expect(layout.keyboardVisible, isTrue);
      expect(layout.contentHeight, 800);
      expect(layout.tightHeight, isFalse);
      expect(RhineLayout.fromSize(const Size(800, 360)).tightHeight, isTrue);
    });

    test('fromMediaQuery forwards size and insets', () {
      final RhineLayout layout = RhineLayout.fromMediaQuery(
        const MediaQueryData(
          size: Size(411, 891),
          viewPadding: EdgeInsets.only(top: 24),
          viewInsets: EdgeInsets.only(bottom: 48),
        ),
      );
      expect(layout.size, const Size(411, 891));
      expect(layout.safeTop, 24);
      expect(layout.keyboardInset, 48);
      expect(layout.windowClass, RhineWindowClass.compact);
    });

    test('type ramp kind follows orientation and window class', () {
      expect(
        RhineLayout.fromSize(const Size(360, 800)).typeScaleKind,
        RhineTypeScaleKind.portrait,
      );
      expect(
        RhineLayout.fromSize(const Size(800, 360)).typeScaleKind,
        RhineTypeScaleKind.landscape,
      );
      expect(
        RhineLayout.fromSize(const Size(1024, 768)).typeScaleKind,
        RhineTypeScaleKind.tablet,
      );
      expect(
        RhineLayout.fromSize(const Size(600, 800)).typeScaleKind,
        RhineTypeScaleKind.portrait,
      );
    });
  });

  group('RhineMetrics', () {
    test('320x480 keeps the compact portrait geometry', () {
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(const Size(320, 480)),
      );
      expect(metrics.minTouchTarget, 48);
      expect(metrics.topBarHeight, 54);
      expect(metrics.navBarHeight, 46);
      expect(metrics.playerBarHeight, 64);
      expect(metrics.listRowHeight, 52);
      expect(metrics.gutter, 12);
      expect(metrics.pageInset, 12);
      expect(metrics.twoPane, isFalse);
      expect(metrics.effectiveHeaderHeight, 100);
      expect(metrics.effectivePlayerBarHeight, 64);
      expect(metrics.resultViewportHeight, 316);
      expect(metrics.visibleRows, 6);
    });

    test('800x360 keeps player and content from overlapping', () {
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(const Size(800, 360)),
      );
      expect(metrics.topBarHeight, 52);
      expect(metrics.navBarHeight, 46);
      expect(metrics.playerBarHeight, 68);
      expect(metrics.listRowHeight, 48);
      expect(metrics.gutter, 10);
      expect(metrics.twoPane, isTrue);
      expect(metrics.effectiveHeaderHeight, 52);
      expect(metrics.resultViewportHeight, 240);
      expect(metrics.visibleRows, 5);
    });

    test('1024x768 uses the tablet geometry', () {
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(const Size(1024, 768)),
      );
      expect(metrics.topBarHeight, 64);
      expect(metrics.playerBarHeight, 92);
      expect(metrics.listRowHeight, 56);
      expect(metrics.gutter, 16);
      expect(metrics.pageInset, 20);
      expect(metrics.effectiveHeaderHeight, 64);
      expect(metrics.resultViewportHeight, 612);
      expect(metrics.visibleRows, 10);
    });

    test('tablet portrait keeps both bars and two panes', () {
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(const Size(600, 800)),
      );
      expect(metrics.twoPane, isTrue);
      expect(metrics.effectiveHeaderHeight, 114);
      expect(metrics.playerBarHeight, 92);
      expect(metrics.resultViewportHeight, 594);
      expect(metrics.visibleRows, 10);
    });

    test('landscape keyboard keeps at least three result rows', () {
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(
          const Size(800, 360),
          viewInsets: const EdgeInsets.only(bottom: 150),
        ),
      );
      expect(metrics.immersiveKeyboard, isTrue);
      expect(metrics.effectiveHeaderHeight, 0);
      expect(metrics.effectivePlayerBarHeight, 0);
      expect(metrics.resultViewportHeight, 210);
      expect(metrics.visibleRows, greaterThanOrEqualTo(3));
    });

    test('800x360 with a 216dp IME keeps exactly three result rows', () {
      // Product decision A: 216 dp is the tallest IME that still fits three
      // 48 dp rows on the tightest supported landscape window, because
      // 360 - 3 * 48 == 216. Above that the third row cannot stay visible
      // without shrinking the touch target.
      expect(RhineMetrics.landscapeThreeRowKeyboardInset, 216);
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(
          const Size(800, 360),
          viewInsets: const EdgeInsets.only(bottom: 216),
        ),
      );
      expect(metrics.immersiveKeyboard, isTrue);
      expect(metrics.effectiveHeaderHeight, 0);
      expect(metrics.effectivePlayerBarHeight, 0);
      expect(metrics.listRowHeight, RhineSizes.minTouchTarget);
      expect(metrics.resultViewportHeight, 144);
      expect(metrics.visibleRows, 3);
    });

    test('800x360 with a 240dp IME documents the two-row physical limit', () {
      // Documented limitation, not a defect: 360 - 240 == 120 dp remains and
      // three rows need 144 dp. Rows keep the 48 dp touch target — no
      // compressed rows and no sheet variant — so the third row scrolls
      // instead of shrinking.
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(
          const Size(800, 360),
          viewInsets: const EdgeInsets.only(bottom: 240),
        ),
      );
      expect(metrics.listRowHeight, RhineSizes.minTouchTarget);
      expect(metrics.resultViewportHeight, 120);
      expect(metrics.visibleRows, 2);
      expect(
        metrics.resultViewportHeight,
        lessThan(3 * RhineSizes.listRowLandscape),
        reason: 'three rows at the 48 dp target need 144 dp, more than 120 dp',
      );
      expect(
        RhineMetrics.landscapeThreeRowKeyboardInset,
        lessThan(240),
        reason: '216 dp is the guarantee ceiling; 240 dp is past it',
      );
    });

    test('the 216dp guarantee assumes the whole window is content', () {
      // Precondition, not a defect: contentHeight subtracts system padding, so
      // a 24 dp status bar leaves 336 dp and the same 216 dp IME yields two
      // rows. The three-row guarantee is stated for the 360 dp content floor.
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(
          const Size(800, 360),
          viewPadding: const EdgeInsets.only(top: 24),
          viewInsets: const EdgeInsets.only(bottom: 216),
        ),
      );
      expect(metrics.resultViewportHeight, 120);
      expect(metrics.visibleRows, 2);
    });

    test('portrait keyboard shrinks the list but keeps the bars', () {
      final RhineMetrics metrics = RhineMetrics.forLayout(
        RhineLayout.fromSize(
          const Size(320, 480),
          viewInsets: const EdgeInsets.only(bottom: 200),
        ),
      );
      expect(metrics.immersiveKeyboard, isFalse);
      expect(metrics.effectiveHeaderHeight, 100);
      expect(metrics.effectivePlayerBarHeight, 64);
      expect(metrics.resultViewportHeight, 116);
      expect(metrics.visibleRows, 2);
    });
  });
}
