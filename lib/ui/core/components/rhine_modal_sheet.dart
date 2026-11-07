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
    final double maxWidth = isSheet ? RhineSizes.sheetMaxWidth : RhineSizes.dialogMaxWidth;
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final double availableHeight = math.max(
      0,
      MediaQuery.sizeOf(context).height - keyboardInset,
    );
    final double maxHeight = math.max(0, availableHeight - RhineSpacing.xxl);

    final Widget body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (isSheet && showHandle)
          Padding(
            padding: const EdgeInsets.only(top: RhineSpacing.md, bottom: RhineSpacing.xs),
            child: Center(
              child: Container(
                width: 36,
                height: 4,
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
                  Text(subtitle!, style: type.micro.copyWith(color: colors.inkTertiary)),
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
      label: title,
      child: AnimatedPadding(
        padding: EdgeInsets.only(bottom: keyboardInset),
        duration: context.rhineDuration(context.rhineMotion.fast),
        curve: Curves.easeOutCubic,
        child: surface,
      ),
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
