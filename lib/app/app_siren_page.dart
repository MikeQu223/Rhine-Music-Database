/// 塞壬唱片本地管理页：喜欢与自建歌单的真实 CRUD 和播放入口。
///
/// 本地收藏文件只保存曲目 id（与 Qt LocalCollections 一致），因此页面如实展示
/// id，并在播放时通过注入的 [resolveTracks] 向当前塞壬目录解析。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../domain/domain.dart';
import '../features/content/collections/local_collections.dart';
import '../features/content/collections/siren_collection_controller.dart';

class SirenManagementPage extends StatefulWidget {
  const SirenManagementPage({
    super.key,
    required this.controller,
    required this.resolveTracks,
    required this.playTracks,
    this.canPlay,
  });

  final SirenCollectionController controller;
  final Future<List<Track>> Function(List<String> ids) resolveTracks;
  final Future<void> Function(Track track, List<Track> queue) playTracks;

  /// 当前桥接来源是否为塞壬；为空时视为可用（测试与预览）。
  final bool Function()? canPlay;

  @override
  State<SirenManagementPage> createState() => _SirenManagementPageState();
}

class _SirenManagementPageState extends State<SirenManagementPage> {
  bool _resolving = false;

  SirenCollectionController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  bool get _playable => widget.canPlay?.call() ?? true;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? _) {
        final List<String> liked = _controller.likedIds;
        final List<LocalPlaylist> playlists = _controller.playlists;
        return Scaffold(
          appBar: AppBar(
            title: Text(
              '塞壬收藏 · ' +
                  liked.length.toString() +
                  ' 首 / ' +
                  playlists.length.toString() +
                  ' 歌单',
            ),
            actions: <Widget>[
              IconButton(
                key: const ValueKey<String>('siren.refresh'),
                tooltip: '重新载入本地收藏',
                onPressed: _controller.busy
                    ? null
                    : () => unawaited(_controller.load(force: true)),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            key: const ValueKey<String>('siren.create'),
            onPressed: _controller.busy ? null : _createPlaylist,
            icon: const Icon(Icons.playlist_add),
            label: const Text('新建歌单'),
          ),
          body: Column(
            children: <Widget>[
              if (_controller.loading || _controller.saving)
                const LinearProgressIndicator(minHeight: 2),
              if (_controller.status != null)
                _StatusBanner(
                  message: _controller.status!,
                  isFailure: _controller.failure != null,
                  onDismiss: _controller.clearStatus,
                ),
              if (!_playable)
                const _NoticeBanner(
                  message: '当前桥接来源不是塞壬唱片；本地收藏仍可管理，播放前请切到塞壬。',
                ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () => _controller.load(force: true),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                    children: <Widget>[
                      _SectionHeader(
                        title: '喜欢',
                        trailing: liked.isEmpty
                            ? null
                            : TextButton.icon(
                                key: const ValueKey<String>('siren.play-liked'),
                                onPressed: _resolving
                                    ? null
                                    : () => _playIds(liked),
                                icon: const Icon(Icons.play_arrow),
                                label: const Text('播放全部'),
                              ),
                      ),
                      if (liked.isEmpty)
                        const _EmptyHint('还没有本地喜欢。在详情页点亮红心后会出现在这里。')
                      else
                        ...liked.map(
                          (String id) => ListTile(
                            key: ValueKey<String>('siren.liked.' + id),
                            leading: const Icon(Icons.favorite),
                            title: Text('曲目 ' + id),
                            subtitle: const Text('本地文件只保存曲目 id'),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                IconButton(
                                  tooltip: '播放',
                                  onPressed: _resolving
                                      ? null
                                      : () => _playIds(<String>[id]),
                                  icon: const Icon(Icons.play_circle_outline),
                                ),
                                IconButton(
                                  tooltip: '取消喜欢',
                                  onPressed: _controller.busy
                                      ? null
                                      : () => unawaited(
                                            _controller.setLiked(id, false),
                                          ),
                                  icon: const Icon(Icons.favorite_border),
                                ),
                              ],
                            ),
                          ),
                        ),
                      const SizedBox(height: 12),
                      const _SectionHeader(title: '自建歌单'),
                      if (playlists.isEmpty)
                        const _EmptyHint('还没有歌单。用右下角按钮新建，再从喜欢里加歌。')
                      else
                        ...playlists.map(_buildPlaylist),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPlaylist(LocalPlaylist playlist) {
    return Card(
      key: ValueKey<String>('siren.playlist.' + playlist.id),
      margin: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ListTile(
            leading: const Icon(Icons.queue_music),
            title: Text(playlist.name),
            subtitle: Text(
              playlist.trackCount.toString() +
                  ' 首 · 创建于 ' +
                  _formatStamp(playlist.createdAt),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                IconButton(
                  key: ValueKey<String>('siren.playlist.' + playlist.id + '.play'),
                  tooltip: '播放歌单',
                  onPressed: _resolving || playlist.trackIds.isEmpty
                      ? null
                      : () => _playIds(playlist.trackIds),
                  icon: const Icon(Icons.play_circle_outline),
                ),
                PopupMenuButton<String>(
                  key: ValueKey<String>('siren.playlist.' + playlist.id + '.menu'),
                  enabled: !_controller.busy,
                  onSelected: (String action) {
                    switch (action) {
                      case 'rename':
                        unawaited(_renamePlaylist(playlist));
                        break;
                      case 'delete':
                        unawaited(_deletePlaylist(playlist));
                        break;
                      case 'add':
                        unawaited(_addFromLiked(playlist));
                        break;
                    }
                  },
                  itemBuilder: (BuildContext context) => const <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(value: 'rename', child: Text('重命名')),
                    PopupMenuItem<String>(value: 'add', child: Text('从喜欢添加')),
                    PopupMenuItem<String>(value: 'delete', child: Text('删除歌单')),
                  ],
                ),
              ],
            ),
          ),
          if (playlist.trackIds.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text('歌单为空'),
            )
          else
            ...playlist.trackIds.map(
              (String id) => ListTile(
                key: ValueKey<String>(
                  'siren.playlist.' + playlist.id + '.track.' + id,
                ),
                dense: true,
                title: Text('曲目 ' + id),
                trailing: IconButton(
                  tooltip: '从歌单移除',
                  onPressed: _controller.busy
                      ? null
                      : () => unawaited(
                            _controller.removeFromPlaylist(playlist.id, id),
                          ),
                  icon: const Icon(Icons.remove_circle_outline),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _createPlaylist() async {
    final String? name = await _askText(title: '新建歌单');
    if (name == null) {
      return;
    }
    await _controller.createPlaylist(name);
  }

  Future<void> _renamePlaylist(LocalPlaylist playlist) async {
    final String? name = await _askText(
      title: '重命名歌单',
      initialValue: playlist.name,
    );
    if (name == null) {
      return;
    }
    await _controller.renamePlaylist(playlist.id, name);
  }

  Future<void> _deletePlaylist(LocalPlaylist playlist) async {
    final bool confirmed = await showDialog<bool>(
          context: context,
          builder: (BuildContext context) => AlertDialog(
            title: const Text('删除歌单'),
            content: Text('确定删除「' + playlist.name + '」？此操作只影响本地收藏。'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (confirmed) {
      await _controller.deletePlaylist(playlist.id);
    }
  }

  Future<void> _addFromLiked(LocalPlaylist playlist) async {
    final List<String> available = _controller.likedIds
        .where((String id) => !playlist.trackIds.contains(id))
        .toList(growable: false);
    if (available.isEmpty) {
      _toast('喜欢列表里没有可加入的曲目');
      return;
    }
    final String? selected = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => SimpleDialog(
        title: const Text('从喜欢添加'),
        children: available
            .map(
              (String id) => SimpleDialogOption(
                onPressed: () => Navigator.of(context).pop(id),
                child: Text('曲目 ' + id),
              ),
            )
            .toList(growable: false),
      ),
    );
    if (selected != null) {
      await _controller.addToPlaylist(playlist.id, selected);
    }
  }

  Future<void> _playIds(List<String> ids) async {
    if (ids.isEmpty || _resolving) {
      return;
    }
    if (!_playable) {
      _toast('请先在设置中切换到塞壬唱片');
      return;
    }
    setState(() => _resolving = true);
    try {
      final List<Track> tracks = await widget.resolveTracks(ids);
      if (!mounted) {
        return;
      }
      if (tracks.isEmpty) {
        _toast('塞壬目录没有返回可播放曲目');
        return;
      }
      await widget.playTracks(tracks.first, tracks);
    } on MusicFailure catch (failure) {
      if (mounted) {
        _toast(failure.message);
      }
    } catch (error) {
      if (mounted) {
        _toast('播放失败：' + error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _resolving = false);
      }
    }
  }

  Future<String?> _askText({
    required String title,
    String initialValue = '',
  }) async {
    final TextEditingController text = TextEditingController(text: initialValue);
    try {
      return await showDialog<String>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(title),
          content: TextField(
            controller: text,
            autofocus: true,
            maxLength: 100,
            decoration: const InputDecoration(labelText: '歌单名'),
            onSubmitted: (String value) => Navigator.of(context).pop(value),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(text.text),
              child: const Text('保存'),
            ),
          ],
        ),
      );
    } finally {
      text.dispose();
    }
  }

  void _toast(String message) {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  static String _formatStamp(int milliseconds) {
    if (milliseconds <= 0) {
      return '未知时间';
    }
    final DateTime time = DateTime.fromMillisecondsSinceEpoch(milliseconds);
    String two(int value) => value.toString().padLeft(2, '0');
    return time.year.toString() +
        '-' +
        two(time.month) +
        '-' +
        two(time.day) +
        ' ' +
        two(time.hour) +
        ':' +
        two(time.minute);
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(
        message,
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Text(message),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.message,
    required this.isFailure,
    required this.onDismiss,
  });

  final String message;
  final bool isFailure;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Material(
      color: isFailure ? colors.errorContainer : colors.secondaryContainer,
      child: ListTile(
        dense: true,
        leading: Icon(
          isFailure ? Icons.error_outline : Icons.info_outline,
          color: isFailure ? colors.onErrorContainer : colors.onSecondaryContainer,
        ),
        title: Text(
          message,
          style: TextStyle(
            color: isFailure ? colors.onErrorContainer : colors.onSecondaryContainer,
          ),
        ),
        trailing: IconButton(
          tooltip: '关闭提示',
          onPressed: onDismiss,
          icon: const Icon(Icons.close),
        ),
      ),
    );
  }
}
