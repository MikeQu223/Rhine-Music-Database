/// 喜欢歌曲列表：红心单一状态源、滚动分页与错误恢复。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../domain/models/library_item.dart';
import '../../../../domain/provider.dart';
import '../../application/library_controller.dart';
import '../../domain/library_state.dart';
import 'library_status_panel.dart';

class LibraryLikesPanel extends StatelessWidget {
  const LibraryLikesPanel({
    super.key,
    required this.controller,
    this.onPlay,
    this.onPlayNext,
    this.onEnqueue,
    this.onCopy,
  });

  final LibraryController controller;
  final ValueChanged<Track>? onPlay;
  final ValueChanged<Track>? onPlayNext;
  final ValueChanged<Track>? onEnqueue;
  final ValueChanged<Track>? onCopy;

  @override
  Widget build(BuildContext context) {
    final state = controller.state;
    final page = state.pageOf(LibrarySection.liked);

    if (page.items.isEmpty) {
      if (state.loading) {
        return const Center(
          child: CircularProgressIndicator(key: Key('library.likes.loading')),
        );
      }
      if (state.error.isNotEmpty) {
        return LibraryErrorPanel(
          key: const Key('library.likes.error'),
          message: state.error,
          onRetry: () => unawaited(controller.retry()),
        );
      }
      if (!state.isSignedIn && state.provider != MusicProvider.siren) {
        return LibraryMessagePanel(
          key: const Key('library.likes.empty'),
          icon: Icons.lock_outline,
          title: '请先登录',
          message: state.status.isEmpty ? '登录后查看喜欢的歌曲。' : state.status,
        );
      }
      return LibraryMessagePanel(
        key: const Key('library.likes.empty'),
        icon: Icons.favorite_border,
        title: '还没有喜欢的歌曲',
        message: state.status.isEmpty ? '在歌曲上点亮红心后，会出现在这里。' : state.status,
      );
    }

    return Column(
      children: <Widget>[
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.metrics.axis == Axis.vertical &&
                  notification.metrics.extentAfter < 320 &&
                  controller.canLoadMore) {
                unawaited(controller.loadMore());
              }
              return false;
            },
            child: ListView.separated(
              key: const Key('library.likes.list'),
              padding: const EdgeInsets.only(bottom: 16),
              itemCount: page.items.length + 1,
              separatorBuilder: (context, index) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (index == page.items.length) {
                  return _buildFooter(state, page.more);
                }
                final item = page.items[index];
                if (item is! Track) {
                  return const SizedBox.shrink();
                }
                return _LikesTile(
                  track: item,
                  state: state,
                  controller: controller,
                  onPlay: onPlay,
                  onPlayNext: onPlayNext,
                  onEnqueue: onEnqueue,
                  onCopy: onCopy,
                );
              },
            ),
          ),
        ),
        if (state.error.isNotEmpty)
          LibraryInlineError(
            key: const Key('library.likes.error.inline'),
            message: state.error,
            onRetry: () => unawaited(controller.retry()),
          ),
      ],
    );
  }

  Widget _buildFooter(LibraryState state, bool more) {
    if (state.error.isNotEmpty) {
      return Center(
        child: TextButton(
          key: const Key('library.likes.retry.loadMore'),
          onPressed: () => unawaited(controller.retry()),
          child: const Text('重试加载更多'),
        ),
      );
    }
    if (state.loadingMore) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              key: Key('library.likes.loadingMore'),
              strokeWidth: 2,
            ),
          ),
        ),
      );
    }
    if (more) {
      return Center(
        child: TextButton(
          key: const Key('library.likes.loadMore'),
          onPressed: () => unawaited(controller.loadMore()),
          child: const Text('加载更多'),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.all(16),
      child: Center(child: Text('没有更多了', key: Key('library.likes.end'))),
    );
  }
}

class _LikesTile extends StatelessWidget {
  const _LikesTile({
    required this.track,
    required this.state,
    required this.controller,
    this.onPlay,
    this.onPlayNext,
    this.onEnqueue,
    this.onCopy,
  });

  final Track track;
  final LibraryState state;
  final LibraryController controller;
  final ValueChanged<Track>? onPlay;
  final ValueChanged<Track>? onPlayNext;
  final ValueChanged<Track>? onEnqueue;
  final ValueChanged<Track>? onCopy;

  @override
  Widget build(BuildContext context) {
    final liked = state.likedStatus(track);
    final subtitle = <String>[
      if (track.artistsLabel.isNotEmpty) track.artistsLabel,
      if (track.album.isNotEmpty) track.album,
    ].join(' · ');
    return ListTile(
      key: Key('library.likes.item.' + track.key),
      leading: const CircleAvatar(child: Icon(Icons.music_note)),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: subtitle.isEmpty
          ? null
          : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: IconButton(
        key: Key('library.likes.toggle.' + track.key),
        tooltip: liked == true ? '取消喜欢' : '喜欢',
        icon: Icon(
          liked == true ? Icons.favorite : Icons.favorite_border,
          color: liked == true ? Theme.of(context).colorScheme.error : null,
        ),
        onPressed: state.busy
            ? null
            : () => unawaited(controller.like(track)),
      ),
      onTap: onPlay == null ? null : () => onPlay!(track),
      onLongPress: () => _showActions(context),
    );
  }

  Future<void> _showActions(BuildContext context) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (onPlay != null)
              ListTile(
                leading: const Icon(Icons.play_arrow),
                title: const Text('播放'),
                onTap: () => Navigator.pop(context, 'play'),
              ),
            if (onPlayNext != null)
              ListTile(
                leading: const Icon(Icons.skip_next),
                title: const Text('下一首播放'),
                onTap: () => Navigator.pop(context, 'next'),
              ),
            if (onEnqueue != null)
              ListTile(
                leading: const Icon(Icons.queue_music),
                title: const Text('加入队列'),
                onTap: () => Navigator.pop(context, 'queue'),
              ),
            if (onCopy != null)
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text('复制歌曲信息'),
                onTap: () => Navigator.pop(context, 'copy'),
              ),
          ],
        ),
      ),
    );
    if (action == 'play') {
      onPlay?.call(track);
    } else if (action == 'next') {
      onPlayNext?.call(track);
    } else if (action == 'queue') {
      onEnqueue?.call(track);
    } else if (action == 'copy') {
      onCopy?.call(track);
    }
  }
}
