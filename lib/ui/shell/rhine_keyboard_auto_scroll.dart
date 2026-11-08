import 'package:flutter/material.dart';

import 'rhine_shell.dart';

/// Keeps a scrollable usable while the software keyboard (IME) is open.
///
/// When the keyboard grows, the focused field is revealed with
/// [Scrollable.ensureVisible], which walks every enclosing scrollable, so
/// nested lists do not need to know about this widget. When nothing is focused
/// (or the focused widget is not inside a scrollable) the attached
/// [ScrollController] is advanced to its end instead, which keeps freshly
/// inserted result rows reachable.
///
/// A focused [EditableText] is left alone: the framework already runs its own
/// post-frame caret reveal on view-metric changes, and scrolling a second time
/// would fight it.
///
/// Inside a [RhineShell] the inset is read from [RhineShellScope.layout],
/// because [Scaffold] strips the bottom inset from the [MediaQuery] its body
/// sees. Outside a shell the widget falls back to
/// [MediaQuery.viewInsetsOf]. Either way the shell or the Scaffold already
/// shrinks the viewport, so revealing the field only has to move it inside the
/// new viewport. Closing the keyboard never scrolls back, so the reader keeps
/// the position they were looking at.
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
    this.scrollToEndWhenUnfocused = true,
  });

  /// Controller of the scrollable that should react to the keyboard.
  final ScrollController controller;

  /// The scrollable subtree, usually a ListView bound to [controller].
  final Widget child;

  /// Reveal animation duration. Collapsed to zero when animations are disabled.
  final Duration duration;

  /// Whether an inset change without a focused scrollable should advance the
  /// attached controller to its end. A shell that mounts one of these per pane
  /// disables the fallback: the focused pane reveals its field, while the other
  /// panes must not jump to the end just because the IME opened.
  final bool scrollToEndWhenUnfocused;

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
  double _stableInset = 0.0;
  bool _armed = true;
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
      // Re-sync instead of zeroing: an already open keyboard must not look
      // like a fresh growth on the next dependency change. The armed flag
      // starts a new episode for the new controller.
      _lastInset = _inset();
      _stableInset = _lastInset;
      _armed = true;
    }
  }

  /// Bottom inset as seen by the shell, falling back to the ambient query.
  ///
  /// A [Scaffold] removes the bottom view inset from the [MediaQuery] it hands
  /// to its body (`resizeToAvoidBottomInset` does the resizing instead), so
  /// reading [MediaQuery.viewInsetsOf] here would always report zero inside a
  /// [RhineShell]. The shell resolves the inset above its Scaffold and exposes
  /// it through the scope.
  double _inset() {
    final RhineShellScope? scope = RhineShellScope.maybeOf(context);
    if (scope != null) {
      return scope.layout.keyboardInset;
    }
    return MediaQuery.viewInsetsOf(context).bottom;
  }

  void _handleInsets() {
    final double inset = _inset();
    final bool settled = (inset - _lastInset).abs() < 0.5;
    _lastInset = inset;
    if (settled) {
      // The IME has come to rest (open or closed): remember this as the
      // baseline and allow the next growth to trigger one reveal.
      _stableInset = inset;
      _armed = true;
      return;
    }
    if (inset + _insetDelta < _stableInset) {
      // The keyboard collapsed in one step (no intermediate frames). Re-arm
      // here, otherwise the next opening would never be allowed to scroll.
      _stableInset = inset;
      _armed = true;
      return;
    }
    if (!_armed || inset - _stableInset <= _insetDelta) {
      return;
    }
    // The IME animates in many small steps; revealing once per entrance keeps
    // the scroll from restarting on every frame of that animation.
    _armed = false;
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
    if (focused != null &&
        focused.mounted &&
        focused.findAncestorWidgetOfExactType<EditableText>() != null) {
      // The framework's own caret reveal already owns this case.
      return;
    }
    final ScrollableState? scrollable =
        focused == null || !focused.mounted ? null : Scrollable.maybeOf(focused);
    if (scrollable != null && scrollable.position.haveDimensions) {
      Scrollable.ensureVisible(
        focused!,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: _duration,
        curve: Curves.easeOutCubic,
      );
      return;
    }
    if (widget.scrollToEndWhenUnfocused) {
      _scrollToEnd();
    }
  }

  Duration get _duration {
    final bool reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return reduceMotion ? Duration.zero : widget.duration;
  }

  void _scrollToEnd() {
    final ScrollController controller = widget.controller;
    if (controller.positions.length != 1) {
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
