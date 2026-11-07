import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../tokens/rhine_colors.dart';

/// Resolved system-bar appearance for one [RhineColors] scheme.
@immutable
class RhineSystemUiStyle {
  const RhineSystemUiStyle({
    required this.statusBarColor,
    required this.navigationBarColor,
    required this.statusBarIconBrightness,
    required this.statusBarBrightness,
    required this.navigationBarIconBrightness,
    required this.navigationBarDividerColor,
    required this.systemStatusBarContrastEnforced,
    required this.systemNavigationBarContrastEnforced,
  });

  final Color statusBarColor;
  final Color navigationBarColor;

  /// Android status-bar icon brightness (light icons on a dark bar).
  final Brightness statusBarIconBrightness;

  /// iOS status-bar content brightness (inverse of the Android field).
  final Brightness statusBarBrightness;
  final Brightness navigationBarIconBrightness;
  final Color navigationBarDividerColor;
  final bool systemStatusBarContrastEnforced;
  final bool systemNavigationBarContrastEnforced;

  SystemUiOverlayStyle toOverlayStyle() {
    return SystemUiOverlayStyle(
      statusBarColor: statusBarColor,
      statusBarIconBrightness: statusBarIconBrightness,
      statusBarBrightness: statusBarBrightness,
      systemStatusBarContrastEnforced: systemStatusBarContrastEnforced,
      systemNavigationBarColor: navigationBarColor,
      systemNavigationBarIconBrightness: navigationBarIconBrightness,
      systemNavigationBarDividerColor: navigationBarDividerColor,
      systemNavigationBarContrastEnforced: systemNavigationBarContrastEnforced,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is RhineSystemUiStyle
        && other.statusBarColor == statusBarColor
        && other.navigationBarColor == navigationBarColor
        && other.statusBarIconBrightness == statusBarIconBrightness
        && other.statusBarBrightness == statusBarBrightness
        && other.navigationBarIconBrightness == navigationBarIconBrightness
        && other.navigationBarDividerColor == navigationBarDividerColor
        && other.systemStatusBarContrastEnforced == systemStatusBarContrastEnforced
        && other.systemNavigationBarContrastEnforced == systemNavigationBarContrastEnforced;
  }

  @override
  int get hashCode => Object.hash(
    statusBarColor,
    navigationBarColor,
    statusBarIconBrightness,
    statusBarBrightness,
    navigationBarIconBrightness,
    navigationBarDividerColor,
    systemStatusBarContrastEnforced,
    systemNavigationBarContrastEnforced,
  );
}

/// Edge-to-edge system chrome, synchronised with the active theme.
abstract final class RhineSystemUi {
  /// Transparent bars edge-to-edge; no black letterbox in landscape.
  static Future<void> enableEdgeToEdge() {
    return SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  static RhineSystemUiStyle styleFor(RhineColors colors) {
    final bool dark = colors.isDark;
    return RhineSystemUiStyle(
      statusBarColor: Colors.transparent,
      navigationBarColor: Colors.transparent,
      statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      navigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      navigationBarDividerColor: Colors.transparent,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static SystemUiOverlayStyle overlayStyleFor(RhineColors colors) {
    return styleFor(colors).toOverlayStyle();
  }

  static void apply(RhineColors colors) {
    SystemChrome.setSystemUIOverlayStyle(overlayStyleFor(colors));
  }

  /// Resolves the effective overlay style for the current theme brightness.
  static SystemUiOverlayStyle overlayStyleOf(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final RhineColors colors =
        theme.extension<RhineColors>() ?? RhineColors.resolve(theme.brightness);
    return overlayStyleFor(colors);
  }
}

/// Declares the system-bar style for a subtree.
class RhineSystemUiRegion extends StatelessWidget {
  const RhineSystemUiRegion({super.key, required this.colors, required this.child});

  final RhineColors colors;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: RhineSystemUi.overlayStyleFor(colors),
      child: child,
    );
  }
}

/// Installs edge-to-edge once and keeps the overlay style in sync with the
/// current colour tokens (including live light/dark switches).
///
/// System bar policy:
///
/// * Both bars are transparent and the app draws edge to edge, so the canvas
///   continues under the status bar and the gesture area in every orientation.
/// * Icon brightness follows the colour scheme (light icons on dark canvas),
///   and both contrast-enforcement flags are disabled: the canvas already
///   provides the contrast, and the platform scrim would paint a grey band
///   over the wordmark.
/// * Content never draws under the bars by itself; the shell applies
///   [MediaQuery.viewPadding] through [SafeArea] while the modal layer keeps
///   its barrier full-bleed.
/// * Leaving the scope (route popped, theme swapper unmounted) restores the
///   overlay style that was active before the scope mounted, so a nested
///   scope never leaks its brightness into the rest of the app.
class RhineSystemUiScope extends StatefulWidget {
  const RhineSystemUiScope({
    super.key,
    required this.colors,
    required this.child,
    this.edgeToEdge = true,
  });

  final RhineColors colors;
  final Widget child;
  final bool edgeToEdge;

  @override
  State<RhineSystemUiScope> createState() => _RhineSystemUiScopeState();
}

class _RhineSystemUiScopeState extends State<RhineSystemUiScope> {
  /// Overlay style that was in effect before this scope mounted.
  SystemUiOverlayStyle? _previousStyle;

  @override
  void initState() {
    super.initState();
    _previousStyle = SystemChrome.latestStyle;
    _applyStyle();
  }

  @override
  void didUpdateWidget(covariant RhineSystemUiScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.colors != widget.colors ||
        oldWidget.edgeToEdge != widget.edgeToEdge) {
      _applyStyle();
    }
  }

  @override
  void dispose() {
    // Hand the bars back to whoever owned them before this scope; without this
    // a dark-themed sub-tree would keep light status-bar icons after it leaves
    // the tree.
    final SystemUiOverlayStyle? previous = _previousStyle;
    if (previous != null) {
      SystemChrome.setSystemUIOverlayStyle(previous);
    }
    super.dispose();
  }

  void _applyStyle() {
    if (widget.edgeToEdge) {
      unawaited(RhineSystemUi.enableEdgeToEdge());
    }
    RhineSystemUi.apply(widget.colors);
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: RhineSystemUi.overlayStyleFor(widget.colors),
      child: widget.child,
    );
  }
}
