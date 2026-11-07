import 'package:flutter/material.dart';

/// Shared page transition for the shell.
///
/// The desktop build used a short fade with a 1-2% horizontal drift; there is
/// no platform-specific zoom or Cupertino slide. When the platform asks for
/// reduced motion the child is rendered without any transition.
Widget rhinePageTransition(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child,
) {
  final bool reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  if (reduceMotion) {
    return child;
  }
  final Animation<double> enter = CurvedAnimation(
    parent: animation,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  final Animation<double> fade = CurvedAnimation(
    parent: animation,
    curve: const Interval(0.0, 0.85, curve: Curves.easeOut),
  );
  final Animation<double> depth = CurvedAnimation(
    parent: secondaryAnimation,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  return SlideTransition(
    position: Tween<Offset>(
      begin: const Offset(0.012, 0.0),
      end: Offset.zero,
    ).animate(enter),
    child: FadeTransition(
      opacity: fade,
      child: ScaleTransition(
        scale: Tween<double>(begin: 1.0, end: 0.985).animate(depth),
        child: child,
      ),
    ),
  );
}

/// [PageTransitionsBuilder] that delegates to [rhinePageTransition].
class RhinePageTransitionsBuilder extends PageTransitionsBuilder {
  const RhinePageTransitionsBuilder();

  static const Duration forwardDuration = Duration(milliseconds: 280);
  static const Duration reverseDuration = Duration(milliseconds: 220);

  @override
  Duration get transitionDuration => forwardDuration;

  @override
  Duration get reverseTransitionDuration => reverseDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return rhinePageTransition(context, animation, secondaryAnimation, child);
  }
}

/// Material page route using the Rhine motion contract.
class RhinePageRoute<T> extends PageRouteBuilder<T> {
  RhinePageRoute({
    required WidgetBuilder builder,
    RouteSettings? settings,
    bool fullscreenDialog = false,
    bool maintainState = true,
    Color? barrierColor,
    String? barrierLabel,
    bool barrierDismissible = false,
    bool opaque = true,
    bool allowSnapshotting = true,
  }) : super(
         settings: settings,
         fullscreenDialog: fullscreenDialog,
         maintainState: maintainState,
         barrierColor: barrierColor,
         barrierLabel: barrierLabel,
         barrierDismissible: barrierDismissible,
         opaque: opaque,
         allowSnapshotting: allowSnapshotting,
         transitionDuration: RhinePageTransitionsBuilder.forwardDuration,
         reverseTransitionDuration: RhinePageTransitionsBuilder.reverseDuration,
         pageBuilder: (
           BuildContext context,
           Animation<double> animation,
           Animation<double> secondaryAnimation,
         ) => builder(context),
         transitionsBuilder: rhinePageTransition,
       );
}

/// Bottom-sheet style route for compact portrait overlays.
class RhineSheetRoute<T> extends PageRouteBuilder<T> {
  RhineSheetRoute({
    required WidgetBuilder builder,
    RouteSettings? settings,
    Color? barrierColor,
    String? barrierLabel,
    bool barrierDismissible = true,
    this.sheetColor,
  }) : super(
         settings: settings,
         barrierColor: barrierColor,
         barrierLabel: barrierLabel,
         barrierDismissible: barrierDismissible,
         opaque: false,
         transitionDuration: RhinePageTransitionsBuilder.forwardDuration,
         reverseTransitionDuration: RhinePageTransitionsBuilder.reverseDuration,
         pageBuilder: (
           BuildContext context,
           Animation<double> animation,
           Animation<double> secondaryAnimation,
         ) => builder(context),
         transitionsBuilder: (
           BuildContext context,
           Animation<double> animation,
           Animation<double> secondaryAnimation,
           Widget child,
         ) {
           if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
             return child;
           }
           final Animation<double> curved = CurvedAnimation(
             parent: animation,
             curve: Curves.easeOutCubic,
             reverseCurve: Curves.easeInCubic,
           );
           return SlideTransition(
             position: Tween<Offset>(
               begin: const Offset(0.0, 0.08),
               end: Offset.zero,
             ).animate(curved),
             child: FadeTransition(opacity: curved, child: child),
           );
         },
       );

  /// Optional surface colour handed to the sheet content.
  final Color? sheetColor;
}