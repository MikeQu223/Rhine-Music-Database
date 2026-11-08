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
///   Escape handler mirrors that policy so desktop and web behave the same).
///   Escape is handled as a raw key event on the focus chain above the sheet
///   instead of through a [ShortcutActivator]: a focused text field registers
///   its own `DismissIntent` action, and intent resolution starts at the
///   primary focus, so a [Shortcuts] mapping here would be swallowed by the
///   field (on every platform, not just macOS).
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

    // The layer listens to the controller itself: the shell happens to wrap its
    // frame in an AnimatedBuilder too, but a host that mounts the layer
    // directly (tests, dialogs pushed on top of another route) still has to see
    // stack changes.
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? child) {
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
              // This layer stays host-agnostic: it does not read, clear or
              // apply the IME inset. The host owns that decision because it
              // also owns the Scaffold (and therefore
              // resizeToAvoidBottomInset): RhineShell shrinks its body and
              // clears the bottom inset before mounting the layer, a standalone
              // showRhineSheet route keeps the raw inset and RhineModalSheet
              // pads once inside it.
              : KeyedSubtree(
                  key: ValueKey<String>(entry.id),
                  child: _RhineModalContent(
                    entry: entry,
                    controller: controller,
                    isSheet: isSheet,
                  ),
                ),
        );
      },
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
  final FocusScopeNode _scopeNode = FocusScopeNode(debugLabel: 'RhineModalScope');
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
    // A stacked modal disposes its outgoing content while the next entry is
    // already open. Restoring then would pull focus out of the sheet the user
    // is looking at, through the barrier, back to the page below.
    if (restore != null && widget.controller.modals.isEmpty) {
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

  /// Escape handling that survives a focused text field.
  ///
  /// [Shortcuts] would not: intent resolution starts at the primary focus, and
  /// [EditableText] registers an always-enabled `DismissIntent` action of its
  /// own (to hide the selection toolbar), so the field would consume Escape
  /// before this layer saw it. Key events bubble up the focus chain instead,
  /// and this node sits above the sheet.
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    _dismissByBack();
    return KeyEventResult.handled;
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
                        child: Focus(
                          autofocus: true,
                          skipTraversal: true,
                          includeSemantics: false,
                          onKeyEvent: _handleKeyEvent,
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
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
