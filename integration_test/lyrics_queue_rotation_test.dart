/// 歌词 + 队列 + 横竖视口：
/// 下一首/上一首切换当前曲，引擎位置驱动逐行歌词，
/// 视口旋转后当前曲、队列与歌词状态不丢。
///
/// 说明：这里是模拟视口变化的状态保留验证；真机旋转/设备验收仍为 PENDING。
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

  testWidgets('队列切换与歌词同步在横竖视口下保持', (tester) async {
    await useFixtureSurface(tester, const Size(390, 844));

    final first = fixtureTrack(id: 'siren-1', title: '月光');
    final second = fixtureTrack(id: 'siren-2', title: '星尘');
    final gateway = FixtureSearchGateway(
      (request) async => fixturePage(<MediaItem>[first, second]),
    );
    final harness = FixtureHarness(
      gateway: gateway,
      tracks: <Track>[first, second],
    );
    addTearDown(harness.dispose);

    await tester.pumpWidget(FixtureApp(harness: harness));
    await tester.pumpAndSettle();
    await tapFixtureNav(tester, '播放');

    await tester.tap(
      find.byKey(const ValueKey<String>('fixture.playback.playAll')),
    );
    await tester.pumpAndSettle();

    expect(harness.playback.current?.key, first.key);
    expect(harness.playback.queue.items, hasLength(2));
    expect(harness.playback.queue.index, 0);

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

    expect(
      tester
          .widget<Text>(
            find.byKey(
              const ValueKey<String>('fixture.playback.lyricsActive'),
            ),
          )
          .data,
      '第二句',
    );

    // 下一首：队列索引与当前曲都走真实 PlaybackController/PlaybackQueue。
    await tester.tap(
      find.byKey(const ValueKey<String>('fixture.playback.next')),
    );
    await tester.pumpAndSettle();
    expect(harness.playback.current?.key, second.key);
    expect(harness.playback.queue.index, 1);
    expect(harness.engine.loads, hasLength(2));

    harness.engine.emit(
      const AudioEngineStatus(
        position: Duration(seconds: 11),
        duration: Duration(minutes: 3),
        playing: true,
        seekable: true,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    expect(
      tester
          .widget<Text>(
            find.byKey(
              const ValueKey<String>('fixture.playback.lyricsActive'),
            ),
          )
          .data,
      '第三句',
    );

    // 横屏：模拟 844x390 的物理视口，状态应完整保留。
    await tester.binding.setSurfaceSize(const Size(844, 390));
    await tester.pumpAndSettle();

    expect(harness.playback.current?.key, second.key);
    expect(harness.playback.queue.index, 1);
    expect(harness.playback.queue.items, hasLength(2));
    expect(
      tester
          .widget<Text>(
            find.byKey(
              const ValueKey<String>('fixture.playback.lyricsActive'),
            ),
          )
          .data,
      '第三句',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(
              const ValueKey<String>('fixture.playback.queueCount'),
            ),
          )
          .data,
      '队列：2 首',
    );

    // 转回竖屏，再退回上一首并验证首行歌词。
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpAndSettle();

    expect(harness.playback.current?.key, second.key);
    expect(harness.playback.queue.index, 1);

    await tester.tap(
      find.byKey(const ValueKey<String>('fixture.playback.previous')),
    );
    await tester.pumpAndSettle();
    expect(harness.playback.current?.key, first.key);
    expect(harness.playback.queue.index, 0);

    harness.engine.emit(
      const AudioEngineStatus(
        position: Duration(milliseconds: 500),
        duration: Duration(minutes: 3),
        playing: true,
        seekable: true,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    expect(
      tester
          .widget<Text>(
            find.byKey(
              const ValueKey<String>('fixture.playback.lyricsActive'),
            ),
          )
          .data,
      '第一句',
    );
  });
}
