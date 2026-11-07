import 'package:flutter/material.dart';

import '../responsive/rhine_breakpoints.dart';
import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// Identity header: RHINE LAB wordmark, library name, collection count and
/// optional trailing actions.
///
/// Height is a minimum, not a fixed box: at 200 percent text scale the header
/// grows instead of overflowing, while the compact phone height is preserved
/// at normal scale.
class RhineTopBar extends StatelessWidget {
  const RhineTopBar({
    super.key,
    required this.libraryName,
    required this.totalLabel,
    this.trailing,
    this.showBrand = true,
    this.semanticLabel,
  });

  final String libraryName;
  final String totalLabel;
  final Widget? trailing;
  final bool showBrand;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    final RhineMetrics metrics = context.rhineMetrics;
    final RhineLayout layout = context.rhineLayout;

    final Widget brand = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: layout.isCompact
            ? RhineSizes.brandBlockCompact
            : RhineSizes.brandBlock,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'RHINE LAB',
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: type.brand.copyWith(color: colors.ink),
          ),
          Text(
            'MUSIC DATABASE',
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: type.brandMeta.copyWith(color: colors.inkSecondary),
          ),
        ],
      ),
    );

    final Widget identity = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          libraryName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: type.title.copyWith(color: colors.ink),
        ),
        Text(
          totalLabel,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: type.micro.copyWith(color: colors.inkTertiary),
        ),
      ],
    );

    final Widget content = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        if (showBrand) ...<Widget>[
          brand,
          SizedBox(width: layout.isCompact ? RhineSpacing.lg : RhineSpacing.xxl),
          Container(
            width: RhineBorders.hairline,
            height: layout.isCompact
                ? RhineSizes.topBarRuleCompact
                : RhineSizes.topBarRule,
            color: colors.rule,
          ),
          SizedBox(width: layout.isCompact ? RhineSpacing.lg : RhineSpacing.xxl),
        ],
        Flexible(child: identity),
        if (trailing != null) ...<Widget>[
          SizedBox(width: RhineSpacing.sm),
          trailing!,
        ],
      ],
    );

    return Semantics(
      container: true,
      header: true,
      label: semanticLabel ?? ('RHINE LAB MUSIC DATABASE, ' + libraryName + ', ' + totalLabel),
      child: ExcludeSemantics(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: metrics.topBarHeight),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: metrics.pageInset,
              vertical: RhineSpacing.xs,
            ),
            child: Align(alignment: Alignment.centerLeft, child: content),
          ),
        ),
      ),
    );
  }
}
