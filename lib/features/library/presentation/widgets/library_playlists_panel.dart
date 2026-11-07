/// 我的歌单：列表、创建/改名/删除与歌单内曲目移除。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../domain/models/library_item.dart';
import '../../../../domain/provider.dart';
import '../../application/library_controller.dart';
import '../../domain/library_limits.dart';
import '../../domain/library_page.dart';
import '../../domain/library_state.dart';
import 'library_status_panel.dart';
import 'playlist_dialogs.dart';

class LibraryPlaylistsPanel extends StatelessWidget {
  const LibraryPlaylistsPanel({
    super.key,
    required this.controller,
    this.onPlay,
  });

  final LibraryController controller;
  final ValueChanged<Track>? onPlay;

  @override
  Widget build(BuildContext context) {
    final state = controller.state;
    final open = state.openPlaylist;
    if (state.section == LibrarySection.playlistTracks && open != null) {
      return _PlaylistTracksView(
        controller: controller,
        playlist: open,
        onPlay: onPlay,
      );
    }

    final page = state.pageOf(LibrarySection.myPlaylists);
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 4),
          child: Row(
            children: <Widget>[
              Text(
                '共 ' + page.items.length.toString() + ' 个歌单',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const Spacer(),
              if (controller.capabilities.canCreatePlaylist)
                FilledButton.tonalIcon(
                  key: const Key('library.playlists.create'),
                  onPressed: state.busy ? null : () => _create(context),
                  icon: const Icon(Icons.add),
                  label: const Text('新建歌单'),
                ),
            ],
          ),
        ),
        Expanded(child: _buildList(context, state, page)),
        if (state.error.isNotEmpty && page.items.isNotEmpty)
          LibraryInlineError(
            key: const Key('library.playlists.error.inline'),
            message: state.error,
            onRetry: () => unawaited(controller.retry()),
          ),
      ],
    );
  }

  Widget _buildList(
    BuildContext context,
    LibraryState state,
    LibraryPage<MediaItem> page,
  ) {
    final items = page.items;
    if (items.isEmpty) {
      if (state.loading) {
        return const Center(
          child: CircularProgressIndicator(key: Key('library.playlists.loading')),
        );
      }
      if (state.error.isNotEmpty) {
        return LibraryErrorPanel(
          key: const Key('library.playlists.error'),
          message: state.error,
          onRetry: () => unawaited(controller.retry()),
        );
      }
      final signedOut = !state.isSignedIn &&
          state.provider != MusicProvider.siren;
      return LibraryMessagePanel(
        key: const Key('library.playlists.empty'),
        icon: signedOut ? Icons.lock_outline : Icons.queue_music,
        title: signedOut ? '请先登录' : '还没有歌单',
        message: signedOut
            ? '登录后创建和管理歌单。'
            : '点击“新建歌单”开始整理喜欢的音乐。',
      );
    }

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.vertical &&
            notification.metrics.extentAfter < 320 &&
            controller.canLoadMore) {
          unawaited(controller.loadMore());
        }
        return false;
      },
      child: ListView.separated(
        key: const Key('library.playlists.list'),
        padding: const EdgeInsets.only(bottom: 16),
        itemCount: items.length + 1,
        separatorBuilder: (context, index) => const Divider(height: 1),
        itemBuilder: (context, index) {
          if (index == items.length) {
            return _buildFooter(state, page.more);
          }
          final item = items[index];
          if (item is! Playlist) {
            return const SizedBox.shrink();
          }
          return _buildPlaylistTile(context, state, item);
        },
      ),
    );
  }

  Widget _buildPlaylistTile(
    BuildContext context,
    LibraryState state,
    Playlist playlist,
  ) {
    final editable = controller.capabilities.canEditPlaylist(playlist);
    return ListTile(
      key: Key('library.playlists.item.' + playlist.key),
      leading: CircleAvatar(
        child: Icon(playlist.special ? Icons.favorite : Icons.queue_music),
      ),
      title: Text(playlist.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        playlist.trackCount.toString() + ' 首'
        + (playlist.special ? ' · 系统歌单' : ''),
      ),
      trailing: editable
          ? PopupMenuButton<String>(
              key: Key('library.playlists.menu.' + playlist.key),
              enabled: !state.busy,
              onSelected: (value) {
                if (value == 'rename') {
                  unawaited(_rename(context, playlist));
                } else if (value == 'delete') {
                  unawaited(_delete(context, playlist));
                }
              },
              itemBuilder: (context) => const <PopupMenuEntry<String>>[
                PopupMenuItem<String>(value: 'rename', child: Text('改名')),
                PopupMenuItem<String>(value: 'delete', child: Text('删除')),
              ],
            )
          : null,
      onTap: () => unawaited(controller.openPlaylist(playlist)),
    );
  }

  Widget _buildFooter(LibraryState state, bool more) {
    if (state.error.isNotEmpty) {
      return Center(
        child: TextButton(
          key: const Key('library.playlists.retry.loadMore'),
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
              key: Key('library.playlists.loadingMore'),
              strokeWidth: 2,
            ),
          ),
        ),
      );
    }
    if (more) {
      return Center(
        child: TextButton(
          key: const Key('library.playlists.loadMore'),
          onPressed: () => unawaited(controller.loadMore()),
          child: const Text('加载更多'),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.all(16),
      child: Center(child: Text('没有更多了', key: Key('library.playlists.end'))),
    );
  }

  Future<void> _create(BuildContext context) async {
    final name = await showPlaylistNameDialog(
      context,
      title: '新建歌单',
      confirmLabel: '创建',
      initialValue: '',
      maxLength: playlistNameLimit(controller.state.provider),
      validate: controller.capabilities.validatePlaylistName,
    );
    if (name == null) {
      return;
    }
    await controller.createPlaylist(name);
  }

  Future<void> _rename(BuildContext context, Playlist playlist) async {
    final name = await showPlaylistNameDialog(
      context,
      title: '歌单改名',
      confirmLabel: '保存',
      initialValue: playlist.title,
      maxLength: playlistNameLimit(controller.state.provider),
      validate: controller.capabilities.validatePlaylistName,
    );
    if (name == null || name == playlist.title) {
      return;
    }
    await controller.renamePlaylist(playlist, name);
  }

  Future<void> _delete(BuildContext context, Playlist playlist) async {
    final confirmed = await showDeletePlaylistDialog(
      context,
      playlistTitle: playlist.title,
    );
    if (confirmed != true) {
      return;
    }
    await controller.deletePlaylist(playlist);
  }
}

class _PlaylistTracksView extends StatelessWidget {
  const _PlaylistTracksView({
    required this.controller,
    required this.playlist,
    this.onPlay,
  });

  final LibraryController controller;
  final Playlist playlist;
  final ValueChanged<Track>? onPlay;

  @override
  Widget build(BuildContext context) {
    final state = controller.state;
    final page = state.pageOf(LibrarySection.playlistTracks);
    return Column(
      children: <Widget>[
        ListTile(
          leading: IconButton(
            key: const Key('library.playlistTracks.back'),
            tooltip: '返回歌单',
            icon: const Icon(Icons.arrow_back),
            onPressed: controller.closePlaylist,
          ),
          title: Text(playlist.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(playlist.trackCount.toString() + ' 首'),
        ),
        const Divider(height: 1),
        Expanded(child: _buildTracks(context, state, page)),
        if (state.error.isNotEmpty && page.items.isNotEmpty)
          LibraryInlineError(
            key: const Key('library.playlistTracks.error.inline'),
            message: state.error,
            onRetry: () => unawaited(controller.retry()),
          ),
      ],
    );
  }

  Widget _buildTracks(
    BuildContext context,
    LibraryState state,
    LibraryPage<MediaItem> page,
  ) {
    final items = page.items;
    if (items.isEmpty) {
      if (state.loading) {
        return const Center(
          child: CircularProgressIndicator(
            key: Key('library.playlistTracks.loading'),
          ),
        );
      }
      if (state.error.isNotEmpty) {
        return LibraryErrorPanel(
          key: const Key('library.playlistTracks.error'),
          message: state.error,
          onRetry: () => unawaited(controller.retry()),
        );
      }
      return const LibraryMessagePanel(
        key: Key('library.playlistTracks.empty'),
        icon: Icons.music_off,
        title: '歌单还是空的',
        message: '从检索结果把歌曲添加到这个歌单。',
      );
    }

    final editable = controller.capabilities.canEditPlaylist(playlist);
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.vertical &&
            notification.metrics.extentAfter < 320 &&
            controller.canLoadMore) {
          unawaited(controller.loadMore());
        }
        return false;
      },
      child: ListView.separated(
        key: const Key('library.playlistTracks.list'),
        padding: const EdgeInsets.only(bottom: 16),
        itemCount: items.length + 1,
        separatorBuilder: (context, index) => const Divider(height: 1),
        itemBuilder: (context, index) {
          if (index == items.length) {
            return _buildFooter(state, page.more);
          }
          final item = items[index];
          if (item is! Track) {
            return const SizedBox.shrink();
          }
          return ListTile(
            key: Key('library.playlistTracks.item.' + item.key),
            leading: const CircleAvatar(child: Icon(Icons.music_note)),
            title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              item.artistsLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: editable
                ? IconButton(
                    key: Key('library.playlistTracks.remove.' + item.key),
                    tooltip: '从歌单移除',
                    onPressed: state.busy
                        ? null
                        : () => unawaited(controller.removeTrack(playlist, item)),
                    icon: const Icon(Icons.remove_circle_outline),
                  )
                : null,
            onTap: onPlay == null ? null : () => onPlay!(item),
          );
        },
      ),
    );
  }

  Widget _buildFooter(LibraryState state, bool more) {
    if (state.error.isNotEmpty) {
      return Center(
        child: TextButton(
          key: const Key('library.playlistTracks.retry.loadMore'),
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
              key: Key('library.playlistTracks.loadingMore'),
              strokeWidth: 2,
            ),
          ),
        ),
      );
    }
    if (more) {
      return Center(
        child: TextButton(
          key: const Key('library.playlistTracks.loadMore'),
          onPressed: () => unawaited(controller.loadMore()),
          child: const Text('加载更多'),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.all(16),
      child: Center(
        child: Text('没有更多了', key: Key('library.playlistTracks.end')),
      ),
    );
  }
}
