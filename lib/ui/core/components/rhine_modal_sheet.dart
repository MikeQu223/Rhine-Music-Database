import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../responsive/rhine_breakpoints.dart';
import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// How a modal is framed. Portrait phones get a bottom sheet; landscape and
/// tablets get a centred dialog card (§3.5).
enum RhineModalPresentation { sheet, dialog }

/// Presentation-agnostic modal surface. The shell owns the route, barrier and
/// back-button handling; this widget owns the card geometry and typography.
///
/// Input-method geometry policy:
///
/// * In the shell, [RhineModalLayer] already sits inside a scrolling-free
///   body that the [Scaffold] shrinks above the keyboard, so the layer clears
///   `viewInsets.bottom` before building this widget. The keyboard offset is
///   then applied exactly once, by the shell, and the sheet simply has to fit
///   the reduced constraints it is given.
/// * In a standalone Material route ([showRhineSheet]) nothing shrinks the
///   surface, so this widget applies the inset itself through [AnimatedPadding]
///   and subtracts it from the available height.
///
/// The height ceiling is therefore `min(layout viewport, incoming constraints)`
/// minus a small breathing gap: with a shell-cleared inset both terms describe
/// the same reduced body, and a standalone route is bounded by the keyboard
/// aware viewport. Either way the card never grows past the visible area and
/// never covers the top bar or the player bar.
class RhineModalSheet extends StatelessWidget {
  const RhineModalSheet({
    super.key,
    this.title,
    this.subtitle,
    required this.child,
    this.actions = const <Widget>[],
    this.presentation,
    this.showHandle = true,
  });

  final String? title;
  final String? subtitle;
  final Widget child;
  final List<Widget> actions;
  final RhineModalPresentation? presentation;
  final bool showHandle;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    final RhineLayout layout = context.rhineLayout;
    final RhineMetrics metrics = context.rhineMetrics;
    final RhineModalPresentation mode = presentation ??
        (layout.isPortrait && !layout.isTablet
            ? RhineModalPresentation.sheet
            : RhineModalPresentation.dialog);
    final bool isSheet = mode == RhineModalPresentation.sheet;
    final double maxWidth =
        isSheet ? RhineSizes.sheetMaxWidth : RhineSizes.dialogMaxWidth;
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double viewport = math.max(
          0,
          MediaQuery.sizeOf(context).height - keyboardInset,
        );
        // A bounded parent (shell body, dialog route, test harness) is already
        // the authoritative visible area; the layout viewport only matters when
        // the parent is unbounded.
        final double ceiling = constraints.hasBoundedHeight
            ? math.min(viewport, constraints.maxHeight)
            : viewport;
        final double maxHeight = math.max(0, ceiling - RhineSpacing.xxl);

        final Widget body = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (isSheet && showHandle)
              Padding(
                padding: const EdgeInsets.only(
                  top: RhineSpacing.md,
                  bottom: RhineSpacing.xs,
                ),
                child: Center(
                  child: Container(
                    width: RhineSizes.sheetHandleWidth,
                    height: RhineSizes.sheetHandleHeight,
                    decoration: BoxDecoration(
                      color: colors.ruleStrong,
                      borderRadius: RhineRadii.pill,
                    ),
                  ),
                ),
              ),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  metrics.pageInset,
                  isSheet ? RhineSpacing.md : metrics.pageInset,
                  metrics.pageInset,
                  metrics.pageInset,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (title != null) ...<Widget>[
                      Text(title!, style: type.title.copyWith(color: colors.ink)),
                      const SizedBox(height: RhineSpacing.xs),
                    ],
                    if (subtitle != null) ...<Widget>[
                      Text(
                        subtitle!,
                        style: type.micro.copyWith(color: colors.inkTertiary),
                      ),
                      const SizedBox(height: RhineSpacing.lg),
                    ],
                    child,
                    if (actions.isNotEmpty) ...<Widget>[
                      const SizedBox(height: RhineSpacing.xxl),
                      Wrap(
                        spacing: RhineSpacing.md,
                        runSpacing: RhineSpacing.md,
                        alignment: WrapAlignment.end,
                        children: actions,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        );

        final Widget surface = Material(
          color: colors.surfaceRaised,
          clipBehavior: Clip.antiAlias,
          borderRadius: isSheet
              ? const BorderRadius.vertical(top: RhineRadii.sheetRadius)
              : const BorderRadius.all(RhineRadii.cardRadius),
          child: SafeArea(
            top: false,
            bottom: isSheet,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
              child: body,
            ),
          ),
        );

        return Semantics(
          container: true,
          namesRoute: title != null,
          label: title,
          child: AnimatedPadding(
            padding: EdgeInsets.only(bottom: keyboardInset),
            duration: context.rhineDuration(context.rhineMotion.fast),
            curve: Curves.easeOutCubic,
            child: surface,
          ),
        );
      },
    );
  }
}

/// Shows a bottom sheet whose surface, barrier and back handling match
/// [RhineModalSheet]. Use this for portrait-phone modals instead of hand-rolling
/// [showModalBottomSheet].
Future<T?> showRhineSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  String? title,
  String? subtitle,
  List<Widget> actions = const <Widget>[],
}) {
  final RhineColors colors = context.rhineColors;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: false,
    backgroundColor: Colors.transparent,
    barrierColor: colors.scrim.withValues(alpha: 0.52),
    builder: (BuildContext sheetContext) {
      return RhineModalSheet(
        title: title,
        subtitle: subtitle,
        presentation: RhineModalPresentation.sheet,
        actions: actions,
        child: builder(sheetContext),
      );
    },
  );
}
