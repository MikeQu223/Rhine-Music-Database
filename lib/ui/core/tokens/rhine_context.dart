import 'package:flutter/material.dart';

import '../responsive/rhine_breakpoints.dart';
import 'rhine_colors.dart';
import 'rhine_motion.dart';
import 'rhine_typography.dart';

/// Short accessors for the design system, with safe fallbacks when a subtree
/// is rendered without [RhineTheme] (useful in isolated widget tests).
extension RhineThemeContext on BuildContext {
  RhineColors get rhineColors {
    final ThemeData theme = Theme.of(this);
    return theme.extension<RhineColors>() ?? RhineColors.resolve(theme.brightness);
  }

  RhineTypeScale get rhineType {
    final RhineLayout layout = rhineLayout;
    return Theme.of(this).extension<RhineTypeScale>() ??
        RhineTypeScale.forKind(layout.typeScaleKind, stageScale: layout.stageScale);
  }

  RhineMotion get rhineMotion {
    return Theme.of(this).extension<RhineMotion>() ?? RhineMotion.standard;
  }

  RhineLayout get rhineLayout {
    return RhineLayout.fromMediaQuery(MediaQuery.of(this));
  }

  RhineMetrics get rhineMetrics => RhineMetrics.forLayout(rhineLayout);

  bool get rhineReduceMotion => MediaQuery.maybeDisableAnimationsOf(this) ?? false;

  Duration rhineDuration(Duration duration) {
    return rhineReduceMotion ? Duration.zero : duration;
  }

  double get rhineTextScale => MediaQuery.textScalerOf(this).scale(1);
}
