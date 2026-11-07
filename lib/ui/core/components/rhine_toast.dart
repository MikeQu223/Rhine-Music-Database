import 'dart:async';

import 'package:flutter/material.dart';

import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// Visual toast card. Use [showRhineToast] to insert it above the shell.
class RhineToast extends StatelessWidget {
  const RhineToast({
    super.key,
    required this.message,
    this.icon = Icons.check_circle_outline_rounded,
  });

  final String message;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    return Semantics(
      liveRegion: true,
      container: true,
      label: message,
      child: ExcludeSemantics(
        child: Material(
          color: colors.ink,
          borderRadius: RhineRadii.card,
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: RhineSpacing.xxl,
              vertical: RhineSpacing.xl,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(icon, size: RhineSizes.icon, color: colors.canvas),
                const SizedBox(width: RhineSpacing.md),
                Flexible(
                  child: Text(
                    message,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: type.body.copyWith(color: colors.canvas),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows a transient toast at the bottom of the root overlay.
void showRhineToast(
  BuildContext context,
  String message, {
  Duration duration = const Duration(milliseconds: 2400),
  IconData icon = Icons.check_circle_outline_rounded,
}) {
  final OverlayState overlay = Overlay.of(context, rootOverlay: true);
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (BuildContext overlayContext) {
      return _RhineToastHost(
        message: message,
        icon: icon,
        duration: duration,
        onDismissed: () {
          if (entry.mounted) {
            entry.remove();
          }
        },
      );
    },
  );
  overlay.insert(entry);
}

class _RhineToastHost extends StatefulWidget {
  const _RhineToastHost({
    required this.message,
    required this.icon,
    required this.duration,
    required this.onDismissed,
  });

  final String message;
  final IconData icon;
  final Duration duration;
  final VoidCallback onDismissed;

  @override
  State<_RhineToastHost> createState() => _RhineToastHostState();
}

class _RhineToastHostState extends State<_RhineToastHost> with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curved;
  Timer? _timer;
  bool _started = false;
  bool _dismissing = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      reverseDuration: const Duration(milliseconds: 140),
    );
    _curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) {
      return;
    }
    _started = true;
    final bool reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduceMotion) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
    _timer = Timer(widget.duration, _dismiss);
  }

  Future<void> _dismiss() async {
    if (_dismissing) {
      return;
    }
    _dismissing = true;
    _timer?.cancel();
    final bool reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (!reduceMotion) {
      await _controller.reverse();
    }
    if (mounted) {
      widget.onDismissed();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(RhineSpacing.xxl),
              child: FadeTransition(
                opacity: _curved,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.12),
                    end: Offset.zero,
                  ).animate(_curved),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: RhineSizes.toastMaxWidth),
                    child: RhineToast(message: widget.message, icon: widget.icon),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
