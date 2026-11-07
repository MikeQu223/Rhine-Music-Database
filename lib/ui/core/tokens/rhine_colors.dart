import 'package:flutter/material.dart';

/// Semantic colour tokens for the Rhine Music Database design system.
///
/// The palette is derived from the Qt build (warm paper in light mode, deep
/// petrol in dark mode) and from the shipped preview renders under
/// `Assets/previews`. Every token that is used for body copy is tuned to meet
/// WCAG AA (>= 4.5:1) on both [canvas] and [surface].
///
/// Translucent scrims are intentionally opaque tokens; use
/// `Color.withValues(alpha: ...)` at the call site when a veil is needed.
@immutable
class RhineColors extends ThemeExtension<RhineColors> {
  const RhineColors({
    required this.brightness,
    required this.canvas,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceSunken,
    required this.ink,
    required this.inkSecondary,
    required this.inkTertiary,
    required this.rule,
    required this.ruleStrong,
    required this.accent,
    required this.onAccent,
    required this.accentSoft,
    required this.accentGold,
    required this.onAccentGold,
    required this.accentGoldInk,
    required this.danger,
    required this.dangerSoft,
    required this.success,
    required this.warning,
    required this.playerBar,
    required this.playerBarInk,
    required this.stageMask,
    required this.scrim,
    required this.selection,
  });

  /// Light "warm paper" scheme used by the desktop build.
  static const RhineColors light = RhineColors(
    brightness: Brightness.light,
    canvas: Color(0xFFF7F6EC),
    surface: Color(0xFFEDECE3),
    surfaceRaised: Color(0xFFFBFAF2),
    surfaceSunken: Color(0xFFE6E4D9),
    ink: Color(0xFF141613),
    inkSecondary: Color(0xFF4A4E46),
    inkTertiary: Color(0xFF62665D),
    rule: Color(0xFFC9C7B9),
    ruleStrong: Color(0xFFA8A698),
    accent: Color(0xFF5E6552),
    onAccent: Color(0xFFF7F6EC),
    accentSoft: Color(0x245E6552),
    accentGold: Color(0xFFD5A348),
    onAccentGold: Color(0xFF241A08),
    accentGoldInk: Color(0xFF7A5D1C),
    danger: Color(0xFF8F4A3F),
    dangerSoft: Color(0x1F8F4A3F),
    success: Color(0xFF4C6B57),
    warning: Color(0xFF7A5D1C),
    playerBar: Color(0xFFE4E2D6),
    playerBarInk: Color(0xFF141613),
    stageMask: Color(0xFFE5E3D8),
    scrim: Color(0xFF0C0F0E),
    selection: Color(0x465E6552),
  );

  /// Dark "petrol" scheme used by the desktop build.
  static const RhineColors dark = RhineColors(
    brightness: Brightness.dark,
    canvas: Color(0xFF121A1D),
    surface: Color(0xFF171F22),
    surfaceRaised: Color(0xFF1D2729),
    surfaceSunken: Color(0xFF0D1416),
    ink: Color(0xFFEBEBEB),
    inkSecondary: Color(0xFFB9BDB4),
    inkTertiary: Color(0xFF9AA096),
    rule: Color(0xFF2E3A3D),
    ruleStrong: Color(0xFF46565A),
    accent: Color(0xFFB0BD87),
    onAccent: Color(0xFF121A1D),
    accentSoft: Color(0x33B0BD87),
    accentGold: Color(0xFFE0B360),
    onAccentGold: Color(0xFF1C1509),
    accentGoldInk: Color(0xFFE0B360),
    danger: Color(0xFFE08578),
    dangerSoft: Color(0x33E08578),
    success: Color(0xFF93C2A5),
    warning: Color(0xFFE0B360),
    playerBar: Color(0xFF162024),
    playerBarInk: Color(0xFFEBEBEB),
    stageMask: Color(0xFF0B1214),
    scrim: Color(0xFF05090A),
    selection: Color(0x66B0BD87),
  );

  final Brightness brightness;
  final Color canvas;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceSunken;
  final Color ink;
  final Color inkSecondary;
  final Color inkTertiary;
  final Color rule;
  final Color ruleStrong;

  /// Olive brand colour. Meets AA on both canvases, so it can carry text.
  final Color accent;
  final Color onAccent;
  final Color accentSoft;

  /// Metallic gold. Decorative on light (2.1:1) - never use for body copy.
  final Color accentGold;
  final Color onAccentGold;

  /// Readable gold for text/marks on both canvases.
  final Color accentGoldInk;
  final Color danger;
  final Color dangerSoft;
  final Color success;
  final Color warning;
  final Color playerBar;
  final Color playerBarInk;
  final Color stageMask;

  /// Full-strength scrim colour; apply alpha at the call site.
  final Color scrim;
  final Color selection;

  bool get isDark => brightness == Brightness.dark;

  static RhineColors resolve(Brightness brightness) {
    return brightness == Brightness.dark ? dark : light;
  }

  /// Flat name -> colour map used by docs, debug tooling and token tests.
  Map<String, Color> get swatches => <String, Color>{
    'canvas': canvas,
    'surface': surface,
    'surfaceRaised': surfaceRaised,
    'surfaceSunken': surfaceSunken,
    'ink': ink,
    'inkSecondary': inkSecondary,
    'inkTertiary': inkTertiary,
    'rule': rule,
    'ruleStrong': ruleStrong,
    'accent': accent,
    'onAccent': onAccent,
    'accentSoft': accentSoft,
    'accentGold': accentGold,
    'onAccentGold': onAccentGold,
    'accentGoldInk': accentGoldInk,
    'danger': danger,
    'dangerSoft': dangerSoft,
    'success': success,
    'warning': warning,
    'playerBar': playerBar,
    'playerBarInk': playerBarInk,
    'stageMask': stageMask,
    'scrim': scrim,
    'selection': selection,
  };

  ColorScheme toColorScheme() {
    return ColorScheme(
      brightness: brightness,
      primary: accent,
      onPrimary: onAccent,
      primaryContainer: accentSoft,
      onPrimaryContainer: ink,
      secondary: accentGold,
      onSecondary: onAccentGold,
      secondaryContainer: accentSoft,
      onSecondaryContainer: ink,
      tertiary: success,
      onTertiary: onAccent,
      tertiaryContainer: surfaceRaised,
      onTertiaryContainer: ink,
      error: danger,
      onError: onAccent,
      errorContainer: dangerSoft,
      onErrorContainer: ink,
      surface: canvas,
      onSurface: ink,
      surfaceDim: surfaceSunken,
      surfaceBright: surfaceRaised,
      surfaceContainerLowest: surfaceSunken,
      surfaceContainerLow: canvas,
      surfaceContainer: surface,
      surfaceContainerHigh: surfaceRaised,
      surfaceContainerHighest: surfaceRaised,
      onSurfaceVariant: inkSecondary,
      outline: ruleStrong,
      outlineVariant: rule,
      shadow: const Color(0xFF000000),
      scrim: scrim,
      inverseSurface: ink,
      onInverseSurface: canvas,
      inversePrimary: accentGold,
      surfaceTint: Colors.transparent,
    );
  }

  @override
  RhineColors copyWith({
    Brightness? brightness,
    Color? canvas,
    Color? surface,
    Color? surfaceRaised,
    Color? surfaceSunken,
    Color? ink,
    Color? inkSecondary,
    Color? inkTertiary,
    Color? rule,
    Color? ruleStrong,
    Color? accent,
    Color? onAccent,
    Color? accentSoft,
    Color? accentGold,
    Color? onAccentGold,
    Color? accentGoldInk,
    Color? danger,
    Color? dangerSoft,
    Color? success,
    Color? warning,
    Color? playerBar,
    Color? playerBarInk,
    Color? stageMask,
    Color? scrim,
    Color? selection,
  }) {
    return RhineColors(
      brightness: brightness ?? this.brightness,
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      surfaceSunken: surfaceSunken ?? this.surfaceSunken,
      ink: ink ?? this.ink,
      inkSecondary: inkSecondary ?? this.inkSecondary,
      inkTertiary: inkTertiary ?? this.inkTertiary,
      rule: rule ?? this.rule,
      ruleStrong: ruleStrong ?? this.ruleStrong,
      accent: accent ?? this.accent,
      onAccent: onAccent ?? this.onAccent,
      accentSoft: accentSoft ?? this.accentSoft,
      accentGold: accentGold ?? this.accentGold,
      onAccentGold: onAccentGold ?? this.onAccentGold,
      accentGoldInk: accentGoldInk ?? this.accentGoldInk,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      playerBar: playerBar ?? this.playerBar,
      playerBarInk: playerBarInk ?? this.playerBarInk,
      stageMask: stageMask ?? this.stageMask,
      scrim: scrim ?? this.scrim,
      selection: selection ?? this.selection,
    );
  }

  @override
  RhineColors lerp(covariant RhineColors? other, double t) {
    if (other == null) {
      return this;
    }
    return RhineColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      surfaceSunken: Color.lerp(surfaceSunken, other.surfaceSunken, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkSecondary: Color.lerp(inkSecondary, other.inkSecondary, t)!,
      inkTertiary: Color.lerp(inkTertiary, other.inkTertiary, t)!,
      rule: Color.lerp(rule, other.rule, t)!,
      ruleStrong: Color.lerp(ruleStrong, other.ruleStrong, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      accentGold: Color.lerp(accentGold, other.accentGold, t)!,
      onAccentGold: Color.lerp(onAccentGold, other.onAccentGold, t)!,
      accentGoldInk: Color.lerp(accentGoldInk, other.accentGoldInk, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      playerBar: Color.lerp(playerBar, other.playerBar, t)!,
      playerBarInk: Color.lerp(playerBarInk, other.playerBarInk, t)!,
      stageMask: Color.lerp(stageMask, other.stageMask, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
      selection: Color.lerp(selection, other.selection, t)!,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is RhineColors
        && other.brightness == brightness
        && other.canvas == canvas
        && other.surface == surface
        && other.surfaceRaised == surfaceRaised
        && other.surfaceSunken == surfaceSunken
        && other.ink == ink
        && other.inkSecondary == inkSecondary
        && other.inkTertiary == inkTertiary
        && other.rule == rule
        && other.ruleStrong == ruleStrong
        && other.accent == accent
        && other.onAccent == onAccent
        && other.accentSoft == accentSoft
        && other.accentGold == accentGold
        && other.onAccentGold == onAccentGold
        && other.accentGoldInk == accentGoldInk
        && other.danger == danger
        && other.dangerSoft == dangerSoft
        && other.success == success
        && other.warning == warning
        && other.playerBar == playerBar
        && other.playerBarInk == playerBarInk
        && other.stageMask == stageMask
        && other.scrim == scrim
        && other.selection == selection;
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    brightness,
    canvas,
    surface,
    surfaceRaised,
    surfaceSunken,
    ink,
    inkSecondary,
    inkTertiary,
    rule,
    ruleStrong,
    accent,
    onAccent,
    accentSoft,
    accentGold,
    onAccentGold,
    accentGoldInk,
    danger,
    dangerSoft,
    success,
    warning,
    playerBar,
    playerBarInk,
    stageMask,
    scrim,
    selection,
  ]);
}