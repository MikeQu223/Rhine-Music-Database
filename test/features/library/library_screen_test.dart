import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/library/application/library_controller.dart';
import 'package:rhine_music_database/features/library/presentation/library_screen.dart';

import 'support/fakes.dart';

Account _account({
  MusicProvider provider = MusicProvider.netease,
  bool signedIn = true,
}) => Account(
  provider: provider,
  uid: signedIn ? 'u1' : '',
  nickname: signedIn ? '测试用户' : '未登录',
  authenticated: signedIn,
);

Track _track(String id, {String? title}) => Track(
  provider: MusicProvider.netease.wire,
  id: id,
  title: title ?? '歌曲$id',
  artist: '测试歌手',
  album: '测试专辑',
);

Playlist _playlist(
  String id, {
  String title = '测试歌单',
  bool owned = false,
  bool special = false,
  int trackCount = 0,
}) => Playlist(
  provider: MusicProvider.netease.wire,
  id: id,
  title: title,
  creatorId: 'u1',
  trackCount: trackCount,
  extra: <String, Object?>{
    'owned': owned,
    'special': special,
  },
);

LibraryController _controller(FakeLibraryGateway gateway, {Account? account}) {
  final controller = LibraryController(
    gateway: gateway,
    account: account ?? _account(),
    autoFillTarget: 0,
  );
  addTearDown(controller.dispose);
  return controller;
}

Widget _app(LibraryController controller) => MaterialApp(
  theme: ThemeData(useMaterial3: true),
  home: LibraryScreen(controller: controller),
);

Future<void> _openPlaylists(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('library.tab.playlists')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('喜欢列表展示红心并可乐观取消', (tester) async {
    final first = _track('1');
    final second = _track('2', title: '第二首');
    final gateway = FakeLibraryGateway(liked: <MediaItem>[first, second]);
    final controller = _controller(gateway);

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('library.likes.item.' + first.key)), findsOneWidget);
    expect(find.byKey(Key('library.likes.item.' + second.key)), findsOneWidget);
    expect(find.byIcon(Icons.favorite), findsNWidgets(2));

    await tester.tap(find.byKey(Key('library.likes.toggle.' + first.key)));
    await tester.pump();
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);

    await tester.pumpAndSettle();
    expect(controller.state.status, '已取消喜欢');
    expect(gateway.setLikedCalls.single.liked, isFalse);
  });

  testWidgets('喜欢列表滚动分页并显示结束提示', (tester) async {
    final first = _track('1');
    final second = _track('2');
    final gateway = FakeLibraryGateway(
      liked: <MediaItem>[first, second],
      pageSize: 1,
    );
    final controller = _controller(gateway);

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();
    expect(find.byKey(Key('library.likes.item.' + second.key)), findsNothing);

    await tester.tap(find.byKey(const Key('library.likes.loadMore')));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('library.likes.item.' + second.key)), findsOneWidget);
    expect(find.byKey(const Key('library.likes.end')), findsOneWidget);
  });

  testWidgets('加载失败显示错误并可重试', (tester) async {
    final gateway = FakeLibraryGateway(liked: <MediaItem>[_track('1')])
      ..likedTracksError = const MusicFailure(
        kind: MusicFailureKind.network,
        message: '网络错误',
      );
    final controller = _controller(gateway);

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('library.likes.error')), findsOneWidget);
    expect(find.text('加载失败：网络错误'), findsOneWidget);

    gateway.likedTracksError = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('library.likes.item.1')), findsOneWidget);
    expect(controller.state.error, isEmpty);
  });

  testWidgets('未登录时提示登录且不请求个人库', (tester) async {
    final gateway = FakeLibraryGateway();
    final controller = _controller(gateway, account: _account(signedIn: false));

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();

    expect(find.text('请先登录'), findsOneWidget);
    expect(find.text('请先登录后查看个人库'), findsOneWidget);
    expect(gateway.likedTracksCalls, 0);
  });

  testWidgets('切换到我的歌单后可创建歌单', (tester) async {
    final gateway = FakeLibraryGateway();
    final controller = _controller(gateway);

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();
    await _openPlaylists(tester);

    expect(find.byKey(const Key('library.playlists.empty')), findsOneWidget);
    await tester.tap(find.byKey(const Key('library.playlists.create')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('library.playlist.name.dialog')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('library.playlist.name.field')),
      '  新歌单  ',
    );
    await tester.tap(find.byKey(const Key('library.playlist.name.confirm')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('library.playlists.item.netease:playlist:created-1')),
      findsOneWidget,
    );
    expect(find.text('已创建歌单：新歌单'), findsOneWidget);
    expect(gateway.createCalls.single.name, '新歌单');
  });

  testWidgets('歌单菜单改名后更新标题', (tester) async {
    final playlist = _playlist('p1', owned: true);
    final gateway = FakeLibraryGateway(playlists: <MediaItem>[playlist]);
    final controller = _controller(gateway);

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();
    await _openPlaylists(tester);

    await tester.tap(
      find.byKey(Key('library.playlists.menu.' + playlist.key)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('改名'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('library.playlist.name.field')),
      '新名字',
    );
    await tester.tap(find.byKey(const Key('library.playlist.name.confirm')));
    await tester.pumpAndSettle();

    expect(find.text('新名字'), findsOneWidget);
    expect(controller.state.status, '歌单已改名为：新名字');
    expect(gateway.renameCalls.single.name, '新名字');
  });

  testWidgets('歌单菜单删除需要确认', (tester) async {
    final playlist = _playlist('p1', owned: true);
    final gateway = FakeLibraryGateway(playlists: <MediaItem>[playlist]);
    final controller = _controller(gateway);

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();
    await _openPlaylists(tester);

    await tester.tap(
      find.byKey(Key('library.playlists.menu.' + playlist.key)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('library.playlist.delete.dialog')), findsOneWidget);

    await tester.tap(find.byKey(const Key('library.playlist.delete.confirm')));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('library.playlists.item.' + playlist.key)), findsNothing);
    expect(controller.state.status, '歌单已删除');
    expect(gateway.deleteCalls.single.playlist.key, playlist.key);
  });

  testWidgets('只读平台不显示创建与编辑入口', (tester) async {
    final playlist = _playlist('p1');
    final gateway = FakeLibraryGateway(playlists: <MediaItem>[playlist]);
    final controller = _controller(
      gateway,
      account: _account(provider: MusicProvider.kugou),
    );

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();
    await _openPlaylists(tester);

    expect(find.byKey(const Key('library.playlists.item.' + playlist.key)), findsOneWidget);
    expect(find.byKey(const Key('library.playlists.create')), findsNothing);
    expect(find.byKey(Key('library.playlists.menu.' + playlist.key)), findsNothing);
  });

  testWidgets('打开歌单可移除曲目', (tester) async {
    final playlist = _playlist('p1', owned: true, trackCount: 1);
    final track = _track('t1');
    final gateway = FakeLibraryGateway(
      playlists: <MediaItem>[playlist],
      playlistTracks: <String, List<MediaItem>>{
        playlist.key: <MediaItem>[track],
      },
    );
    final controller = _controller(gateway);

    await tester.pumpWidget(_app(controller));
    await tester.pumpAndSettle();
    await _openPlaylists(tester);
    await tester.tap(find.byKey(Key('library.playlists.item.' + playlist.key)));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('library.playlistTracks.item.' + track.key)), findsOneWidget);
    await tester.tap(find.byKey(Key('library.playlistTracks.remove.' + track.key)));
    await tester.pumpAndSettle();

    expect(find.byKey(Key('library.playlistTracks.item.' + track.key)), findsNothing);
    expect(controller.state.status, '已从歌单移除');
  });
}
