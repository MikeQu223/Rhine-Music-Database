import 'package:flutter/material.dart';

import '../responsive/rhine_breakpoints.dart';
import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';

/// One library row: number, title, artist/album, duration and selection.
///
/// The row is at least [RhineMetrics.listRowHeight] tall and is allowed to grow
/// with the accessibility text scale rather than clipping its labels.
class RhineListRow extends StatelessWidget {
  const RhineListRow({
    super.key,
    required this.number,
    required this.title,
    required this.artist,
    this.album = '',
    this.duration = '',
    this.selected = false,
    this.onTap,
    this.trailing,
  });

  final int number;
  final String title;
  final String artist;
  final String album;
  final String duration;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    final RhineMetrics metrics = context.rhineMetrics;
    final String numberLabel = number.toString().padLeft(2, '0');
    final String secondary = album.isEmpty ? artist : artist + '  ·  ' + album;

    return Semantics(
      button: onTap != null,
      enabled: onTap != null,
      selected: selected,
      onTap: onTap,
      excludeSemantics: true,
      label: numberLabel + ', ' + title + ', ' + artist + (album.isEmpty ? '' : ', ' + album),
      child: Material(
        color: selected ? colors.accentSoft : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: metrics.listRowHeight),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: RhineSpacing.md, vertical: RhineSpacing.sm),
              child: Row(
                children: <Widget>[
                  Container(
                    width: RhineBorders.strong,
                    height: RhineSizes.listSelectionBar,
                    color: selected ? colors.accent : Colors.transparent,
                  ),
                  const SizedBox(width: RhineSpacing.lg),
                  SizedBox(
                    width: RhineSizes.listNumberColumn,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        numberLabel,
                        maxLines: 1,
                        style: type.rowNumber.copyWith(color: selected ? colors.accent : colors.inkTertiary),
                      ),
                    ),
                  ),
                  const SizedBox(width: RhineSpacing.sm),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.bodyStrong.copyWith(color: colors.ink),
                        ),
                        if (secondary.isNotEmpty)
                          Text(
                            secondary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.subtitle.copyWith(color: colors.inkSecondary),
                          ),
                      ],
                    ),
                  ),
                  if (duration.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: RhineSpacing.md),
                      child: Text(
                        duration,
                        maxLines: 1,
                        style: type.micro.copyWith(color: colors.inkTertiary),
                      ),
                    ),
                  if (trailing != null) ...<Widget>[
                    const SizedBox(width: RhineSpacing.xs),
                    trailing!,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
