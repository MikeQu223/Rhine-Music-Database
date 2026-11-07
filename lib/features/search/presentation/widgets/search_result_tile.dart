/// 检索结果行：播放/详情/下一首/队列/加歌单/复制。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../domain/models/library_item.dart';

enum SearchRowAction { play, playNext, enqueue, addToPlaylist, detail, copy }

class SearchResultTile extends StatelessWidget {
  const SearchResultTile({
    super.key,
    required this.item,
    this.onOpen,
    this.onPlay,
    this.onPlayNext,
    this.onEnqueue,
    this.onAddToPlaylist,
    this.onCopy,
  });

  final MediaItem item;
  final ValueChanged<MediaItem>? onOpen;
  final ValueChanged<MediaItem>? onPlay;
  final ValueChanged<MediaItem>? onPlayNext;
  final ValueChanged<MediaItem>? onEnqueue;
  final ValueChanged<MediaItem>? onAddToPlaylist;
  final ValueChanged<MediaItem>? onCopy;

  @override
  Widget build(BuildContext context) {
    final subtitle = item.artistsLabel.isNotEmpty
        ? item.artistsLabel
        : _kindLabel(item.kind);
    return ListTile(
      key: ValueKey<String>('search.item.' + item.key),
      onTap: onOpen == null ? null : () => onOpen!(item),
      leading: CircleAvatar(
        radius: 20,
        child: Icon(_kindIcon(item.kind), size: 20),
      ),
      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: PopupMenuButton<SearchRowAction>(
        key: ValueKey<String>('search.item.menu.' + item.key),
        tooltip: '更多操作',
        onSelected: (action) => _handleAction(context, action),
        itemBuilder: (context) => <PopupMenuEntry<SearchRowAction>>[
          if (item.isSong) ...<PopupMenuEntry<SearchRowAction>>[
            PopupMenuItem<SearchRowAction>(
              key: ValueKey<String>('search.item.action.play.' + item.key),
              value: SearchRowAction.play,
              enabled: onPlay != null,
              child: const Text('播放'),
            ),
            PopupMenuItem<SearchRowAction>(
              key: ValueKey<String>('search.item.action.next.' + item.key),
              value: SearchRowAction.playNext,
              enabled: onPlayNext != null,
              child: const Text('下一首'),
            ),
            PopupMenuItem<SearchRowAction>(
              key: ValueKey<String>('search.item.action.queue.' + item.key),
              value: SearchRowAction.enqueue,
              enabled: onEnqueue != null,
              child: const Text('加入队列'),
            ),
          ],
          PopupMenuItem<SearchRowAction>(
            key: ValueKey<String>('search.item.action.add.' + item.key),
            value: SearchRowAction.addToPlaylist,
            enabled: onAddToPlaylist != null,
            child: const Text('添加到歌单'),
          ),
          PopupMenuItem<SearchRowAction>(
            key: ValueKey<String>('search.item.action.detail.' + item.key),
            value: SearchRowAction.detail,
            enabled: onOpen != null,
            child: const Text('详情'),
          ),
          PopupMenuItem<SearchRowAction>(
            key: ValueKey<String>('search.item.action.copy.' + item.key),
            value: SearchRowAction.copy,
            child: const Text('复制'),
          ),
        ],
      ),
    );
  }

  void _handleAction(BuildContext context, SearchRowAction action) {
    switch (action) {
      case SearchRowAction.play:
        onPlay?.call(item);
        return;
      case SearchRowAction.playNext:
        onPlayNext?.call(item);
        return;
      case SearchRowAction.enqueue:
        onEnqueue?.call(item);
        return;
      case SearchRowAction.addToPlaylist:
        onAddToPlaylist?.call(item);
        return;
      case SearchRowAction.detail:
        onOpen?.call(item);
        return;
      case SearchRowAction.copy:
        unawaited(_copy(context));
        return;
    }
  }

  Future<void> _copy(BuildContext context) async {
    final custom = onCopy;
    if (custom != null) {
      custom(item);
      return;
    }
    final text = item.title +
        (item.artistsLabel.isEmpty ? '' : ' - ' + item.artistsLabel);
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('已复制歌曲信息')),
      );
    }
  }

  static String _kindLabel(MediaKind kind) {
    switch (kind) {
      case MediaKind.song:
        return '歌曲';
      case MediaKind.album:
        return '专辑';
      case MediaKind.playlist:
        return '歌单';
      case MediaKind.artist:
        return '歌手';
    }
  }

  static IconData _kindIcon(MediaKind kind) {
    switch (kind) {
      case MediaKind.song:
        return Icons.music_note;
      case MediaKind.album:
        return Icons.album;
      case MediaKind.playlist:
        return Icons.queue_music;
      case MediaKind.artist:
        return Icons.person;
    }
  }
}
