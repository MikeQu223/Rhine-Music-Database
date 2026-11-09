/// 歌词状态机：拉取、空态、错误、同步、双行跳转与来源。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/lyrics/lyrics.dart';
import 'package:rhine_music_database/features/playback/preferences_store.dart';

import '../queue/support/queue_fakes.dart';
import 'support/lyrics_fakes.dart';

void main() {
  test('拉取成功后进入 ready 并保留文档', () async {
    final repository = FakeLyricsRepository(document: simpleDocument());
    final controller = LyricsController(repository: repository);
    final track = makeTrack('s1');

    await controller.load(track);

    expect(controller.status, LyricsStatus.ready);
    expect(controller.track?.id, 's1');
    expect(controller.lines.length, 3);
    expect(controller.hasTiming, isTrue);
    expect(controller.activeIndex, isNull);
    expect(controller.statusMessage, isEmpty);
    expect(repository.calls, 1);
  });

  test('空文档进入 empty 并展示纯音乐文案', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: makeDocument()),
    );

    await controller.load(makeTrack('s1'));

    expect(controller.status, LyricsStatus.empty);
    expect(controller.statusMessage, '暂无歌词 / 纯音乐');
  });

  test('只有纯文本时进入 plain 并提示无时间信息', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(
        document: makeDocument(plainText: '没有时间轴的歌词'),
      ),
    );

    await controller.load(makeTrack('s1'));

    expect(controller.status, LyricsStatus.plain);
    expect(controller.plainText, '没有时间轴的歌词');
    expect(controller.statusMessage, '此歌词没有时间信息');
  });

  test('MusicFailure 的文案直接展示并可重试', () async {
    final repository = FakeLyricsRepository(
      failure: const MusicFailure(
        kind: MusicFailureKind.network,
        message: '网络连接失败，请检查网络后重试',
      ),
    );
    final controller = LyricsController(repository: repository);

    await controller.load(makeTrack('s1'));
    expect(controller.status, LyricsStatus.error);
    expect(controller.statusMessage, '网络连接失败，请检查网络后重试');

    repository.failure = null;
    repository.document = simpleDocument();
    await controller.retry();

    expect(controller.status, LyricsStatus.ready);
    expect(repository.calls, 2);
  });

  test('非 MusicFailure 统一回落到可点击重试文案', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(failure: StateError('bad')),
    );

    await controller.load(makeTrack('s1'));

    expect(controller.status, LyricsStatus.error);
    expect(controller.statusMessage, '歌词暂不可用，点击重试');
  });

  test('切歌后迟到响应不会覆盖新曲歌词', () async {
    final repository = DeferredLyricsRepository();
    final controller = LyricsController(repository: repository);

    final first = controller.load(makeTrack('a'));
    final second = controller.load(makeTrack('b'));
    repository.completers[1].complete(simpleDocument());
    await second;
    expect(controller.track?.id, 'b');
    expect(controller.status, LyricsStatus.ready);

    repository.completers[0].complete(makeDocument(plainText: '旧歌词'));
    await first;
    expect(controller.track?.id, 'b');
    expect(controller.lines.length, 3);
  });

  test('sync 只在行号变化时通知，并支持负位置', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
    );
    await controller.load(makeTrack('s1'));
    var notifications = 0;
    controller.addListener(() => notifications++);

    controller.sync(const Duration(seconds: 4));
    expect(controller.activeIndex, 0);
    expect(controller.activeText, '第一句');

    controller.sync(const Duration(seconds: 4, milliseconds: 500));
    expect(notifications, 1);

    controller.sync(const Duration(seconds: 5));
    expect(controller.activeIndex, 1);
    expect(controller.activeTranslation, 'second line');
    expect(notifications, 2);

    controller.sync(const Duration(seconds: 11));
    expect(controller.activeIndex, 2);

    controller.sync(const Duration(seconds: -1));
    expect(controller.activeIndex, isNull);
  });

  test('文档 offset 与用户偏移都参与行号计算', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument(offsetMs: 2000)),
    );
    await controller.load(makeTrack('s1'));

    controller.sync(const Duration(seconds: 3));
    expect(controller.activeIndex, 1);

    controller.adjustOffset(const Duration(seconds: 5));
    expect(controller.activeIndex, 2);

    controller.resetOffset();
    expect(controller.activeIndex, 1);
  });

  test('点击某句返回扣掉两层偏移的绝对位置', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument(offsetMs: 2000)),
    );
    await controller.load(makeTrack('s1'));
    controller.adjustOffset(const Duration(seconds: 1));

    expect(
      controller.seekPositionForLine(1),
      const Duration(milliseconds: 2000),
    );
    expect(
      controller.seekPositionForLine(0),
      Duration.zero,
    );
    expect(controller.seekPositionForLine(3), isNull);
    expect(controller.seekPositionForActiveLine(), isNull);
  });

  test('切换来源会按来源重新请求并保留缓存副本', () async {
    final repository = FakeLyricsRepository(document: simpleDocument());
    final preferences = MemoryPreferencesStore();
    final controller = LyricsController(
      repository: repository,
      preferences: preferences,
    );
    final track = makeTrack('s1');

    await controller.load(track);
    expect(repository.sources.single, isNull);
    expect(controller.source, 'auto');

    await controller.selectSource('qq');

    expect(controller.source, 'qq');
    expect(repository.sources.last, 'qq');
    expect(repository.calls, 2);
    expect(controller.cachedKeys, contains('netease:s1'));
  });

  test('来源默认 auto，非法来源被忽略', () async {
    final repository = FakeLyricsRepository(document: simpleDocument());
    final controller = LyricsController(repository: repository);
    final track = makeTrack('s1');

    await controller.load(track);
    expect(controller.source, 'auto');
    expect(controller.sourceFor(track), 'auto');

    await controller.selectSource('spotify');
    expect(controller.source, 'auto');
    expect(repository.calls, 1);

    await controller.selectSource('qq');
    expect(controller.source, 'qq');
    expect(repository.sources.last, 'qq');

    await controller.selectSource('auto');
    expect(controller.source, 'auto');
    expect(repository.sources.last, isNull);
  });

  test('同一曲目 retry 失败时回退缓存并保留文档与单曲偏移', () async {
    final repository = FakeLyricsRepository(document: simpleDocument());
    final controller = LyricsController(repository: repository);
    final track = makeTrack('s1');
    await controller.load(track);
    final cached = controller.document;
    controller.adjustOffset(const Duration(seconds: 2));
    controller.sync(const Duration(seconds: 3));
    expect(controller.activeIndex, 1);

    repository.failure = StateError('bad');
    await controller.load(track, retry: true);

    // retry 失败但仍有缓存时必须回退旧歌词：保持 ready，而不是把唯一副本丢成 error。
    expect(controller.status, LyricsStatus.ready);
    expect(controller.errorMessage, isNull);
    expect(controller.statusMessage, isEmpty);
    expect(controller.document, same(cached));
    expect(controller.lines.first.text, '第一句');
    expect(controller.cachedKeys, contains('netease:s1'));
    expect(repository.calls, 2);

    // 偏移保持：行号与点击跳转仍按 2s 单曲偏移换算。
    expect(controller.offset, const Duration(seconds: 2));
    expect(controller.activeIndex, 1);
    expect(
      controller.seekPositionForLine(1),
      const Duration(seconds: 3),
    );

    // 真正重试成功后新文档取代缓存，且单曲偏移不被重置。
    repository.failure = null;
    repository.document = makeDocument(
      lines: <LyricLine>[makeLine(0, text: '新第一句')],
    );
    await controller.load(track, retry: true);
    expect(controller.status, LyricsStatus.ready);
    expect(controller.lines.single.text, '新第一句');
    expect(controller.offset, const Duration(seconds: 2));
    expect(repository.calls, 3);
  });

  test('空错误文案回落到默认提示', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(
        failure: const MusicFailure(
          kind: MusicFailureKind.network,
          message: '   ',
        ),
      ),
    );

    await controller.load(makeTrack('s1'));

    expect(controller.status, LyricsStatus.error);
    expect(controller.statusMessage, '歌词暂不可用，点击重试');
  });

  test('dispose 后不再通知', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
    );
    await controller.load(makeTrack('s1'));
    var notifications = 0;
    controller.addListener(() => notifications++);

    controller.dispose();
    await controller.load(makeTrack('s2'));

    expect(notifications, 0);
  });

  test('同一曲目再次 load 不重复请求', () async {
    final repository = FakeLyricsRepository(document: simpleDocument());
    final controller = LyricsController(repository: repository);
    final track = makeTrack('s1');

    await controller.load(track);
    await controller.load(track);

    expect(repository.calls, 1);
  });

  test('clear 回到 idle 并丢弃当前文档', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
    );
    await controller.load(makeTrack('s1'));
    controller.sync(const Duration(seconds: 6));
    expect(controller.activeIndex, 1);

    controller.clear();

    expect(controller.status, LyricsStatus.idle);
    expect(controller.track, isNull);
    expect(controller.document, isNull);
    expect(controller.activeIndex, isNull);
    expect(controller.statusMessage, isEmpty);
  });

  test('缓存命中会让更早的在途请求失效', () async {
    final docB = makeDocument(
      lines: <LyricLine>[makeLine(0, text: 'B1')],
    );
    final repository = FakeLyricsRepository(document: docB);
    final controller = LyricsController(repository: repository);
    final trackB = makeTrack('b');
    final trackA = makeTrack('a');

    await controller.load(trackB);
    final completer = Completer<LyricDocument?>();
    repository.onFetch = (track, source) => completer.future;
    final pending = controller.load(trackA);
    await Future<void>.delayed(Duration.zero);

    await controller.load(trackB);
    expect(controller.track?.id, 'b');

    completer.complete(
      makeDocument(lines: <LyricLine>[makeLine(0, text: 'A1')]),
    );
    await pending;

    expect(controller.track?.id, 'b');
    expect(controller.lines.single.text, 'B1');
  });

  test('来源切换失败时回退到缓存歌词', () async {
    final repository = FakeLyricsRepository(document: simpleDocument());
    final controller = LyricsController(repository: repository);
    final track = makeTrack('s1');
    await controller.load(track);

    repository.failure = const MusicFailure(
      kind: MusicFailureKind.network,
      message: '来源不可用',
    );
    await controller.selectSource('qq');

    expect(controller.status, LyricsStatus.ready);
    expect(controller.lines.first.text, '第一句');
    expect(controller.source, 'qq');
    expect(repository.calls, 2);
  });

  test('请求来源不会被记作文档来源', () async {
    final repository = FakeLyricsRepository(document: simpleDocument());
    final controller = LyricsController(repository: repository);
    final track = makeTrack('s1');
    await controller.load(track);

    await controller.selectSource('qq');
    controller.clear();
    await controller.load(track);

    // 文档仍是 netease，qq 请求不应命中缓存而应重新拉取。
    expect(repository.calls, 3);
    expect(repository.sources.last, 'qq');
  });

  test('全局偏移为 NaN 时回落到零', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: MemoryPreferencesStore(<String, Object?>{
        LyricsController.globalOffsetKey: 'NaN',
      }),
    );
    await controller.load(makeTrack('s1'));

    expect(controller.globalOffset, Duration.zero);
    expect(controller.offset, Duration.zero);
  });
}
