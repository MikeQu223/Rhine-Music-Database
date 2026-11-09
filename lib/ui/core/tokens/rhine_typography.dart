import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show clampDouble;

/// The offline MiSans pack that ships in `Assets/fonts`.
///
/// The asset files exist in the repository, but `pubspec.yaml` does not yet
/// declare a `fonts:` section (M0 owns that file). Until M0 registers them the
/// runtime family below falls back to the platform sans font. Widget/golden
/// tests register the same real files through [FontLoader] so the visual
/// contract is still exercised.
abstract final class RhineTypeface {
  static const String family = 'RhineMiSans';
  static const String symbolFamily = 'NotoSansSymbols2';

  static const String lightAsset = 'Assets/fonts/RhineMiSans-light.otf';
  static const String regularAsset = 'Assets/fonts/RhineMiSans-regular.otf';
  static const String demiboldAsset = 'Assets/fonts/RhineMiSans-demibold.otf';
  static const String boldAsset = 'Assets/fonts/RhineMiSans-bold.otf';
  static const String symbolAsset = 'Assets/fonts/NotoSansSymbols2-Regular.ttf';

  static const FontWeight light = FontWeight.w300;
  static const FontWeight regular = FontWeight.w400;
  static const FontWeight demibold = FontWeight.w600;
  static const FontWeight bold = FontWeight.w700;

  /// Fallback chain for glyphs that MiSans does not cover (arrows, music
  /// symbols, box drawing). The duplicated alias keeps both the declared
  /// family and the font's own internal name resolvable offline.
  static const List<String> fallback = <String>[
    symbolFamily,
    'Noto Sans Symbols 2',
  ];

  static final Map<FontWeight, String> assetsByWeight = <FontWeight, String>{
    light: lightAsset,
    regular: regularAsset,
    demibold: demiboldAsset,
    bold: boldAsset,
  };

  static const List<String> allAssets = <String>[
    lightAsset,
    regularAsset,
    demiboldAsset,
    boldAsset,
  ];

  static String assetFor(FontWeight weight) => assetsByWeight[weight] ?? regularAsset;
}

/// Which size ramp the shell should use.
enum RhineTypeScaleKind {
  /// Independent phone-portrait ramp (short-side < 600, portrait).
  portrait,

  /// Phone landscape ramp, scaled by `clamp(height / 1080, .75, 1.25)`.
  landscape,

  /// Tablet / desktop ramp (short-side >= 600 or landscape tablet).
  tablet,
}

/// Typographic tokens. Styles intentionally carry no colour so they inherit
/// from the surrounding [DefaultTextStyle]; use `copyWith(color: ...)`.
@immutable
class RhineTypeScale extends ThemeExtension<RhineTypeScale> {
  const RhineTypeScale({
    required this.brand,
    required this.brandMeta,
    required this.display,
    required this.title,
    required this.subtitle,
    required this.body,
    required this.bodyStrong,
    required this.label,
    required this.micro,
    required this.rowNumber,
    required this.textTheme,
  });

  factory RhineTypeScale.portrait() {
    return RhineTypeScale._build(
      brandSize: 22,
      brandMetaSize: 9.5,
      displaySize: 22,
      titleSize: 18,
      subtitleSize: 14.5,
      bodySize: 14,
      labelSize: 10.5,
      microSize: 9.5,
      rowNumberSize: 9.5,
    );
  }

  factory RhineTypeScale.landscape(double stageScale) {
    final double s = clampDouble(stageScale, 0.75, 1.25);
    return RhineTypeScale._build(
      brandSize: 44 * s < 28 ? 28 : 44 * s,
      brandMetaSize: 13 * s < 9 ? 9 : 13 * s,
      displaySize: 30 * s < 21 ? 21 : 30 * s,
      titleSize: 22 * s < 16 ? 16 : 22 * s,
      subtitleSize: 17 * s < 12.5 ? 12.5 : 17 * s,
      bodySize: 16 * s < 12 ? 12 : 16 * s,
      labelSize: 11 * s < 9.5 ? 9.5 : 11 * s,
      microSize: 9.5 * s < 8.5 ? 8.5 : 9.5 * s,
      rowNumberSize: 10 * s < 9 ? 9 : 10 * s,
    );
  }

  factory RhineTypeScale.tablet() {
    return RhineTypeScale._build(
      brandSize: 34,
      brandMetaSize: 12,
      displaySize: 28,
      titleSize: 21,
      subtitleSize: 16,
      bodySize: 15,
      labelSize: 11,
      microSize: 10,
      rowNumberSize: 10,
    );
  }

  factory RhineTypeScale.forKind(RhineTypeScaleKind kind, {double stageScale = 1.0}) {
    switch (kind) {
      case RhineTypeScaleKind.portrait:
        return RhineTypeScale.portrait();
      case RhineTypeScaleKind.landscape:
        return RhineTypeScale.landscape(stageScale);
      case RhineTypeScaleKind.tablet:
        return RhineTypeScale.tablet();
    }
  }

  factory RhineTypeScale._build({
    required double brandSize,
    required double brandMetaSize,
    required double displaySize,
    required double titleSize,
    required double subtitleSize,
    required double bodySize,
    required double labelSize,
    required double microSize,
    required double rowNumberSize,
  }) {
    final TextStyle brand = _style(brandSize, RhineTypeface.bold, height: 1.0, tracking: 0.02);
    final TextStyle brandMeta = _style(brandMetaSize, RhineTypeface.demibold, height: 1.2, tracking: 0.06);
    final TextStyle display = _style(displaySize, RhineTypeface.light, height: 1.08, tracking: -0.01);
    final TextStyle title = _style(titleSize, RhineTypeface.regular, height: 1.2);
    final TextStyle subtitle = _style(subtitleSize, RhineTypeface.regular, height: 1.35, tracking: 0.005);
    final TextStyle body = _style(bodySize, RhineTypeface.regular, height: 1.45, tracking: 0.005);
    final TextStyle bodyStrong = _style(bodySize, RhineTypeface.demibold, height: 1.45, tracking: 0.005);
    final TextStyle label = _style(labelSize, RhineTypeface.demibold, height: 1.2, tracking: 0.09);
    final TextStyle micro = _style(microSize, RhineTypeface.regular, height: 1.15, tracking: 0.06);
    final TextStyle rowNumber = _style(rowNumberSize, RhineTypeface.regular, height: 1.0, tracking: 0.02, tabular: true);

    final TextTheme textTheme = TextTheme(
      displayLarge: display,
      displayMedium: display,
      displaySmall: display,
      headlineLarge: title,
      headlineMedium: title,
      headlineSmall: subtitle,
      titleLarge: title,
      titleMedium: subtitle,
      titleSmall: subtitle,
      bodyLarge: body,
      bodyMedium: body,
      bodySmall: label,
      labelLarge: label,
      labelMedium: label,
      labelSmall: micro,
    );

    return RhineTypeScale(
      brand: brand,
      brandMeta: brandMeta,
      display: display,
      title: title,
      subtitle: subtitle,
      body: body,
      bodyStrong: bodyStrong,
      label: label,
      micro: micro,
      rowNumber: rowNumber,
      textTheme: textTheme,
    );
  }

  final TextStyle brand;
  final TextStyle brandMeta;
  final TextStyle display;
  final TextStyle title;
  final TextStyle subtitle;
  final TextStyle body;
  final TextStyle bodyStrong;
  final TextStyle label;
  final TextStyle micro;
  final TextStyle rowNumber;
  final TextTheme textTheme;

  static TextStyle _style(
    double size,
    FontWeight weight, {
    required double height,
    double tracking = 0,
    bool tabular = false,
  }) {
    return TextStyle(
      fontFamily: RhineTypeface.family,
      fontFamilyFallback: RhineTypeface.fallback,
      fontSize: size,
      fontWeight: weight,
      height: height,
      letterSpacing: size * tracking,
      leadingDistribution: TextLeadingDistribution.even,
      fontFeatures: tabular ? <FontFeature>[FontFeature.tabularFigures()] : null,
    );
  }

  @override
  RhineTypeScale copyWith({
    TextStyle? brand,
    TextStyle? brandMeta,
    TextStyle? display,
    TextStyle? title,
    TextStyle? subtitle,
    TextStyle? body,
    TextStyle? bodyStrong,
    TextStyle? label,
    TextStyle? micro,
    TextStyle? rowNumber,
    TextTheme? textTheme,
  }) {
    return RhineTypeScale(
      brand: brand ?? this.brand,
      brandMeta: brandMeta ?? this.brandMeta,
      display: display ?? this.display,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      body: body ?? this.body,
      bodyStrong: bodyStrong ?? this.bodyStrong,
      label: label ?? this.label,
      micro: micro ?? this.micro,
      rowNumber: rowNumber ?? this.rowNumber,
      textTheme: textTheme ?? this.textTheme,
    );
  }

  @override
  RhineTypeScale lerp(covariant RhineTypeScale? other, double t) {
    if (other == null) {
      return this;
    }
    return RhineTypeScale(
      brand: TextStyle.lerp(brand, other.brand, t)!,
      brandMeta: TextStyle.lerp(brandMeta, other.brandMeta, t)!,
      display: TextStyle.lerp(display, other.display, t)!,
      title: TextStyle.lerp(title, other.title, t)!,
      subtitle: TextStyle.lerp(subtitle, other.subtitle, t)!,
      body: TextStyle.lerp(body, other.body, t)!,
      bodyStrong: TextStyle.lerp(bodyStrong, other.bodyStrong, t)!,
      label: TextStyle.lerp(label, other.label, t)!,
      micro: TextStyle.lerp(micro, other.micro, t)!,
      rowNumber: TextStyle.lerp(rowNumber, other.rowNumber, t)!,
      textTheme: TextTheme.lerp(textTheme, other.textTheme, t),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is RhineTypeScale
        && other.brand == brand
        && other.brandMeta == brandMeta
        && other.display == display
        && other.title == title
        && other.subtitle == subtitle
        && other.body == body
        && other.bodyStrong == bodyStrong
        && other.label == label
        && other.micro == micro
        && other.rowNumber == rowNumber
        && other.textTheme == textTheme;
  }

  @override
  int get hashCode => Object.hash(
    brand,
    brandMeta,
    display,
    title,
    subtitle,
    body,
    bodyStrong,
    label,
    micro,
    rowNumber,
    textTheme,
  );
}