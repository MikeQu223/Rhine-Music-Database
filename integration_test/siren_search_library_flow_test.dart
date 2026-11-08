/// 塞壬主闭环：
/// 检索 -> 详情 -> 本地喜欢/歌单 -> 播放请求 -> 歌词同步。
///
/// 只使用 fixture 端口：没有网络、没有 Node/桥接、没有真实账号与音频插件。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/playback.dart';

import 'support/fixture_app.dart';
import 'support/fixtures.dart';
import 'support/test_actions.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('塞壬检索到歌词的完整本地闭环', (tester) async {
    await useFixtureSurface(tester, const Size(390, 844));

    final first = fixtureTrack(id: 'siren-1', title: '月光');
    final second = fixtureTrack(id: 'siren-2', title: '星尘');
    final gateway = FixtureSearchGateway((request) async {
      expect(request.provider, MusicProvider.siren);
      expect(request.kind, MediaKind.song);
      expect(request.offset, 0);
      return fixturePage(<MediaItem>[first, second]);
    });
    final harness = FixtureHarness(
      gateway: gateway,
      tracks: <Track>[first, second],
    );
    addTearDown(harness.dispose);
    await harness.collections.load();

    await tester.pumpWidget(FixtureApp(harness: harness));
    await tester.pumpAndSettle();

    // 本地收藏闭环先创建一个空歌单。
    await tapFixtureNav(tester, '收藏');
    await tester.enterText(
      find.byKey(const ValueKey<String>('fixture.collections.playlistName')),
      '夜航',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('fixture.collections.create')),
    );
    await tester.pumpAndSettle();

    expect(harness.collections.playlists, hasLength(1));
    final playlist = harness.collections.playlists.single;
    expect(playlist.name, '夜航');
    expect(playlist.trackCount, 0);

    // 检索只向 fixture 网关发请求，并渲染塞壬结果。
    await tapFixtureNav(tester, '检索');
    await tester.enterText(
      find.byKey(const ValueKey<String>('search.field')),
      '月光',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('search.submit')),
    );
    await tester.pumpAndSettle();

    expect(gateway.requests, hasLength(1));
    expect(gateway.requests.single.query, '月光');
    expect(
      find.byKey(ValueKey<String>('search.item.' + first.key)),
      findsOneWidget,
    );

    // 打开详情，喜欢与加歌单都落到真实 SirenCollectionController。
    await tester.tap(
      find.byKey(ValueKey<String>('search.item.' + first.key)),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('detail-play-all')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('detail-like')),
    );
    await tester.pumpAndSettle();
    expect(harness.collections.isLiked(first.id), isTrue);
    expect(harness.collectionsStore.saved?.isLiked(first.id), isTrue);

    await tester.tap(
      find.byKey(const ValueKey<String>('detail-add-playlist')),
    );
    await tester.pumpAndSettle();
    final savedPlaylist = harness.collections.playlists
        .firstWhere((entry) => entry.id == playlist.id);
    expect(savedPlaylist.trackIds, contains(first.id));

    // 播放全部只产生 AudioEngine.load 请求，不触碰真实播放器。
    await tester.tap(
      find.byKey(const ValueKey<String>('detail-play-all')),
    );
    await tester.pumpAndSettle();

    expect(harness.resolver.resolved.single.key, first.key);
    expect(harness.engine.loads, hasLength(1));
    expect(
      harness.engine.loads.single.url,
      'https://cdn.example.com/fixture.mp3',
    );
    expect(harness.playback.current?.key, first.key);
    expect(harness.playback.queue.items, hasLength(2));

    // 回到测试壳，手动推送播放器位置，验证歌词与翻译同步。
    await tester.tap(
      find.byKey(const ValueKey<String>('detail-back')),
    );
    await tester.pumpAndSettle();
    await tapFixtureNav(tester, '播放');

    harness.engine.emit(
      const AudioEngineStatus(
        position: Duration(seconds: 6),
        duration: Duration(minutes: 3),
        playing: true,
        seekable: true,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    final active = tester.widget<Text>(
      find.byKey(
        const ValueKey<String>('fixture.playback.lyricsActive'),
      ),
    );
    final translation = tester.widget<Text>(
      find.byKey(
        const ValueKey<String>('fixture.playback.lyricsTranslation'),
      ),
    );
    expect(active.data, '第二句');
    expect(translation.data, 'second line');

    // 本闭环没有消耗任何真实平台账号或网络。
    expect(
      gateway.requests.every(
        (request) => request.provider == MusicProvider.siren,
      ),
      isTrue,
    );
  });
}
