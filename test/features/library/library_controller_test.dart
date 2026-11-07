import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/library/application/library_controller.dart';
import 'package:rhine_music_database/features/library/domain/library_state.dart';

import 'support/fakes.dart';

Account _account(
  MusicProvider provider, {
  String uid = 'u1',
  bool signedIn = true,
  Map<String, Object?> capabilities = const <String, Object?>{},
}) => Account(
  provider: provider,
  uid: signedIn ? uid : '',
  nickname: signedIn ? '测试用户' : '未登录',
  authenticated: signedIn,
  capabilities: capabilities,
);

Track _track(
  String id, {
  MusicProvider provider = MusicProvider.netease,
  String? title,
}) => Track(
  provider: provider.wire,
  id: id,
  title: title ?? '歌曲$id',
  artist: '测试歌手',
  album: '测试专辑',
);

Playlist _playlist(
  String id, {
  MusicProvider provider = MusicProvider.netease,
  String creatorId = 'u1',
  String title = '测试歌单',
  bool owned = false,
  bool special = false,
  Object? dirId,
  int trackCount = 0,
}) => Playlist(
  provider: provider.wire,
  id: id,
  title: title,
  creatorId: creatorId,
  trackCount: trackCount,
  extra: <String, Object?>{
    'owned': owned,
    'special': special,
    if (dirId != null) 'dirId': dirId,
  },
);

LibraryController _controller(
  FakeLibraryGateway gateway, {
  Account? account,
  void Function()? onAuthExpired,
  int autoFillTarget = 0,
}) {
  final controller = LibraryController(
    gateway: gateway,
    account: account ?? _account(MusicProvider.netease),
    autoFillTarget: autoFillTarget,
    onAuthExpired: onAuthExpired,
  );
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  group('LibraryController 加载与分页', () {
    test('initialize 加载喜欢列表并跨页去重', () async {
      final first = _track('1');
      final second = _track('2');
      final gateway = FakeLibraryGateway(
        liked: <MediaItem>[first, first, second],
      );
      final controller = _controller(gateway);

      await controller.initialize();

      expect(controller.state.section, LibrarySection.liked);
      final page = controller.state.pageOf(LibrarySection.liked);
      expect(page.items.length, 2);
      expect(page.loaded, isTrue);
      expect(page.more, isFalse);
      expect(controller.state.likedStatus(first), isTrue);
      expect(controller.state.likedStatus(_track('3')), isFalse);
    });

    test('loadMore 按 rawCount 推进游标且不重复', () async {
      final tracks = <MediaItem>[
        _track('1'),
        _track('2'),
        _track('3'),
        _track('4'),
        _track('5'),
      ];
      final gateway = FakeLibraryGateway(liked: tracks, pageSize: 2);
      final controller = _controller(gateway);

      await controller.initialize();
      expect(controller.state.pageOf(LibrarySection.liked).items.length, 2);
      expect(controller.state.canLoadMore, isTrue);

      await controller.loadMore();
      expect(controller.state.pageOf(LibrarySection.liked).items.length, 4);
      expect(controller.state.pageOf(LibrarySection.liked).cursor, 4);

      await controller.loadMore();
      expect(controller.state.pageOf(LibrarySection.liked).items.length, 5);
      expect(controller.state.pageOf(LibrarySection.liked).more, isFalse);
      expect(controller.state.canLoadMore, isFalse);
    });

    test('加载失败保留可重试错误，登录过期触发回调', () async {
      var expired = false;
      final gateway = FakeLibraryGateway()
        ..likedTracksError = const MusicFailure(
          kind: MusicFailureKind.authExpired,
          message: 'expired',
        );
      final controller = _controller(
        gateway,
        onAuthExpired: () => expired = true,
      );

      await controller.initialize();

      expect(expired, isTrue);
      expect(controller.state.error, '登录已失效，请重新登录');
      expect(controller.state.loading, isFalse);
      expect(controller.state.pageOf(LibrarySection.liked).loaded, isFalse);
    });

    test('未登录账号不请求个人库', () async {
      final gateway = FakeLibraryGateway();
      final controller = _controller(
        gateway,
        account: _account(MusicProvider.netease, signedIn: false),
      );

      await controller.initialize();

      expect(gateway.likedTracksCalls, 0);
      expect(controller.state.status, '请先登录后查看个人库');
      expect(controller.state.error, isEmpty);
    });
  });

  group('LibraryController 红心', () {
    test('乐观添加后按服务端结果确认', () async {
      final track = _track('1');
      final completer = Completer<bool>();
      final gateway = FakeLibraryGateway()
        ..setLikedHandler = (_, __, ___) => completer.future;
      final controller = _controller(gateway);
      await controller.initialize();

      final pending = controller.like(track);

      expect(controller.state.busy, isTrue);
      expect(
        controller.state.pageOf(LibrarySection.liked).items.map((e) => e.key),
        contains(track.key),
      );
      expect(controller.state.likedStates[track.key], isTrue);
      expect(controller.state.status, '正在同步红心…');

      completer.complete(true);
      expect(await pending, isTrue);
      expect(controller.state.busy, isFalse);
      expect(controller.state.status, '已加入喜欢');
      expect(gateway.setLikedCalls.single.liked, isTrue);
    });

    test('乐观取消后从列表移除', () async {
      final track = _track('1');
      final addCompleter = Completer<bool>();
      final gateway = FakeLibraryGateway()
        ..setLikedHandler = (_, __, ___) => addCompleter.future;
      final controller = _controller(gateway);
      await controller.initialize();

      final add = controller.like(track);
      addCompleter.complete(true);
      await add;
      expect(controller.state.likedStatus(track), isTrue);

      final removeCompleter = Completer<bool>();
      gateway.setLikedHandler = (_, __, ___) => removeCompleter.future;
      final remove = controller.like(track);

      expect(controller.state.pageOf(LibrarySection.liked).items, isEmpty);
      expect(controller.state.likedStates[track.key], isFalse);

      removeCompleter.complete(false);
      await remove;
      expect(controller.state.status, '已取消喜欢');
    });

    test('写入失败回滚乐观状态', () async {
      final track = _track('1');
      final gateway = FakeLibraryGateway()
        ..setLikedError = const MusicFailure(
          kind: MusicFailureKind.network,
          message: '网络错误',
        );
      final controller = _controller(gateway);
      await controller.initialize();

      expect(await controller.like(track), isFalse);
      expect(controller.state.pageOf(LibrarySection.liked).items, isEmpty);
      expect(controller.state.likedStates.containsKey(track.key), isFalse);
      expect(controller.state.error, '红心操作失败：网络错误');
      expect(controller.state.status, '红心操作失败，已回滚');
      expect(controller.state.busy, isFalse);
    });

    test('服务端最终状态与乐观值不一致时以服务端为准', () async {
      final track = _track('1');
      final gateway = FakeLibraryGateway()
        ..setLikedHandler = (_, __, ___) async => false;
      final controller = _controller(gateway);
      await controller.initialize();

      await controller.like(track);

      expect(controller.state.pageOf(LibrarySection.liked).items, isEmpty);
      expect(controller.state.likedStates[track.key], isFalse);
      expect(controller.state.status, '已取消喜欢');
    });

    test('只读平台与未登录平台拒绝红心且不发起写入', () async {
      final track = _track('1');
      final kugouGateway = FakeLibraryGateway();
      final kugou = _controller(
        kugouGateway,
        account: _account(MusicProvider.kugou),
      );
      expect(await kugou.like(track), isFalse);
      expect(kugou.state.status, '当前平台不支持红心');
      expect(kugouGateway.setLikedCalls, isEmpty);

      final guestGateway = FakeLibraryGateway();
      final guest = _controller(
        guestGateway,
        account: _account(MusicProvider.netease, signedIn: false),
      );
      expect(await guest.like(track), isFalse);
      expect(guest.state.status, '请先登录');
      expect(guestGateway.setLikedCalls, isEmpty);
    });
  });

  group('LibraryController 歌单 CRUD', () {
    test('创建歌单先校验名称，成功后插入我的歌单', () async {
      final gateway = FakeLibraryGateway();
      final controller = _controller(gateway);

      expect(await controller.createPlaylist('  新歌单  '), isTrue);

      expect(gateway.createCalls.single.name, '新歌单');
      final page = controller.state.pageOf(LibrarySection.myPlaylists);
      expect(page.items.single.title, '新歌单');
      expect(controller.state.status, '已创建歌单：新歌单');
    });

    test('QQ 歌单名称超过 20 字时不请求写入', () async {
      final gateway = FakeLibraryGateway();
      final controller = _controller(
        gateway,
        account: _account(MusicProvider.qq),
      );

      expect(await controller.createPlaylist('a' * 21), isFalse);
      expect(controller.state.status, '请输入 1–20 字歌单名称');
      expect(gateway.createCalls, isEmpty);
    });

    test('创建失败不插入本地歌单', () async {
      final gateway = FakeLibraryGateway()
        ..createPlaylistError = const MusicFailure(
          kind: MusicFailureKind.network,
          message: '网络错误',
        );
      final controller = _controller(gateway);
      await controller.initialize();

      expect(await controller.createPlaylist('新歌单'), isFalse);
      expect(
        controller.state.pageOf(LibrarySection.myPlaylists).items,
        isEmpty,
      );
      expect(controller.state.error, '创建歌单失败：网络错误');
      expect(controller.state.status, '创建歌单失败，未写入本地');
    });

    test('只能改名自己的非 special 歌单，失败回滚标题', () async {
      final own = _playlist('p1', owned: true);
      final gateway = FakeLibraryGateway(playlists: <MediaItem>[own])
        ..renamePlaylistError = const MusicFailure(
          kind: MusicFailureKind.network,
          message: '网络错误',
        );
      final controller = _controller(gateway);
      await controller.initialize();
      await controller.selectSection(LibrarySection.myPlaylists);

      expect(await controller.renamePlaylist(own, '新标题'), isFalse);
      expect(controller.state.pageOf(LibrarySection.myPlaylists).items.single.title, '测试歌单');
      expect(controller.state.error, '歌单改名失败：网络错误');
      expect(controller.state.status, '歌单改名失败，已回滚');

      final other = _playlist('p2', creatorId: 'u2');
      expect(await controller.renamePlaylist(other, '新标题'), isFalse);
      expect(controller.state.status, '只能修改自己创建的歌单');
      expect(gateway.renamePlaylistCalls, 1);

      final special = _playlist('p3', special: true);
      expect(await controller.renamePlaylist(special, '新标题'), isFalse);
      expect(controller.state.status, '只能修改自己创建的歌单');
    });

    test('删除自己的歌单，失败时恢复', () async {
      final playlist = _playlist('p1', owned: true);
      final gateway = FakeLibraryGateway(playlists: <MediaItem>[playlist]);
      final controller = _controller(gateway);
      await controller.initialize();
      await controller.selectSection(LibrarySection.myPlaylists);

      expect(await controller.deletePlaylist(playlist), isTrue);
      expect(controller.state.pageOf(LibrarySection.myPlaylists).items, isEmpty);
      expect(controller.state.status, '歌单已删除');

      final failing = _playlist('p2', owned: true);
      final failingGateway = FakeLibraryGateway(playlists: <MediaItem>[failing])
        ..deletePlaylistError = const MusicFailure(
          kind: MusicFailureKind.network,
          message: '网络错误',
        );
      final failingController = _controller(failingGateway);
      await failingController.initialize();
      await failingController.selectSection(LibrarySection.myPlaylists);

      expect(await failingController.deletePlaylist(failing), isFalse);
      expect(
        failingController.state.pageOf(LibrarySection.myPlaylists).items.single.key,
        failing.key,
      );
      expect(failingController.state.error, '删除歌单失败：网络错误');
      expect(failingController.state.status, '删除歌单失败，已回滚');
    });

    test('添加歌曲更新曲目数，失败回滚', () async {
      final playlist = _playlist('p1', owned: true);
      final track = _track('t1');
      final gateway = FakeLibraryGateway(playlists: <MediaItem>[playlist]);
      final controller = _controller(gateway);
      await controller.initialize();
      await controller.selectSection(LibrarySection.myPlaylists);

      expect(await controller.addTrack(playlist, track), isTrue);
      expect(
        controller.state.pageOf(LibrarySection.myPlaylists).items.single.trackCount,
        1,
      );
      expect(controller.state.status, '已添加到歌单：测试歌单');
      expect(gateway.addTrackCallsLog.single.track.key, track.key);

      final failingGateway = FakeLibraryGateway(playlists: <MediaItem>[playlist])
        ..addTrackError = const MusicFailure(
          kind: MusicFailureKind.network,
          message: '网络错误',
        );
      final failingController = _controller(failingGateway);
      await failingController.initialize();
      await failingController.selectSection(LibrarySection.myPlaylists);

      expect(await failingController.addTrack(playlist, track), isFalse);
      expect(
        failingController.state
            .pageOf(LibrarySection.myPlaylists)
            .items
            .single
            .trackCount,
        0,
      );
      expect(failingController.state.error, '添加歌曲失败：网络错误');
      expect(failingController.state.status, '添加歌曲失败，已回滚');
    });

    test('打开歌单后移除曲目并同步列表', () async {
      final playlist = _playlist('p1', owned: true, trackCount: 2);
      final first = _track('t1');
      final second = _track('t2');
      final gateway = FakeLibraryGateway(
        playlists: <MediaItem>[playlist],
        playlistTracks: <String, List<MediaItem>>{
          playlist.key: <MediaItem>[first, second],
        },
      );
      final controller = _controller(gateway);
      await controller.initialize();
      await controller.selectSection(LibrarySection.myPlaylists);
      await controller.openPlaylist(playlist);

      expect(
        controller.state.pageOf(LibrarySection.playlistTracks).items.length,
        2,
      );
      expect(await controller.removeTrack(playlist, first), isTrue);
      expect(
        controller.state.pageOf(LibrarySection.playlistTracks).items.single.key,
        second.key,
      );
      expect(controller.state.status, '已从歌单移除');
    });
  });

  group('LibraryController 账号切换与能力', () {
    test('切换平台重置分页并重新加载', () async {
      final gateway = FakeLibraryGateway(liked: <MediaItem>[_track('1')]);
      final controller = _controller(gateway);
      await controller.initialize();
      expect(controller.state.provider, MusicProvider.netease);

      await controller.updateAccount(_account(MusicProvider.qq, uid: 'u2'));

      expect(controller.state.provider, MusicProvider.qq);
      expect(controller.state.uid, 'u2');
      expect(controller.state.section, LibrarySection.liked);
      expect(controller.state.pageOf(LibrarySection.liked).items.length, 1);
      expect(gateway.likedTracksCalls, 2);
    });

    test('酷狗允许浏览但拒绝创建歌单', () async {
      final gateway = FakeLibraryGateway();
      final controller = _controller(
        gateway,
        account: _account(MusicProvider.kugou),
      );

      expect(await controller.createPlaylist('新歌单'), isFalse);
      expect(controller.state.status, '当前平台不支持创建歌单');
      expect(gateway.createCalls, isEmpty);
    });

    test('塞壬无需登录即可管理本地收藏与歌单', () async {
      final gateway = FakeLibraryGateway(
        liked: <MediaItem>[_track('1')],
      );
      final controller = _controller(
        gateway,
        account: _account(MusicProvider.siren, signedIn: false),
      );

      await controller.initialize();
      expect(controller.state.isSignedIn, isFalse);
      expect(controller.state.pageOf(LibrarySection.liked).items, hasLength(1));

      expect(await controller.like(_track('2')), isTrue);
      expect(await controller.createPlaylist('本地歌单'), isTrue);
      final created = controller.state
          .pageOf(LibrarySection.myPlaylists)
          .items
          .single as Playlist;
      expect(created.creatorId, 'siren-local');
      expect(await controller.renamePlaylist(created, '改名歌单'), isTrue);
      expect(
        controller.state.pageOf(LibrarySection.myPlaylists).items.single.title,
        '改名歌单',
      );
    });
  });
}
