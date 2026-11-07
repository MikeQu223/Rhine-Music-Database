import 'package:flutter/material.dart';

/// Scrolls its attached [ScrollController] to the end when the software
/// keyboard becomes visible, so search results stay visible above the IME.
///
/// The shell itself never guesses where results live; wrap the result list and
/// pass the same controller used by the [ListView].
class RhineKeyboardAutoScroll extends StatefulWidget {
  const RhineKeyboardAutoScroll({
    super.key,
    required this.controller,
    required this.child,
    this.duration = const Duration(milliseconds: 220),
  });

  final ScrollController controller;
  final Widget child;
  final Duration duration;

  @override
  State<RhineKeyboardAutoScroll> createState() => _RhineKeyboardAutoScrollState();
}

class _RhineKeyboardAutoScrollState extends State<RhineKeyboardAutoScroll> {
  bool _wasVisible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool visible = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (visible && !_wasVisible) {
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        if (!mounted) {
          return;
        }
        final ScrollController controller = widget.controller;
        if (!controller.hasClients) {
          return;
        }
        final ScrollPosition position = controller.position;
        final double target = position.maxScrollExtent;
        if (target <= position.pixels) {
          return;
        }
        final bool reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
        if (reduceMotion || widget.duration == Duration.zero) {
          controller.jumpTo(target);
        } else {
          controller.animateTo(target, duration: widget.duration, curve: Curves.easeOutCubic);
        }
      });
    }
    _wasVisible = visible;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
