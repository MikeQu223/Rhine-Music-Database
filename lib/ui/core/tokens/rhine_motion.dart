import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show lerpDouble;

/// Motion tokens. Durations are intentionally short and quiet: the Qt build
/// used 80-180 ms fades and 220-300 ms sheet/page settles.
@immutable
class RhineMotion extends ThemeExtension<RhineMotion> {
  const RhineMotion({
    required this.fast,
    required this.base,
    required this.medium,
    required this.slow,
    required this.page,
    required this.reversePage,
    required this.overlay,
    required this.toast,
    required this.standardCurve,
    required this.emphasizedCurve,
    required this.exitCurve,
    required this.driftCurve,
  });

  /// The single production instance. Kept as a const so widget tests can
  /// compare against it without pumping a theme.
  static const RhineMotion standard = RhineMotion(
    fast: Duration(milliseconds: 120),
    base: Duration(milliseconds: 160),
    medium: Duration(milliseconds: 220),
    slow: Duration(milliseconds: 320),
    page: Duration(milliseconds: 280),
    reversePage: Duration(milliseconds: 220),
    overlay: Duration(milliseconds: 180),
    toast: Duration(milliseconds: 240),
    standardCurve: Cubic(0.22, 0.0, 0.0, 1.0),
    emphasizedCurve: Cubic(0.16, 1.0, 0.3, 1.0),
    exitCurve: Cubic(0.4, 0.0, 1.0, 1.0),
    driftCurve: Cubic(0.65, 0.05, 0.36, 1.0),
  );

  final Duration fast;
  final Duration base;
  final Duration medium;
  final Duration slow;
  final Duration page;
  final Duration reversePage;
  final Duration overlay;
  final Duration toast;
  final Curve standardCurve;
  final Curve emphasizedCurve;
  final Curve exitCurve;
  final Curve driftCurve;

  /// Respects the platform "remove animations" accessibility setting.
  Duration effective(Duration duration, {required bool disableAnimations}) {
    return disableAnimations ? Duration.zero : duration;
  }

  @override
  RhineMotion copyWith({
    Duration? fast,
    Duration? base,
    Duration? medium,
    Duration? slow,
    Duration? page,
    Duration? reversePage,
    Duration? overlay,
    Duration? toast,
    Curve? standardCurve,
    Curve? emphasizedCurve,
    Curve? exitCurve,
    Curve? driftCurve,
  }) {
    return RhineMotion(
      fast: fast ?? this.fast,
      base: base ?? this.base,
      medium: medium ?? this.medium,
      slow: slow ?? this.slow,
      page: page ?? this.page,
      reversePage: reversePage ?? this.reversePage,
      overlay: overlay ?? this.overlay,
      toast: toast ?? this.toast,
      standardCurve: standardCurve ?? this.standardCurve,
      emphasizedCurve: emphasizedCurve ?? this.emphasizedCurve,
      exitCurve: exitCurve ?? this.exitCurve,
      driftCurve: driftCurve ?? this.driftCurve,
    );
  }

  @override
  RhineMotion lerp(covariant RhineMotion? other, double t) {
    if (other == null) {
      return this;
    }
    Duration lerpDuration(Duration a, Duration b) {
      return Duration(
        milliseconds: lerpDouble(a.inMilliseconds, b.inMilliseconds, t)!.round(),
      );
    }

    return RhineMotion(
      fast: lerpDuration(fast, other.fast),
      base: lerpDuration(base, other.base),
      medium: lerpDuration(medium, other.medium),
      slow: lerpDuration(slow, other.slow),
      page: lerpDuration(page, other.page),
      reversePage: lerpDuration(reversePage, other.reversePage),
      overlay: lerpDuration(overlay, other.overlay),
      toast: lerpDuration(toast, other.toast),
      standardCurve: t < 0.5 ? standardCurve : other.standardCurve,
      emphasizedCurve: t < 0.5 ? emphasizedCurve : other.emphasizedCurve,
      exitCurve: t < 0.5 ? exitCurve : other.exitCurve,
      driftCurve: t < 0.5 ? driftCurve : other.driftCurve,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is RhineMotion
        && other.fast == fast
        && other.base == base
        && other.medium == medium
        && other.slow == slow
        && other.page == page
        && other.reversePage == reversePage
        && other.overlay == overlay
        && other.toast == toast
        && other.standardCurve == standardCurve
        && other.emphasizedCurve == emphasizedCurve
        && other.exitCurve == exitCurve
        && other.driftCurve == driftCurve;
  }

  @override
  int get hashCode => Object.hash(
    fast,
    base,
    medium,
    slow,
    page,
    reversePage,
    overlay,
    toast,
    standardCurve,
    emphasizedCurve,
    exitCurve,
    driftCurve,
  );
}
