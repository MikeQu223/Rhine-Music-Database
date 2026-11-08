/// 详情页红心：非 Siren 必须回到组合根唯一的 LibraryController。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_detail_actions.dart';
import 'package:rhine_music_database/app/app_media_actions.dart';
import 'package:rhine_music_database/app/app_router.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/content/content.dart';
import 'package:rhine_music_database/features/library/application/library_controller.dart';
import 'package:rhine_music_database/features/playback/playback.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

import '../features/library/support/fakes.dart';
import '../features/playback/support/playback_fakes.dart';

const Account _signedIn = Account(
  provider: MusicProvider.netease,
  uid: 'u1',
  nickname: 'tester',
  authenticated: true,
);

Track _track(String id, {String provider = 'netease'}) =>
    Track(provider: provider, id: id, title: 'Track ' + id);

class _MemoryLocalCollectionsStore implements LocalCollectionsStore {
  LocalCollections? value;
  final List<LocalCollections> saves = <LocalCollections>[];

  @override
  Future<LocalCollections?> load(MusicProvider provider) async => value;

  @override
  Future<void> save(LocalCollections collections) async {
    value = collections;
    saves.add(collections);
  }
}

class _Harness {
  _Harness({List<MediaItem> liked = const <MediaItem>[]}) {
    gateway = FakeLibraryGateway(liked: liked);
    library = LibraryController(gateway: gateway, account: _signedIn);
    playback = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: FakePlaybackResolver(),
    );
    queue = PlaybackQueueController();
    sirenStore = _MemoryLocalCollectionsStore();
    siren = SirenCollectionController(store: sirenStore);
    actions = AppMediaActions(
      playback: playback,
      queue: queue,
      detailRepository: () => throw StateError('detail repository unused'),
      library: () => gateway,
      libraryController: () => library,
      siren: siren,
      account: () => _signedIn,
      router: AppRouter(navigatorKey: GlobalKey<NavigatorState>()),
      onAddToPlaylist: (MediaItem item, Track track) async {},
      clipboard: (String text) async {},
      setSubscribed: (MediaItem item, bool subscribed) async {},
    );
  }

  late final FakeLibraryGateway gateway;
  late final LibraryController library;
  late final PlaybackController playback;
  late final PlaybackQueueController queue;
  late final SirenCollectionController siren;
  late final _MemoryLocalCollectionsStore sirenStore;
  late final AppMediaActions actions;

  void dispose() {
    library.dispose();
    playback.dispose();
    queue.dispose();
    siren.dispose();
  }
}

void main() {
  test('详情红心走同一 LibraryController：先乐观更新，再按传入 detail 曲目提交', () async {
    final _Harness harness = _Harness(liked: <MediaItem>[_track('detail-1')]);
    addTearDown(harness.dispose);
    await harness.library.initialize();

    final Track detailTrack = _track('detail-1');
    final Track playingTrack = _track('playing-1');
    await harness.playback.play(playingTrack);

    final ContentDetailController detail = ContentDetailController(
      item: detailTrack,
      liked: true,
      actions: AppContentDetailActions(harness.actions),
    );
    addTearDown(detail.dispose);

    final Completer<bool> write = Completer<bool>();
    harness.gateway.setLikedHandler = (
      Account account,
      Track track,
      bool liked,
    ) {
      expect(account.uid, 'u1');
      expect(track.key, detailTrack.key);
      expect(liked, isFalse);
      return write.future;
    };

    final Future<void> pending = detail.toggleLike();
    expect(detail.liked, isFalse);
    expect(harness.library.state.busy, isTrue);
    expect(harness.library.state.likedStatus(detailTrack), isFalse);
    expect(harness.library.state.status, '正在同步红心…');
    expect(harness.gateway.setLikedCalls.single.track.key, detailTrack.key);
    expect(harness.playback.current?.key, playingTrack.key);

    write.complete(false);
    await pending;

    expect(harness.library.state.busy, isFalse);
    expect(harness.library.state.likedStatus(detailTrack), isFalse);
    expect(detail.liked, isFalse);
    expect(harness.playback.current?.key, playingTrack.key);
  });

  test('详情红心失败由 LibraryController 回滚，并向详情页抛出可见 MusicFailure', () async {
    final _Harness harness = _Harness();
    addTearDown(harness.dispose);
    await harness.library.initialize();

    final Track detailTrack = _track('detail-1');
    final ContentDetailController detail = ContentDetailController(
      item: detailTrack,
      actions: AppContentDetailActions(harness.actions),
    );
    addTearDown(detail.dispose);

    harness.gateway.setLikedError = StateError('offline');

    await detail.toggleLike();

    expect(detail.liked, isFalse);
    expect(detail.status, contains('喜欢失败'));
    expect(harness.library.state.busy, isFalse);
    expect(harness.library.state.likedStatus(detailTrack), isFalse);
    expect(harness.library.state.error, contains('红心操作失败'));

    await expectLater(
      harness.actions.toggleLiked(detailTrack, liked: true),
      throwsA(
        isA<MusicFailure>().having(
          (MusicFailure failure) => failure.message,
          'message',
          contains('红心操作失败'),
        ),
      ),
    );
  });

  test('目标布尔为当前 liked 的反面，不误操作当前播放曲目', () async {
    final _Harness harness = _Harness(liked: <MediaItem>[_track('detail-1')]);
    addTearDown(harness.dispose);
    await harness.library.initialize();

    final Track detailTrack = _track('detail-1');
    final Track playingTrack = _track('playing-1');
    await harness.playback.play(playingTrack);

    await harness.actions.toggleLiked(detailTrack, liked: false);

    expect(harness.gateway.setLikedCalls.single.track.key, detailTrack.key);
    expect(harness.gateway.setLikedCalls.single.liked, isFalse);
    expect(harness.library.state.likedStatus(detailTrack), isFalse);
    expect(harness.playback.current?.key, playingTrack.key);
  });

  test('liked 未知时拒绝写入并给出可见失败，不默认 false', () async {
    final _Harness harness = _Harness();
    addTearDown(harness.dispose);

    final Track detailTrack = _track('detail-1');
    final ContentDetailController detail = ContentDetailController(
      item: detailTrack,
      actions: AppContentDetailActions(harness.actions),
    );
    addTearDown(detail.dispose);

    await detail.toggleLike();

    expect(detail.liked, isFalse);
    expect(detail.status, contains('喜欢状态尚未同步'));
    expect(harness.gateway.setLikedCalls, isEmpty);
    expect(harness.library.state.busy, isFalse);
  });

  test('Siren false 只走 SirenCollectionController 并给出可见失败，不触碰资料库', () async {
    final _Harness harness = _Harness();
    addTearDown(harness.dispose);

    final Track sirenTrack = _track('', provider: MusicProvider.siren.wire);
    final ContentDetailController detail = ContentDetailController(
      item: sirenTrack,
      actions: AppContentDetailActions(harness.actions),
    );
    addTearDown(detail.dispose);

    await detail.toggleLike();

    expect(detail.liked, isFalse);
    expect(detail.status, '喜欢失败：塞壬收藏保存失败，请重试');
    expect(harness.siren.loaded, isTrue);
    expect(harness.siren.failure, isNull);
    expect(harness.gateway.setLikedCalls, isEmpty);
  });

  test('Siren true 只写本地收藏，不触碰资料库', () async {
    final _Harness harness = _Harness();
    addTearDown(harness.dispose);

    final Track sirenTrack = _track('siren-1', provider: MusicProvider.siren.wire);
    final ContentDetailController detail = ContentDetailController(
      item: sirenTrack,
      actions: AppContentDetailActions(harness.actions),
    );
    addTearDown(detail.dispose);

    await detail.toggleLike();

    expect(detail.liked, isTrue);
    expect(harness.siren.isLiked('siren-1'), isTrue);
    expect(harness.sirenStore.saves, hasLength(1));
    expect(harness.gateway.setLikedCalls, isEmpty);
  });
}
