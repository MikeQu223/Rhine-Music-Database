import 'package:flutter/material.dart';

import '../core/components/rhine_modal_sheet.dart';
import '../core/responsive/rhine_responsive.dart';
import '../core/tokens/rhine_tokens.dart';
import 'rhine_shell_controller.dart';

/// Renders the top entry of [RhineShellController]'s modal stack above the
/// shell. The stack itself lives in the controller, so rotation never closes a
/// sheet and the system back button always pops exactly one entry.
class RhineModalLayer extends StatelessWidget {
  const RhineModalLayer({super.key, required this.controller});

  final RhineShellController controller;

  @override
  Widget build(BuildContext context) {
    final RhineModalEntry? entry = controller.topModal;
    final RhineMotion motion = context.rhineMotion;
    final RhineLayout layout = context.rhineLayout;
    final bool isSheet = entry == null
        ? layout.isPortrait && !layout.isTablet
        : entry.presentation == RhineModalPresentation.sheet ||
            (entry.presentation == null && layout.isPortrait && !layout.isTablet);

    return AnimatedSwitcher(
      duration: context.rhineDuration(motion.overlay),
      reverseDuration: context.rhineDuration(motion.fast),
      switchInCurve: motion.emphasizedCurve,
      switchOutCurve: motion.exitCurve,
      layoutBuilder: (Widget? currentChild, List<Widget> previousChildren) {
        return Stack(
          alignment: Alignment.center,
          children: <Widget>[
            ...previousChildren,
            if (currentChild != null) currentChild,
          ],
        );
      },
      transitionBuilder: (Widget child, Animation<double> animation) {
        final Animation<double> curved = CurvedAnimation(
          parent: animation,
          curve: motion.emphasizedCurve,
          reverseCurve: motion.exitCurve,
        );
        final Animation<Offset> slide = Tween<Offset>(
          begin: Offset(0, isSheet ? 0.06 : 0.02),
          end: Offset.zero,
        ).animate(curved);
        final Animation<double> scale = Tween<double>(begin: 0.985, end: 1).animate(curved);
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: slide,
            child: ScaleTransition(scale: scale, child: child),
          ),
        );
      },
      child: entry == null
          ? const SizedBox.shrink(key: ValueKey<String>('rhine-modal-closed'))
          : _RhineModalContent(
              key: ValueKey<String>(entry.id),
              entry: entry,
              controller: controller,
              isSheet: isSheet,
            ),
    );
  }
}

class _RhineModalContent extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: ModalBarrier(
            dismissible: entry.dismissible,
            onDismiss: entry.dismissible
                ? () {
                    controller.closeTopModal();
                  }
                : null,
            color: colors.scrim.withValues(alpha: 0.52),
            semanticsLabel: '关闭弹层',
          ),
        ),
        Positioned.fill(
          child: SafeArea(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                // The shell Scaffold already shrinks its body above the IME.
                // Clearing the bottom inset here avoids applying the keyboard
                // offset a second time inside RhineModalSheet.
                final MediaQueryData media = MediaQuery.of(context);
                return MediaQuery(
                  data: media.copyWith(
                    viewInsets: media.viewInsets.copyWith(bottom: 0),
                  ),
                  child: Align(
                    alignment: isSheet ? Alignment.bottomCenter : Alignment.center,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: constraints.maxHeight),
                      child: RhineModalSheet(
                        title: entry.title,
                        subtitle: entry.subtitle,
                        presentation: isSheet ? RhineModalPresentation.sheet : RhineModalPresentation.dialog,
                        actions: entry.actions,
                        child: entry.builder(context),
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
