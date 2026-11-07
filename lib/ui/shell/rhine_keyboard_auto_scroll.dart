import 'package:flutter/material.dart';

/// Keeps a scrollable usable while the software keyboard (IME) is open.
///
/// When the keyboard grows, the focused field is revealed with
/// [Scrollable.ensureVisible], which walks every enclosing scrollable, so
/// nested lists do not need to know about this widget. When nothing is focused
/// (or the focused widget is not inside a scrollable) the attached
/// [ScrollController] is advanced to its end instead, which keeps freshly
/// inserted result rows reachable.
///
/// The widget is deliberately unaware of shell geometry: the shell Scaffold
/// already shrinks its body by [MediaQuery.viewInsets], so revealing the field
/// only has to move it inside the new viewport. Closing the keyboard never
/// scrolls back, so the reader keeps the position they were looking at.
///
/// The scroll offset survives rotation because the caller owns the
/// [ScrollController] (the shell keeps one per section in
/// RhineShellController).
class RhineKeyboardAutoScroll extends StatefulWidget {
  const RhineKeyboardAutoScroll({
    super.key,
    required this.controller,
    required this.child,
    this.duration = const Duration(milliseconds: 220),
  });

  /// Controller of the scrollable that should react to the keyboard.
  final ScrollController controller;

  /// The scrollable subtree, usually a ListView bound to [controller].
  final Widget child;

  /// Reveal animation duration. Collapsed to zero when animations are disabled.
  final Duration duration;

  @override
  State<RhineKeyboardAutoScroll> createState() => _RhineKeyboardAutoScrollState();
}

class _RhineKeyboardAutoScrollState extends State<RhineKeyboardAutoScroll> {
  /// Insets below this delta are treated as noise: the IME reports a new
  /// bottom inset on every frame of its own entrance animation.
  static const double _insetDelta = 8.0;

  /// Fraction of the viewport where the focused field is parked.
  static const double _revealAlignment = 0.55;

  double _lastInset = 0.0;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _handleInsets();
  }

  @override
  void didUpdateWidget(covariant RhineKeyboardAutoScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _lastInset = 0.0;
      _scheduled = false;
    }
  }

  void _handleInsets() {
    final double inset = MediaQuery.viewInsetsOf(context).bottom;
    final bool grown = inset > _lastInset + _insetDelta;
    _lastInset = inset;
    if (!grown) {
      return;
    }
    _scheduleReveal();
  }

  void _scheduleReveal() {
    if (_scheduled) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      _scheduled = false;
      if (!mounted) {
        return;
      }
      _reveal();
    });
  }

  void _reveal() {
    final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
    if (focused != null && focused.mounted && Scrollable.maybeOf(focused) != null) {
      Scrollable.ensureVisible(
        focused,
        alignment: _revealAlignment,
        duration: _duration,
        curve: Curves.easeOutCubic,
      );
      return;
    }
    _scrollToEnd();
  }

  Duration get _duration {
    final bool reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return reduceMotion ? Duration.zero : widget.duration;
  }

  void _scrollToEnd() {
    final ScrollController controller = widget.controller;
    if (!controller.hasClients) {
      return;
    }
    final ScrollPosition position = controller.position;
    if (!position.hasPixels || !position.hasContentDimensions) {
      return;
    }
    if (position.maxScrollExtent <= position.pixels) {
      return;
    }
    if (_duration == Duration.zero) {
      controller.jumpTo(position.maxScrollExtent);
      return;
    }
    controller.animateTo(
      position.maxScrollExtent,
      duration: _duration,
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
