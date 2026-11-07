import 'dart:math' as math;

import 'package:flutter/material.dart';

/// One device class from the M2 gate matrix (7 sizes x light/dark).
@immutable
class RhineTestSurface {
  const RhineTestSurface(this.label, this.size);

  final String label;
  final Size size;

  /// Stable slug used by golden file names.
  String get slug => label.toLowerCase().replaceAll(' ', '-');

  @override
  String toString() => label;
}

const RhineTestSurface rhineSurfacePhoneSmall =
    RhineTestSurface('320x480 portrait', Size(320, 480));
const RhineTestSurface rhineSurfacePhoneCompact =
    RhineTestSurface('360x800 portrait', Size(360, 800));
const RhineTestSurface rhineSurfacePhoneTall =
    RhineTestSurface('411x891 portrait', Size(411, 891));
const RhineTestSurface rhineSurfaceLandscapeSmall =
    RhineTestSurface('800x360 landscape', Size(800, 360));
const RhineTestSurface rhineSurfaceLandscapeWide =
    RhineTestSurface('891x411 landscape', Size(891, 411));
const RhineTestSurface rhineSurfaceTabletSmall =
    RhineTestSurface('1024x768 landscape', Size(1024, 768));
const RhineTestSurface rhineSurfaceTabletWide =
    RhineTestSurface('1280x800 landscape', Size(1280, 800));

/// The seven gate sizes from plan section 4 / M2.
const List<RhineTestSurface> rhineTestSurfaces = <RhineTestSurface>[
  rhineSurfacePhoneSmall,
  rhineSurfacePhoneCompact,
  rhineSurfacePhoneTall,
  rhineSurfaceLandscapeSmall,
  rhineSurfaceLandscapeWide,
  rhineSurfaceTabletSmall,
  rhineSurfaceTabletWide,
];

const List<Brightness> rhineTestBrightnesses = <Brightness>[
  Brightness.light,
  Brightness.dark,
];

String rhineBrightnessSlug(Brightness brightness) {
  return brightness == Brightness.dark ? 'dark' : 'light';
}

/// Golden paths are relative to the test file that calls
/// [matchesGoldenFile]; all UI goldens live under test/ui/goldens.
String rhineGoldenPath(
  RhineTestSurface surface,
  Brightness brightness,
  String name,
) {
  return 'goldens/' +
      surface.slug +
      '_' +
      rhineBrightnessSlug(brightness) +
      '_' +
      name +
      '.png';
}

/// WCAG 2.x relative-luminance contrast ratio.
double rhineContrast(Color foreground, Color background) {
  final double first = foreground.computeLuminance();
  final double second = background.computeLuminance();
  final double lighter = math.max(first, second);
  final double darker = math.min(first, second);
  return (lighter + 0.05) / (darker + 0.05);
}
