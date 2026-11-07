import 'package:flutter/material.dart';

import '../motion/rhine_transitions.dart';
import '../responsive/rhine_breakpoints.dart';
import 'rhine_colors.dart';
import 'rhine_motion.dart';
import 'rhine_spacing.dart';
import 'rhine_typography.dart';

/// Builds [ThemeData] for the Rhine shell.
///
/// The type ramp depends on the resolved [RhineLayout]; rebuild the theme when
/// the window class or orientation changes (RhineApp does this in a Builder).
abstract final class RhineTheme {
  static ThemeData light(RhineLayout layout) {
    return data(brightness: Brightness.light, layout: layout);
  }

  static ThemeData dark(RhineLayout layout) {
    return data(brightness: Brightness.dark, layout: layout);
  }

  static ThemeData data({
    required Brightness brightness,
    required RhineLayout layout,
  }) {
    final RhineColors colors = RhineColors.resolve(brightness);
    final RhineTypeScale type = RhineTypeScale.forKind(
      layout.typeScaleKind,
      stageScale: layout.stageScale,
    );
    final RhineMotion motion = RhineMotion.standard;
    final ColorScheme scheme = colors.toColorScheme();
    final TextTheme textTheme = type.textTheme.apply(
      bodyColor: colors.ink,
      displayColor: colors.ink,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: colors.canvas,
      canvasColor: colors.canvas,
      cardColor: colors.surface,
      dividerColor: colors.rule,
      shadowColor: const Color(0xFF000000),
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      hoverColor: colors.ink.withValues(alpha: 0.04),
      focusColor: colors.accent.withValues(alpha: 0.20),
      disabledColor: colors.inkTertiary.withValues(alpha: 0.45),
      textTheme: textTheme,
      primaryTextTheme: textTheme.apply(
        bodyColor: colors.onAccent,
        displayColor: colors.onAccent,
      ),
      iconTheme: IconThemeData(color: colors.ink, size: RhineSizes.icon),
      primaryIconTheme: IconThemeData(color: colors.onAccent, size: RhineSizes.icon),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.canvas,
        foregroundColor: colors.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        toolbarHeight: RhineMetrics.forLayout(layout).topBarHeight,
        titleTextStyle: type.title.copyWith(color: colors.ink),
      ),
      dividerTheme: DividerThemeData(
        color: colors.rule,
        thickness: RhineBorders.hairline,
        space: RhineBorders.hairline,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colors.ink,
        selectionColor: colors.accent.withValues(alpha: 0.28),
        selectionHandleColor: colors.accent,
      ),
      sliderTheme: SliderThemeData(
        trackHeight: RhineSizes.progressTrack,
        activeTrackColor: colors.ink,
        inactiveTrackColor: colors.rule,
        thumbColor: colors.ink,
        overlayColor: colors.accent.withValues(alpha: 0.12),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        trackShape: const RoundedRectSliderTrackShape(),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll<double>(3),
        radius: const Radius.circular(2),
        thumbColor: WidgetStateProperty.resolveWith<Color?>(
          (Set<WidgetState> states) {
            if (states.contains(WidgetState.dragged) || states.contains(WidgetState.hovered)) {
              return colors.inkSecondary;
            }
            return colors.rule;
          },
        ),
      ),
      tooltipTheme: TooltipThemeData(
        textStyle: type.micro.copyWith(color: colors.canvas),
        decoration: BoxDecoration(
          color: colors.ink,
          borderRadius: BorderRadius.circular(RhineRadii.sm),
        ),
        waitDuration: const Duration(milliseconds: 480),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: RhinePageTransitionsBuilder(),
          TargetPlatform.iOS: RhinePageTransitionsBuilder(),
          TargetPlatform.macOS: RhinePageTransitionsBuilder(),
          TargetPlatform.windows: RhinePageTransitionsBuilder(),
          TargetPlatform.linux: RhinePageTransitionsBuilder(),
          TargetPlatform.fuchsia: RhinePageTransitionsBuilder(),
        },
      ),
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      extensions: <ThemeExtension<dynamic>>[colors, type, motion],
    );
  }
}
