/// 媒体动作：搜索/个人库/详情页的每个回调都落到真实播放、资料库与导航。
library;

import 'package:flutter/material.dart';

import '../domain/domain.dart';
import '../domain/repositories/repositories.dart';
import '../features/content/content.dart';
import '../features/library/application/library_controller.dart';
import '../features/library/domain/library_gateway.dart';
import '../features/playback/playback_controller.dart';
import '../features/queue/queue.dart';
import 'app_detail_actions.dart';
import 'app_router.dart';

typedef PlaylistAddHandler = Future<void> Function(MediaItem item, Track track);
typedef ClipboardWriter = Future<void> Function(String text);
typedef AccountSupplier = Account Function();

class AppMediaActions implements DetailActionHost {
  AppMediaActions({
    required this.playback,
    required this.queue,
    required this.detailRepository,
    required this.library,
    required this.libraryController,
    required this.siren,
    required this.account,
    required this.router,
    required this.onAddToPlaylist,
    required this.clipboard,
    required this.setSubscribed,
    this.noteUserIntent,
    this.appendOnPlay,
  });

  final PlaybackController playback;
  final PlaybackQueueController queue;
  final DetailRepository Function() detailRepository;
  final LibraryGateway Function() library;

  /// 红心写路径必须回到组合根唯一的 [LibraryController]，
  /// 由它统一负责乐观更新、串行与失败回滚。
  final LibraryController Function() libraryController;
  final SirenCollectionController siren;
  final AccountSupplier account;
  final AppRouter router;
  final PlaylistAddHandler onAddToPlaylist;
  final ClipboardWriter clipboard;
  final Future<void> Function(MediaItem item, bool subscribed) setSubscribed;

  /// 用户播放/收藏意图：会话持久化据此拒绝迟到的恢复结果。
  /// [playbackChanged] 仅在真正改变播放内容时为 true，用于解除保守丢弃指纹。
  final void Function(bool playbackChanged)? noteUserIntent;

  /// 设置项「点击播放单曲」为 append 时保留当前队列，只把新曲目追加并播它。
  final bool Function()? appendOnPlay;

  Future<void> playItem(MediaItem item, {bool replaceQueue = true}) async {
    if (item.kind == MediaKind.song) {
      await playTrack(Track.fromItem(item), replaceQueue: replaceQueue);
      return;
    }
    final DetailResult result = await detailRepository().detail(item);
    final List<Track> tracks = result.tracks;
    if (tracks.isEmpty) {
      throw const MusicFailure(kind: MusicFailureKind.provider, message: '该条目没有可播放曲目');
    }
    await _playList(tracks, 0, replaceQueue: replaceQueue);
  }

  Future<void> playTrack(Track track, {bool replaceQueue = true}) async {
    _ensureProvider(track.provider);
    if (!replaceQueue) {
      queue.enqueue(track);
      return;
    }
    if (appendOnPlay?.call() ?? false) {
      queue.enqueue(track);
      await playback.play(track);
      return;
    }
    await playback.play(
      track,
      source: <Object?>[track.playbackPayload()],
      queueIndex: 0,
    );
  }

  Future<void> _playList(
    List<Track> tracks,
    int index, {
    bool replaceQueue = true,
  }) async {
    _ensureProvider(tracks.first.provider);
    if (!replaceQueue) {
      for (final Track track in tracks) {
        queue.enqueue(track);
      }
      return;
    }
    await playback.play(
      tracks[index],
      source: tracks.map((Track track) => track.playbackPayload()).toList(growable: false),
      queueIndex: index,
    );
  }

  Future<void> startPlaylistAt(Track track, {required List<Track> queue}) async {
    _ensureProvider(track.provider);
    int index = queue.indexWhere((Track item) => item.key == track.key);
    if (index < 0) {
      index = 0;
    }
    await playback.play(
      track,
      source: queue.map((Track item) => item.playbackPayload()).toList(growable: false),
      queueIndex: index,
    );
  }

  Future<void> enqueueTrack(Track track, {bool next = false}) async {
    _ensureProvider(track.provider);
    queue.enqueue(track, next: next);
  }

  Future<void> resolveAndEnqueue(MediaItem item, {bool next = false}) async {
    final Track? track = await _firstTrack(item);
    if (track == null) {
      return;
    }
    await enqueueTrack(track, next: next);
  }

  Future<void> playNextItem(MediaItem item) => resolveAndEnqueue(item, next: true);

  Future<Track?> _firstTrack(MediaItem item) async {
    if (item.kind == MediaKind.song) {
      return Track.fromItem(item);
    }
    final DetailResult result = await detailRepository().detail(item);
    return result.tracks.isEmpty ? null : result.tracks.first;
  }

  Future<void> toggleLiked(Track track, {required bool liked}) async {
    noteUserIntent?.call(false);
    if (track.provider == MusicProvider.siren.wire) {
      if (!siren.loaded) {
        await siren.load(force: true);
      }
      final bool saved = await siren.setLiked(track.id, liked);
      if (!saved) {
        throw siren.failure ??
            const MusicFailure(
              kind: MusicFailureKind.runtimeUnavailable,
              message: '塞壬收藏保存失败，请重试',
            );
      }
      return;
    }
    final Account current = account();
    if (!current.isSignedIn) {
      throw const MusicFailure(kind: MusicFailureKind.authExpired, message: '请先登录后收藏');
    }
    final LibraryController controller = libraryController();
    final bool? known = controller.state.likedStatus(track);
    if (known == null) {
      throw const MusicFailure(
        kind: MusicFailureKind.runtimeUnavailable,
        message: '喜欢状态尚未同步，请稍后重试',
      );
    }
    if (known == liked) {
      return;
    }
    final bool saved = await controller.like(track);
    if (saved) {
      return;
    }
    final String message = controller.state.error.isNotEmpty
        ? controller.state.error
        : controller.state.status;
    throw MusicFailure(
      kind: MusicFailureKind.runtimeUnavailable,
      message: message.isEmpty ? '红心操作失败，请重试' : message,
    );
  }

  void _ensureProvider(String provider) {
    noteUserIntent?.call(true);
    if (provider == playback.provider.wire) {
      return;
    }
    playback.setProvider(MusicProvider.parse(provider));
  }

  String linkOf(MediaItem item) {
    switch (item.provider) {
      case 'netease':
        return 'https://music.163.com/#/' + item.kind.wire + '?id=' + item.id;
      case 'qq':
        return 'https://y.qq.com/n/ryqq/' + item.kind.wire + 'Detail/' + item.id;
      case 'kugou':
        return 'https://www.kugou.com/song/#' + item.id;
      default:
        return 'rhine://' + item.key;
    }
  }

  @override
  Future<void> playDetailItem(MediaItem item, {required bool replaceQueue}) =>
      playItem(item, replaceQueue: replaceQueue);

  @override
  Future<void> playDetailTrack(Track track, {required List<Track> queue}) =>
      startPlaylistAt(track, queue: queue);

  @override
  Future<void> setDetailLiked(Track track, {required bool liked}) =>
      toggleLiked(track, liked: liked);

  @override
  Future<void> addDetailToPlaylist(MediaItem item) async {
    final Track? track = await _firstTrack(item);
    if (track == null) {
      throw const MusicFailure(kind: MusicFailureKind.provider, message: '该条目没有可加入的曲目');
    }
    await onAddToPlaylist(item, track);
  }

  @override
  Future<void> enqueueDetail(MediaItem item) => resolveAndEnqueue(item);

  @override
  Future<void> playDetailNext(MediaItem item) => resolveAndEnqueue(item, next: true);

  @override
  Future<void> openDetailArtist(Artist artist) =>
      router.openArtist(artist, provider: playback.provider.wire);

  @override
  Future<void> copyDetailLink(MediaItem item) => clipboard(linkOf(item));

  @override
  Future<void> setDetailSubscribed(MediaItem item, {required bool subscribed}) =>
      setSubscribed(item, subscribed);

  @override
  Future<void> removeDetailFromPlaylist(MediaItem item) async {
    final Playlist playlist = Playlist.fromItem(item);
    final Track? playing = playback.current;
    if (playing == null) {
      throw const MusicFailure(
        kind: MusicFailureKind.provider,
        message: '没有正在播放的曲目可移出歌单',
      );
    }
    await library().removeTrack(account(), playlist, playing);
  }

  @override
  Future<void> renameDetailPlaylist(MediaItem item) async {
    final Playlist playlist = Playlist.fromItem(item);
    final BuildContext? context = router.context;
    if (context == null) {
      return;
    }
    final String? name = await _promptRename(context, playlist.title);
    if (name == null || name.trim().isEmpty || name == playlist.title) {
      return;
    }
    await library().renamePlaylist(account(), playlist, name.trim());
  }

  @override
  Future<void> deleteDetailPlaylist(MediaItem item) async {
    final Playlist playlist = Playlist.fromItem(item);
    final BuildContext? context = router.context;
    if (context == null) {
      return;
    }
    final bool confirmed = await _confirmDelete(context, playlist.title);
    if (!confirmed) {
      return;
    }
    await library().deletePlaylist(account(), playlist);
  }

  Future<String?> _promptRename(BuildContext context, String current) {
    final TextEditingController field = TextEditingController(text: current);
    return showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('重命名歌单'),
        content: TextField(controller: field, autofocus: true),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(field.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirmDelete(BuildContext context, String name) async {
    final bool? answer = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('删除歌单'),
        content: Text('确定删除「' + name + '」？'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    return answer ?? false;
  }
}
