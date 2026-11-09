/// 四区外壳：发现 / 搜索 / 我的音乐 / 设置，外加账号入口与真实播放条。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../domain/domain.dart';
import '../features/accounts/presentation/accounts_screen.dart';
import '../features/discover/discover_page.dart';
import '../features/library/presentation/library_screen.dart';
import '../features/search/presentation/search_screen.dart';
import '../features/settings/widgets/settings_page.dart';
import '../ui/core/components/rhine_nav_bar.dart';
import '../ui/core/components/rhine_player_bar.dart';
import '../ui/core/components/rhine_status_views.dart';
import '../ui/shell/rhine_shell.dart';
import '../ui/shell/rhine_shell_controller.dart';
import 'app_boot_gate.dart';
import 'app_composition.dart';
import 'app_siren_page.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.composition});

  final AppComposition composition;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final RhineShellController _controller = RhineShellController();

  AppComposition get composition => widget.composition;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        composition,
        composition.effects.replayToken,
        composition.effects.startupAnimation,
      ]),
      builder: (BuildContext context, _) {
        if (composition.bootPhase == BootPhase.idle ||
            composition.bootPhase == BootPhase.loading) {
          return const Scaffold(body: Center(child: RhineLoadingState(label: '正在准备音乐库')));
        }
        if (composition.bootPhase == BootPhase.failed) {
          final Object? error = composition.bootError;
          final bool retryable = error is MusicFailure ? error.retryable : true;
          return Scaffold(
            body: Center(
              child: RhineErrorState(
                title: '启动失败',
                message: error?.toString() ?? '桥接运行时未能启动',
                onRetry: retryable ? () => unawaited(composition.retryBoot()) : null,
              ),
            ),
          );
        }
        return AppBootGate(
          enabled: composition.effects.startupAnimation.value,
          replayToken: composition.effects.replayToken.value,
          reducedMotion: composition.effects.reducedMotion.value,
          child: _buildShell(context),
        );
      },
    );
  }

  Widget _buildShell(BuildContext context) {
    final List<RhineDestination> sections = const <RhineDestination>[
      RhineDestination(label: '发现', shortLabel: '发现', icon: Icons.explore_outlined),
      RhineDestination(label: '搜索', shortLabel: '搜索', icon: Icons.search),
      RhineDestination(
        label: '我的音乐',
        shortLabel: '我的',
        icon: Icons.library_music_outlined,
      ),
      RhineDestination(label: '设置', shortLabel: '设置', icon: Icons.settings_outlined),
    ];
    return RhineShell(
      key: const ValueKey<String>('app.shell'),
      controller: _controller,
      sections: sections,
      libraryName: 'RHINE ARCHIVE',
      totalLabel: _totalLabel(),
      topBarTrailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          IconButton(
            key: const ValueKey<String>('shell.siren'),
            tooltip: '塞壬收藏',
            icon: const Icon(Icons.library_add_check_outlined),
            onPressed: () => unawaited(_openSiren()),
          ),
          IconButton(
            key: const ValueKey<String>('shell.account'),
            tooltip: '账号',
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: () => unawaited(_openAccounts()),
          ),
          IconButton(
            key: const ValueKey<String>('shell.licenses'),
            tooltip: '开源许可',
            icon: const Icon(Icons.description_outlined),
            onPressed: () => unawaited(composition.router.openLicenses()),
          ),
        ],
      ),
      playerBar: _PlayerBar(
        composition: composition,
        onOpenQueue: _openQueue,
        onOpenLyrics: _openLyrics,
      ),
      indexBuilder: (BuildContext context, int index) {
        switch (index) {
          case 0:
            return DiscoverPage(
              controller: composition.discover,
              onOpenItem: (MediaItem item) => unawaited(composition.router.openItem(item)),
            );
          case 1:
            return SearchScreen(
              controller: composition.search,
              onOpen: (MediaItem item) => unawaited(composition.router.openItem(item)),
              onPlay: (MediaItem item) => unawaited(composition.actions.playItem(item)),
              onPlayNext: (MediaItem item) =>
                  unawaited(composition.actions.playNextItem(item)),
              onEnqueue: (MediaItem item) =>
                  unawaited(composition.actions.resolveAndEnqueue(item)),
              onAddToPlaylist: (MediaItem item) =>
                  unawaited(composition.detailActions.addToPlaylist(item)),
              onCopy: (MediaItem item) =>
                  unawaited(composition.actions.copyDetailLink(item)),
              onLogin: () => unawaited(_openAccounts()),
            );
          case 2:
            return LibraryScreen(
              controller: composition.library,
              onPlay: (Track track) => unawaited(composition.actions.playItem(track)),
              onPlayNext: (Track track) =>
                  unawaited(composition.actions.playNextItem(track)),
              onEnqueue: (Track track) =>
                  unawaited(composition.actions.resolveAndEnqueue(track)),
              onCopy: (Track track) =>
                  unawaited(composition.actions.copyDetailLink(track)),
            );
          case 3:
            return SettingsPage(controller: composition.settings);
          default:
            return const SizedBox.shrink();
        }
      },
    );
  }

  String _totalLabel() {
    final int count = composition.queue.state.items.length;
    if (count == 0) {
      return '';
    }
    return count.toString() + ' 首在队列';
  }

  Future<void> _openAccounts() async {
    await composition.router.push<void>(AccountsScreen(session: composition.session));
  }

  Future<void> _openSiren() async {
    await composition.router.push<void>(
      SirenManagementPage(
        controller: composition.sirenCollections,
        resolveTracks: composition.resolveTracks,
        playTracks: (Track track, List<Track> queue) =>
            composition.actions.startPlaylistAt(track, queue: queue),
        canPlay: () => composition.scope.provider == MusicProvider.siren,
      ),
    );
  }

  Future<void> _openQueue() {
    return composition.router.openQueue(
      composition.queue,
      onSelect: (int row) {
        final List<QueueItem> items = composition.queue.items;
        if (row < 0 || row >= items.length) {
          return;
        }
        final List<Track> tracks = items
            .map((QueueItem item) => item.track)
            .toList(growable: false);
        unawaited(
          composition.actions.startPlaylistAt(tracks[row], queue: tracks),
        );
      },
      onClearUpcoming: composition.queue.clearUpcoming,
    );
  }

  /// 两个歌词入口共用：真实当前曲目 + 安全 seek 回调。
  Future<void> _openLyrics() {
    return composition.router.openLyrics(
      composition.lyrics,
      track: composition.playback.current,
      onSeek: _seekLyricsTo,
    );
  }

  /// 歌词行点击只在可 seek 且时长已知时按比例 seek；加载中/试听未就绪直接忽略，
  /// 绝不因点击触发新的播放。
  void _seekLyricsTo(Duration position) {
    final double? fraction = lyricsSeekFraction(
      seekable: composition.playback.seekable,
      duration: composition.playback.duration,
      position: position,
    );
    if (fraction == null) {
      return;
    }
    unawaited(composition.playback.seekFraction(fraction));
  }
}

/// 歌词行时间点到 seek 比例的换算：不可 seek、时长未知时返回 null。
///
/// 结果始终落在 0..1，试听片段只会 seek 到片段自身时长之内，不会越过 preview；
/// 函数本身不触碰播放状态，因此点击歌词不会制造播放。
double? lyricsSeekFraction({
  required bool seekable,
  required Duration duration,
  required Duration position,
}) {
  if (!seekable || duration <= Duration.zero) {
    return null;
  }
  final int total = duration.inMilliseconds;
  final int offset = position.inMilliseconds;
  if (offset <= 0) {
    return 0.0;
  }
  if (offset >= total) {
    return 1.0;
  }
  return offset / total;
}

/// 普通播放条进度 seek 的可用性：没有当前曲目、加载中、失败、引擎未就绪或
/// 时长未知时一律禁用，避免向 PlaybackController 发出无意义或越界请求。
/// 试听/preview 时 duration 就是片段时长，比例 seek 不会越过片段。
bool playerSeekEnabled({
  required bool hasCurrent,
  required bool seekable,
  required bool loading,
  required bool failed,
  required Duration duration,
}) {
  return hasCurrent && seekable && !loading && !failed && duration > Duration.zero;
}

class _PlayerBar extends StatelessWidget {
  const _PlayerBar({
    required this.composition,
    required this.onOpenQueue,
    required this.onOpenLyrics,
  });

  final AppComposition composition;
  final Future<void> Function() onOpenQueue;
  final Future<void> Function() onOpenLyrics;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        composition.playback,
        composition.queue,
        composition.library,
        composition.sirenCollections,
      ]),
      builder: (BuildContext context, _) {
        final Track? current = composition.playback.current;
        final Duration duration = composition.playback.duration;
        final Duration position = composition.playback.position;
        final double? progress = duration.inMilliseconds <= 0
            ? null
            : (position.inMilliseconds / duration.inMilliseconds)
                .clamp(0.0, 1.0)
                .toDouble();
        final bool seekEnabled = playerSeekEnabled(
          hasCurrent: current != null,
          seekable: composition.playback.seekable,
          loading: composition.playback.loading,
          failed: composition.playback.failed,
          duration: duration,
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            GestureDetector(
              onTap: () => unawaited(onOpenLyrics()),
              onLongPress: () => unawaited(onOpenQueue()),
              child: RhinePlayerBar(
                title: current?.title ?? '未在播放',
                artist: current?.artistsLabel ?? '选择一首歌开始',
                isPlaying: composition.playback.playing,
                progress: progress,
                positionLabel: _format(position),
                durationLabel: _format(duration),
                onPlayPause: current == null ? null : composition.playback.toggle,
                onNext: current == null ? null : composition.playback.next,
                onPrevious: current == null ? null : composition.playback.previous,
                onSeek: (double fraction) =>
                    unawaited(composition.playback.seekFraction(fraction)),
                seekEnabled: seekEnabled,
              ),
            ),
            Row(
              key: const ValueKey<String>('shell.player.actions'),
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton(
                  key: const ValueKey<String>('shell.player.mode'),
                  onPressed: () => composition.queue.setMode(_nextMode(composition.queue.mode)),
                  child: Text(composition.queue.mode.label),
                ),
                TextButton(
                  key: const ValueKey<String>('shell.player.like'),
                  onPressed: current == null || !_canToggle(current)
                      ? null
                      : () => unawaited(_toggleLiked(context, current)),
                  child: Icon(
                    current != null && _isLiked(current)
                        ? Icons.favorite
                        : Icons.favorite_border,
                    size: 18,
                  ),
                ),
                TextButton(
                  key: const ValueKey<String>('shell.player.queue'),
                  onPressed: () => unawaited(onOpenQueue()),
                  child: const Text('队列'),
                ),
                TextButton(
                  key: const ValueKey<String>('shell.player.lyrics'),
                  onPressed: () => unawaited(onOpenLyrics()),
                  child: const Text('歌词'),
                ),
                TextButton(
                  key: const ValueKey<String>('shell.player.cover'),
                  onPressed: current == null
                      ? null
                      : () => unawaited(composition.router.openCover(current)),
                  child: const Text('封面'),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  PlaybackMode _nextMode(PlaybackMode mode) {
    final List<PlaybackMode> modes = PlaybackMode.values;
    return modes[(mode.index + 1) % modes.length];
  }

  bool _isLiked(Track track) {
    if (track.provider == MusicProvider.siren.wire) {
      return composition.sirenCollections.isLiked(track.id);
    }
    return composition.library.state.likedStatus(track) ?? false;
  }

  bool _canToggle(Track track) {
    if (track.provider == MusicProvider.siren.wire) {
      return composition.sirenCollections.loaded;
    }
    return true;
  }

  Future<void> _toggleLiked(BuildContext context, Track track) async {
    final bool liked = _isLiked(track);
    try {
      if (track.provider == MusicProvider.siren.wire) {
        // 塞壬动作要求 TARGET 状态，不能把当前值原样回写。
        await composition.actions.toggleLiked(track, liked: !liked);
        return;
      }
      // 在线平台必须走同一个 LibraryController，共享乐观更新与通知。
      final bool saved = await composition.library.like(track);
      if (!saved && context.mounted) {
        final String message = composition.library.state.error.isNotEmpty
            ? composition.library.state.error
            : composition.library.state.status;
        if (message.isNotEmpty) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message)));
        }
      }
    } on MusicFailure catch (failure) {
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(failure.message)));
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('收藏操作失败：' + error.toString())));
    }
  }

  static String _format(Duration value) {
    final int minutes = value.inMinutes;
    final int seconds = value.inSeconds % 60;
    return minutes.toString().padLeft(2, '0') +
        ':' +
        seconds.toString().padLeft(2, '0');
  }
}
