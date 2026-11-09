import 'package:flutter/material.dart';

import '../responsive/rhine_breakpoints.dart';
import '../tokens/rhine_spacing.dart';
import '../tokens/rhine_tokens.dart';
import 'rhine_icon_button.dart';
import 'rhine_progress.dart';

/// Bottom playback bar. Portrait phones get the compact layout; landscape
/// phones and tablets add the large cover and elapsed/total labels. Previous,
/// play/pause and next are present in every layout, and [onSeek] upgrades the
/// progress line into an accessible seek slider.
class RhinePlayerBar extends StatelessWidget {
  const RhinePlayerBar({
    super.key,
    required this.title,
    required this.artist,
    this.isPlaying = false,
    this.progress,
    this.positionLabel = '',
    this.durationLabel = '',
    this.onPlayPause,
    this.onNext,
    this.onPrevious,
    this.onSeek,
    this.seekEnabled = true,
    this.expanded,
  });

  final String title;
  final String artist;
  final bool isPlaying;
  final double? progress;
  final String positionLabel;
  final String durationLabel;
  final VoidCallback? onPlayPause;
  final VoidCallback? onNext;
  final VoidCallback? onPrevious;
  final ValueChanged<double>? onSeek;
  final bool seekEnabled;
  final bool? expanded;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    final RhineLayout layout = context.rhineLayout;
    final RhineMetrics metrics = context.rhineMetrics;
    final bool full = expanded ?? (layout.isTablet || layout.isLandscape);

    return Material(
      color: colors.playerBar,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: colors.rule, width: RhineBorders.hairline)),
        ),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: metrics.playerBarHeight),
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.3,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: RhineSpacing.md),
                    child: RhineProgress(
                      value: progress,
                      color: colors.ink,
                      trackColor: colors.rule,
                      semanticLabel: '播放进度',
                      onSeek: onSeek,
                      seekEnabled: seekEnabled,
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: metrics.pageInset,
                      vertical: full ? RhineSpacing.md : RhineSpacing.sm,
                    ),
                    child: Row(
                      children: <Widget>[
                        _Cover(
                          size: full
                              ? RhineSizes.coverLarge
                              : RhineSizes.coverCompact,
                          colors: colors,
                        ),
                        const SizedBox(width: RhineSpacing.md),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: type.bodyStrong.copyWith(color: colors.playerBarInk),
                              ),
                              Text(
                                artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: type.micro.copyWith(color: colors.inkSecondary),
                              ),
                              if (full && (positionLabel.isNotEmpty || durationLabel.isNotEmpty))
                                Text(
                                  positionLabel + (durationLabel.isEmpty ? '' : ' / ' + durationLabel),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: type.micro.copyWith(color: colors.inkTertiary),
                                ),
                            ],
                          ),
                        ),
                        if (onPrevious != null)
                          RhineIconButton(
                            icon: Icons.skip_previous_rounded,
                            semanticLabel: '上一首',
                            onPressed: onPrevious,
                          ),
                        RhineIconButton(
                          icon: isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                          semanticLabel: isPlaying ? '暂停' : '播放',
                          onPressed: onPlayPause,
                          iconSize: RhineSizes.iconLarge,
                        ),
                        if (onNext != null)
                          RhineIconButton(
                            icon: Icons.skip_next_rounded,
                            semanticLabel: '下一首',
                            onPressed: onNext,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.size, required this.colors});

  final double size;
  final RhineColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colors.surfaceSunken,
        borderRadius: RhineRadii.card,
        border: Border.all(color: colors.rule, width: RhineBorders.hairline),
      ),
      child: Icon(Icons.music_note_rounded, size: RhineSizes.icon, color: colors.inkTertiary),
    );
  }
}
