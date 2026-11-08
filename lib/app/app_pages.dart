/// 二级页面：队列与歌词。两者都直接绑定真实控制器，不存在占位文本。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../domain/domain.dart';
import '../features/lyrics/lyrics_controller.dart';
import '../features/lyrics/lyrics_offset.dart';
import '../features/queue/queue.dart';

class QueuePage extends StatelessWidget {
  const QueuePage({
    super.key,
    required this.controller,
    this.onSelect,
    this.onClearUpcoming,
  });

  final PlaybackQueueController controller;
  final ValueChanged<int>? onSelect;
  final VoidCallback? onClearUpcoming;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, _) {
        final QueueState state = controller.state;
        final List<QueueItem> items = state.items;
        return Scaffold(
          appBar: AppBar(
            title: Text('播放队列 · ' + items.length.toString() + ' 首'),
            leading: IconButton(
              key: const ValueKey<String>('queue.back'),
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            actions: <Widget>[
              PopupMenuButton<PlaybackMode>(
                key: const ValueKey<String>('queue.mode'),
                tooltip: '播放模式',
                initialValue: controller.mode,
                onSelected: controller.setMode,
                itemBuilder: (BuildContext context) => <PopupMenuEntry<PlaybackMode>>[
                  for (final PlaybackMode mode in PlaybackMode.values)
                    PopupMenuItem<PlaybackMode>(
                      value: mode,
                      child: Text(mode.label),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Center(child: Text(controller.mode.label)),
                ),
              ),
              if (state.canRemove(state.index) && onClearUpcoming != null)
                TextButton(
                  key: const ValueKey<String>('queue.clear-upcoming'),
                  onPressed: onClearUpcoming,
                  child: const Text('清空待播'),
                ),
            ],
          ),
          body: items.isEmpty
              ? const Center(child: Text('队列为空'))
              : ListView.builder(
                  key: const ValueKey<String>('queue.list'),
                  itemCount: items.length,
                  itemBuilder: (BuildContext context, int row) {
                    final QueueItem item = items[row];
                    final bool current = row == state.index;
                    return ListTile(
                      key: ValueKey<String>('queue.item.' + row.toString()),
                      selected: current,
                      leading: current
                          ? const Icon(Icons.play_arrow)
                          : Text((row + 1).toString()),
                      title: Text(item.title),
                      subtitle: Text(item.artist),
                      onTap: () => onSelect?.call(row),
                      trailing: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: state.canRemove(row)
                            ? () => controller.remove(row)
                            : null,
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

class LyricsPage extends StatefulWidget {
  const LyricsPage({
    super.key,
    required this.controller,
    this.track,
    this.onSeek,
  });

  final LyricsController controller;
  final Track? track;
  final ValueChanged<Duration>? onSeek;

  @override
  State<LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<LyricsPage> {
  final ScrollController _scroll = ScrollController();
  final Map<int, GlobalKey> _lineKeys = <int, GlobalKey>{};

  bool _following = true;
  bool _followScheduled = false;
  int? _followedIndex;
  int? _pendingFollowIndex;

  @override
  void initState() {
    super.initState();
    final Track? track = widget.track;
    if (track != null) {
      unawaited(widget.controller.load(track));
    }
  }

  @override
  void didUpdateWidget(covariant LyricsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track?.id != widget.track?.id ||
        oldWidget.track?.provider != widget.track?.provider) {
      // 换曲后旧行的 GlobalKey 与跟随索引不能跨曲复用。
      _lineKeys.clear();
      _followedIndex = null;
      _pendingFollowIndex = null;
      _followScheduled = false;
      _following = true;
    }
    final Track? track = widget.track;
    if (track != null && (oldWidget.track?.id != track.id ||
        oldWidget.track?.provider != track.provider)) {
      unawaited(widget.controller.load(track));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, _) {
        final LyricsController controller = widget.controller;
        if (controller.hasTiming) {
          _scheduleFollow(controller.activeIndex);
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(widget.track?.title ?? '歌词'),
            leading: IconButton(
              key: const ValueKey<String>('lyrics.back'),
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            actions: <Widget>[
              if (controller.isLoading)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
          body: Column(
            children: <Widget>[
              Expanded(child: _buildBody(controller)),
              _buildControls(context, controller),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBody(LyricsController controller) {
    if (controller.isLoading) {
      return const Center(child: Text('正在读取歌词'));
    }
    if (controller.errorMessage != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(controller.errorMessage ?? '歌词载入失败'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () {
                final Track? track = widget.track;
                if (track != null) {
                  unawaited(controller.retry());
                }
              },
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (!controller.hasTiming) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Text(controller.plainText.isEmpty ? '暂无歌词' : controller.plainText),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: ListView.builder(
        key: const ValueKey<String>('lyrics.lines'),
        controller: _scroll,
        itemCount: controller.lines.length,
        itemBuilder: (BuildContext context, int row) {
          final LyricLine line = controller.lines[row];
          final bool active = row == controller.activeIndex;
          final bool hasTranslation = line.translation.trim().isNotEmpty;
          return ListTile(
            key: _lineKeys.putIfAbsent(row, () => GlobalKey(debugLabel: 'lyrics.line.' + row.toString())),
            selected: active,
            title: Text(
              line.text,
              style: active ? const TextStyle(fontWeight: FontWeight.w600) : null,
            ),
            subtitle: hasTranslation
                ? Text(
                    line.translation,
                    style: TextStyle(
                      color: active
                          ? Theme.of(context).colorScheme.onSurface
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                      fontWeight: active ? FontWeight.w500 : null,
                    ),
                  )
                : null,
            onTap: () {
              final Duration? seek = controller.seekPositionForLine(row);
              if (seek != null) {
                widget.onSeek?.call(seek);
              }
            },
          );
        },
      ),
    );
  }

  Widget _buildControls(BuildContext context, LyricsController controller) {
    final bool enabled = controller.track != null;
    final String source = controller.source ?? 'auto';
    final int offsetMs = controller.offset.inMilliseconds;
    final String offsetLabel = (offsetMs == 0 ? '' : (offsetMs > 0 ? '+' : '')) +
        (offsetMs / 1000).toStringAsFixed(1) +
        's';
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            runSpacing: 4,
            children: <Widget>[
              DropdownButton<String>(
                key: const ValueKey<String>('lyrics.source'),
                value: LyricsController.knownSources.contains(source) ? source : 'auto',
                underline: const SizedBox.shrink(),
                onChanged: enabled
                    ? (String? value) {
                        if (value != null) {
                          unawaited(controller.selectSource(value));
                        }
                      }
                    : null,
                items: <DropdownMenuItem<String>>[
                  for (final String item in const <String>[
                    'auto',
                    'local',
                    'netease',
                    'qq',
                    'kugou',
                  ])
                    DropdownMenuItem<String>(
                      value: item,
                      child: Text(_sourceLabel(item)),
                    ),
                ],
              ),
              IconButton(
                key: const ValueKey<String>('lyrics.offset-earlier'),
                tooltip: '歌词提前 0.5 秒',
                onPressed: enabled
                    ? () => controller.adjustOffset(const Duration(milliseconds: 500))
                    : null,
                icon: const Icon(Icons.remove_circle_outline),
              ),
              Text(offsetLabel.isEmpty ? '0.0s' : offsetLabel),
              IconButton(
                key: const ValueKey<String>('lyrics.offset-later'),
                tooltip: '歌词延后 0.5 秒',
                onPressed: enabled
                    ? () => controller.adjustOffset(const Duration(milliseconds: -500))
                    : null,
                icon: const Icon(Icons.add_circle_outline),
              ),
              TextButton(
                key: const ValueKey<String>('lyrics.offset-reset'),
                onPressed: enabled ? controller.resetOffset : null,
                child: const Text('重置'),
              ),
              TextButton(
                key: const ValueKey<String>('lyrics.offset-promote'),
                onPressed: enabled
                    ? () => unawaited(controller.promoteOffsetToGlobal())
                    : null,
                child: Text(
                  controller.globalOffset == Duration.zero
                      ? '设为全局'
                      : '全局 ' +
                          (controller.globalOffset.inMilliseconds / 1000)
                              .toStringAsFixed(1) +
                          's',
                ),
              ),
              IconButton(
                key: const ValueKey<String>('lyrics.follow'),
                tooltip: _following ? '暂停跟随' : '恢复跟随',
                onPressed: () {
                  setState(() {
                    _following = !_following;
                    if (_following) {
                      _followedIndex = null;
                    }
                  });
                  if (_following) {
                    _scheduleFollow(controller.activeIndex);
                  }
                },
                icon: Icon(_following ? Icons.my_location : Icons.location_searching),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _onScroll(ScrollNotification notification) {
    if (!_following) {
      return false;
    }
    final bool userDriven = (notification is ScrollStartNotification &&
            notification.dragDetails != null) ||
        (notification is ScrollUpdateNotification &&
            notification.dragDetails != null);
    if (userDriven) {
      setState(() {
        _following = false;
      });
    }
    return false;
  }

  void _scheduleFollow(int? index) {
    if (!_following || index == null) {
      return;
    }
    if (index == _followedIndex && !_followScheduled) {
      return;
    }
    // 同一帧内 activeIndex 可能多次前进：只记录最新目标，post-frame 读取它，
    // 不能把首次调用时的旧 index 闭包带进回调。
    _pendingFollowIndex = index;
    if (_followScheduled) {
      return;
    }
    _followScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followScheduled = false;
      if (!mounted || !_following) {
        return;
      }
      final int? target = _pendingFollowIndex;
      _pendingFollowIndex = null;
      if (target == null || target == _followedIndex) {
        return;
      }
      _centerLine(target);
    });
  }

  void _centerLine(int index) {
    final GlobalKey key = _lineKeys.putIfAbsent(index, () => GlobalKey());
    final BuildContext? lineContext = key.currentContext;
    if (lineContext != null) {
      _followedIndex = index;
      unawaited(Scrollable.ensureVisible(
        lineContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ));
      _flushPendingFollow();
      return;
    }
    // ListView.builder 尚未创建目标行时，先把视口挪到大致位置，下一帧再精确居中。
    if (!_scroll.hasClients) {
      return;
    }
    final double target = (index * 64.0)
        .clamp(0.0, _scroll.position.maxScrollExtent)
        .toDouble();
    _scroll.jumpTo(target);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_following) {
        return;
      }
      final BuildContext? retryContext = key.currentContext;
      if (retryContext == null) {
        _flushPendingFollow();
        return;
      }
      _followedIndex = index;
      unawaited(Scrollable.ensureVisible(
        retryContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ));
      _flushPendingFollow();
    });
  }

  void _flushPendingFollow() {
    final int? pending = _pendingFollowIndex;
    if (pending != null && pending != _followedIndex) {
      _scheduleFollow(pending);
    }
  }

  static String _sourceLabel(String source) {
    switch (source) {
      case 'auto':
        return '自动';
      case 'local':
        return '本地';
      case 'netease':
        return '网易云';
      case 'qq':
        return 'QQ';
      case 'kugou':
        return '酷狗';
      default:
        return source;
    }
  }
}
