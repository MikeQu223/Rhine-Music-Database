import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/components/rhine_modal_sheet.dart';
import '../core/responsive/rhine_responsive.dart';
import '../core/tokens/rhine_tokens.dart';
import 'rhine_shell_controller.dart';

/// Renders the modal stack owned by [RhineShellController].
///
/// The layer is deliberately mounted outside the shell's safe area so the
/// barrier covers the status bar and gesture area, while the sheet itself
/// applies its own bottom inset. Only the topmost entry is interactive; the
/// previous entries stay on screen for the length of the cross-fade, so their
/// transitions are kept from the moment they were inserted.
///
/// Contracts:
/// * Barrier taps dismiss only when [RhineModalEntry.dismissible] is true.
/// * System back and the Escape key follow [RhineModalEntry.dismissibleByBack]
///   (the shell's PopScope delegates to [RhineShellController.handleBack]; the
///   Escape shortcut mirrors that policy so desktop and web behave the same).
///   Caveat: on macOS a focused text field installs Flutter's own Escape
///   shortcut, which stops the event before it reaches this layer.
/// * Focus is trapped inside the modal while it is open and restored to the
///   previously focused node after it closes.
class RhineModalLayer extends StatelessWidget {
  const RhineModalLayer({super.key, required this.controller});

  final RhineShellController controller;

  /// Barrier tint on top of [RhineColors.scrim].
  static const double _barrierOpacity = 0.52;

  @override
  Widget build(BuildContext context) {
    final RhineLayout layout = context.rhineLayout;
    final RhineMotion motion = context.rhineMotion;
    final RhineModalEntry? entry = controller.topModal;
    final bool isSheet = entry == null
        ? _sheetForLayout(layout)
        : _sheetFor(entry.presentation, layout);

    return AnimatedSwitcher(
      duration: context.rhineDuration(motion.overlay),
      reverseDuration: context.rhineDuration(motion.fast),
      switchInCurve: motion.emphasizedCurve,
      switchOutCurve: motion.exitCurve,
      layoutBuilder: (Widget? currentChild, List<Widget> previousChildren) {
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            ...previousChildren,
            if (currentChild != null) currentChild,
          ],
        );
      },
      transitionBuilder: (Widget child, Animation<double> animation) {
        final CurvedAnimation curved = CurvedAnimation(
          parent: animation,
          curve: motion.emphasizedCurve,
          reverseCurve: motion.exitCurve,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: Offset(0, isSheet ? 0.06 : 0.02),
              end: Offset.zero,
            ).animate(curved),
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.985, end: 1).animate(curved),
              child: child,
            ),
          ),
        );
      },
      child: entry == null
          ? const SizedBox.shrink(key: ValueKey<String>('rhine-modal-closed'))
          // The shell Scaffold already shrinks its body above the IME, so the
          // bottom inset is cleared before the sheet is built: otherwise
          // RhineModalSheet would lift itself a second time and leave a gap
          // the height of the keyboard. A standalone showRhineSheet route is
          // mounted outside this layer, still sees the raw inset and pads once.
          : KeyedSubtree(
              key: ValueKey<String>(entry.id),
              child: MediaQuery.removeViewInsets(
                context: context,
                removeBottom: true,
                child: _RhineModalContent(
                  entry: entry,
                  controller: controller,
                  isSheet: isSheet,
                ),
              ),
            ),
    );
  }

  static bool _sheetForLayout(RhineLayout layout) =>
      layout.isPortrait && !layout.isTablet;

  static bool _sheetFor(RhineModalPresentation? presentation, RhineLayout layout) {
    if (presentation != null) {
      return presentation == RhineModalPresentation.sheet;
    }
    return _sheetForLayout(layout);
  }
}

class _RhineModalContent extends StatefulWidget {
  const _RhineModalContent({
    super.key,
    required this.entry,
    required this.controller,
    required this.isSheet,
  });

  final RhineModalEntry entry;
  final RhineShellController controller;
  final bool isSheet;

  @override
  State<_RhineModalContent> createState() => _RhineModalContentState();
}

class _RhineModalContentState extends State<_RhineModalContent> {
  final FocusNode _scopeNode = FocusNode(debugLabel: 'RhineModalScope');
  FocusNode? _restoreFocus;

  @override
  void initState() {
    super.initState();
    _restoreFocus = FocusManager.instance.primaryFocus;
  }

  @override
  void dispose() {
    _scopeNode.dispose();
    final FocusNode? restore = _restoreFocus;
    _restoreFocus = null;
    if (restore != null) {
      // The surrounding route may still be tearing down, so hand focus back on
      // the next frame and only when the node is still attached.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (restore.context == null || !restore.canRequestFocus) {
          return;
        }
        restore.requestFocus();
      });
    }
    super.dispose();
  }

  bool get _dismissibleByBack => widget.entry.dismissibleByBack;

  void _dismissByBack() {
    if (!_dismissibleByBack) {
      return;
    }
    widget.controller.closeTopModal();
  }

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineModalEntry entry = widget.entry;
    final bool isSheet = widget.isSheet;
    final bool dismissible = entry.dismissible;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(
          child: ModalBarrier(
            dismissible: dismissible,
            onDismiss: dismissible ? widget.controller.closeTopModal : null,
            semanticsLabel: '关闭弹层',
            barrierSemanticsDismissible: dismissible,
            color: colors.scrim.withValues(
              alpha: RhineModalLayer._barrierOpacity,
            ),
          ),
        ),
        Positioned.fill(
          child: SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                return Align(
                  alignment: isSheet ? Alignment.bottomCenter : Alignment.center,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: constraints.maxHeight),
                    child: FocusTraversalGroup(
                      child: FocusScope(
                        node: _scopeNode,
                        child: Shortcuts(
                          shortcuts: const <ShortcutActivator, Intent>{
                            SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
                          },
                          child: Actions(
                            actions: <Type, Action<Intent>>{
                              DismissIntent: CallbackAction<DismissIntent>(
                                onInvoke: (DismissIntent intent) {
                                  _dismissByBack();
                                  return null;
                                },
                              ),
                            },
                            child: Focus(
                              autofocus: true,
                              skipTraversal: true,
                              includeSemantics: false,
                              child: Semantics(
                                scopesRoute: true,
                                namesRoute: entry.title != null,
                                explicitChildNodes: true,
                                label: entry.title,
                                child: RhineModalSheet(
                                  title: entry.title,
                                  subtitle: entry.subtitle,
                                  presentation: isSheet
                                      ? RhineModalPresentation.sheet
                                      : RhineModalPresentation.dialog,
                                  actions: entry.actions,
                                  child: Builder(
                                    builder: (BuildContext contentContext) =>
                                        entry.builder(contentContext),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
