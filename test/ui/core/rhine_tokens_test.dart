import 'dart:io';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

import '../support/rhine_test_sizes.dart';

void main() {
  group('RhineColors', () {
    test('resolve returns the matching const scheme', () {
      expect(RhineColors.resolve(Brightness.light), same(RhineColors.light));
      expect(RhineColors.resolve(Brightness.dark), same(RhineColors.dark));
      expect(RhineColors.light.swatches.length, 24);
      expect(RhineColors.dark.swatches.length, 24);
    });

    for (final Brightness brightness in rhineTestBrightnesses) {
      final RhineColors colors = RhineColors.resolve(brightness);
      final String theme = rhineBrightnessSlug(brightness);

      test(theme + ' body tokens meet WCAG AA on canvas and surface', () {
        final Map<String, Color> tokens = <String, Color>{
          'ink': colors.ink,
          'inkSecondary': colors.inkSecondary,
          'inkTertiary': colors.inkTertiary,
          'accent': colors.accent,
          'accentGoldInk': colors.accentGoldInk,
          'danger': colors.danger,
          'success': colors.success,
          'warning': colors.warning,
        };
        for (final MapEntry<String, Color> entry in tokens.entries) {
          for (final Color background in <Color>[colors.canvas, colors.surface]) {
            final double ratio = rhineContrast(entry.value, background);
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason: entry.key + ' on ' + background.toString() +
                  ' is ' + ratio.toStringAsFixed(2),
            );
          }
        }
      });

      test(theme + ' inverse tokens stay readable', () {
        expect(rhineContrast(colors.onAccent, colors.accent), greaterThanOrEqualTo(4.5));
        expect(rhineContrast(colors.onAccentGold, colors.accentGold), greaterThanOrEqualTo(4.5));
        expect(rhineContrast(colors.playerBarInk, colors.playerBar), greaterThanOrEqualTo(4.5));
      });

      test(theme + ' gold is accent-only or readable', () {
        final double ratio = rhineContrast(colors.accentGold, colors.canvas);
        if (brightness == Brightness.light) {
          expect(ratio, lessThan(3.0));
        } else {
          expect(ratio, greaterThanOrEqualTo(4.5));
        }
      });

      test(theme + ' color scheme mirrors the semantic palette', () {
        final ColorScheme scheme = colors.toColorScheme();
        expect(scheme.brightness, brightness);
        expect(scheme.primary, colors.accent);
        expect(scheme.onPrimary, colors.onAccent);
        expect(scheme.secondary, colors.accentGold);
        expect(scheme.onSecondary, colors.onAccentGold);
        expect(scheme.error, colors.danger);
        expect(scheme.surface, colors.canvas);
        expect(scheme.onSurface, colors.ink);
        expect(scheme.onSurfaceVariant, colors.inkSecondary);
      });
    }
  });

  group('RhineTypeScale', () {
    test('portrait ramp uses the phone sizes', () {
      final RhineTypeScale scale = RhineTypeScale.portrait();
      expect(scale.brand.fontSize, 22);
      expect(scale.brandMeta.fontSize, 9.5);
      expect(scale.display.fontSize, 22);
      expect(scale.title.fontSize, 18);
      expect(scale.subtitle.fontSize, 14.5);
      expect(scale.body.fontSize, 14);
      expect(scale.label.fontSize, 10.5);
      expect(scale.micro.fontSize, 9.5);
      expect(scale.rowNumber.fontSize, 9.5);
    });

    test('landscape keeps readable minimums at stage scale .75', () {
      final RhineTypeScale scale = RhineTypeScale.landscape(0.75);
      expect(scale.brand.fontSize, greaterThanOrEqualTo(28));
      expect(scale.display.fontSize, greaterThanOrEqualTo(21));
      expect(scale.title.fontSize, greaterThanOrEqualTo(16));
      expect(scale.subtitle.fontSize, greaterThanOrEqualTo(12.5));
      expect(scale.body.fontSize, greaterThanOrEqualTo(12));
      expect(scale.label.fontSize, greaterThanOrEqualTo(9.5));
    });

    test('landscape scales up and clamps at 1.25', () {
      final RhineTypeScale unit = RhineTypeScale.landscape(1.0);
      final RhineTypeScale large = RhineTypeScale.landscape(1.6);
      expect(unit.body.fontSize, 16);
      expect(large.brand.fontSize, 55);
      expect(large.body.fontSize, 20);
      expect(RhineTypeScale.landscape(0.1).body.fontSize, 12);
    });

    test('tablet ramp is denser than landscape at unit scale', () {
      final RhineTypeScale tablet = RhineTypeScale.tablet();
      expect(tablet.brand.fontSize, 34);
      expect(tablet.title.fontSize, 21);
      expect(tablet.body.fontSize, 15);
    });

    test('forKind maps kinds and forwards the stage scale', () {
      expect(RhineTypeScale.forKind(RhineTypeScaleKind.portrait), RhineTypeScale.portrait());
      expect(RhineTypeScale.forKind(RhineTypeScaleKind.tablet), RhineTypeScale.tablet());
      expect(
        RhineTypeScale.forKind(RhineTypeScaleKind.landscape, stageScale: 0.75),
        RhineTypeScale.landscape(0.75),
      );
    });

    test('every style carries the offline family and symbol fallback', () {
      final RhineTypeScale scale = RhineTypeScale.tablet();
      final List<TextStyle> styles = <TextStyle>[
        scale.brand,
        scale.brandMeta,
        scale.display,
        scale.title,
        scale.subtitle,
        scale.body,
        scale.bodyStrong,
        scale.label,
        scale.micro,
        scale.rowNumber,
      ];
      for (final TextStyle style in styles) {
        expect(style.fontFamily, RhineTypeface.family);
        expect(style.fontFamilyFallback, contains(RhineTypeface.symbolFamily));
        expect(style.fontSize, isNotNull);
        expect(style.fontSize!, greaterThan(0));
      }
    });

    test('row numbers use tabular figures', () {
      final RhineTypeScale scale = RhineTypeScale.portrait();
      expect(scale.rowNumber.fontFeatures, contains(const FontFeature.tabularFigures()));
    });
  });

  group('offline font assets', () {
    test('four MiSans weights and the symbol fallback exist on disk', () {
      for (final String asset in RhineTypeface.allAssets) {
        expect(File(asset).existsSync(), isTrue, reason: 'missing ' + asset);
      }
      expect(File(RhineTypeface.symbolAsset).existsSync(), isTrue);
      expect(
        RhineTypeface.assetsByWeight.keys.toSet(),
        <FontWeight>{FontWeight.w300, FontWeight.w400, FontWeight.w600, FontWeight.w700},
      );
      expect(RhineTypeface.assetFor(FontWeight.w600), RhineTypeface.demiboldAsset);
      expect(RhineTypeface.assetFor(FontWeight.w900), RhineTypeface.regularAsset);
    });
  });

  group('RhineTheme', () {
    for (final RhineTestSurface surface in rhineTestSurfaces) {
      final RhineLayout layout = RhineLayout.fromSize(surface.size);
      test('tokens resolve for ' + surface.label, () {
        final ThemeData theme = RhineTheme.data(
          brightness: Brightness.light,
          layout: layout,
        );
        final RhineTypeScale expected = RhineTypeScale.forKind(
          layout.typeScaleKind,
          stageScale: layout.stageScale,
        );
        expect(theme.extension<RhineColors>(), RhineColors.light);
        expect(theme.extension<RhineTypeScale>(), expected);
        expect(theme.extension<RhineMotion>(), RhineMotion.standard);
        expect(theme.scaffoldBackgroundColor, RhineColors.light.canvas);
        expect(theme.canvasColor, RhineColors.light.canvas);
        expect(theme.colorScheme.brightness, Brightness.light);
        expect(theme.materialTapTargetSize, MaterialTapTargetSize.padded);
        expect(theme.visualDensity, VisualDensity.standard);
        expect(theme.textTheme.bodyLarge, isNotNull);
        expect(theme.textTheme.bodyLarge!.fontFamily, RhineTypeface.family);
        expect(theme.textTheme.bodyLarge!.fontSize, expected.body.fontSize);
        expect(
          theme.appBarTheme.toolbarHeight,
          RhineMetrics.forLayout(layout).topBarHeight,
        );
        expect(
          theme.pageTransitionsTheme.builders[TargetPlatform.android],
          isA<RhinePageTransitionsBuilder>(),
        );
      });
    }

    test('dark theme switches brightness and canvas', () {
      final RhineLayout layout = RhineLayout.fromSize(const Size(360, 800));
      final ThemeData theme = RhineTheme.dark(layout);
      expect(theme.brightness, Brightness.dark);
      expect(theme.colorScheme.brightness, Brightness.dark);
      expect(theme.scaffoldBackgroundColor, RhineColors.dark.canvas);
      expect(theme.textTheme.bodyLarge!.color, RhineColors.dark.ink);
    });
  });

  group('RhineMotion', () {
    test('durations follow the motion contract order', () {
      const RhineMotion motion = RhineMotion.standard;
      expect(motion.fast.inMilliseconds, lessThan(motion.base.inMilliseconds));
      expect(motion.base.inMilliseconds, lessThan(motion.medium.inMilliseconds));
      expect(motion.medium.inMilliseconds, lessThan(motion.slow.inMilliseconds));
      expect(motion.page, const Duration(milliseconds: 280));
      expect(motion.reversePage, const Duration(milliseconds: 220));
      expect(motion.overlay.inMilliseconds, lessThan(motion.page.inMilliseconds));
    });

    test('effective collapses to zero when animations are disabled', () {
      const RhineMotion motion = RhineMotion.standard;
      expect(
        motion.effective(motion.page, disableAnimations: true),
        Duration.zero,
      );
      expect(
        motion.effective(motion.page, disableAnimations: false),
        motion.page,
      );
    });

    test('copyWith and lerp keep the extension value semantics', () {
      const RhineMotion motion = RhineMotion.standard;
      expect(motion.copyWith(), motion);
      expect(motion.lerp(motion, 0.5), motion);
    });
  });
}
