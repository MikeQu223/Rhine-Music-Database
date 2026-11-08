/// 播放状态机：加载、暂停、seek、音质、试听、恢复、队列续播与会话。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/playback.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

import '../queue/support/queue_fakes.dart';
import 'support/playback_fakes.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('播放成功后加载直链、展示音质并写入历史', () async {
    final engine = FakeAudioEngine();
    final resolver = FakePlaybackResolver();
    final preferences = MemoryPreferencesStore();
    final history = JsonPlaybackHistoryStore(preferences);
    final controller = PlaybackController(
      engine: engine,
      resolver: resolver,
      preferences: preferences,
      history: history,
    );

    await controller.play(makeTrack('s1'));
    await settle();

    expect(controller.current?.id, 's1');
    expect(controller.loading, isFalse);
    expect(controller.failed, isFalse);
    expect(controller.status, contains('正在播放：'));
    expect(controller.actualQuality, '高品质');
    expect(engine.loads.single.url, defaultPlaybackSource.url);
    expect(engine.loads.single.initialPosition, Duration.zero);
    expect(engine.loads.single.startPaused, isFalse);
    expect(resolver.qualities.single, AudioQuality.exhigh);
    expect(history.read().single.id, 's1');
  });

  test('解析结果没有地址时给出可重试提示且不加载引擎', () async {
    final engine = FakeAudioEngine();
    final resolver = FakePlaybackResolver(source: const PlaybackSource(url: ''));
    final controller = PlaybackController(engine: engine, resolver: resolver);

    await controller.play(makeTrack('s1'));

    expect(controller.failed, isTrue);
    expect(controller.loading, isFalse);
    expect(controller.status, '此歌曲暂无可用音源，请检查登录和歌曲权限');
    expect(engine.loads, isEmpty);
  });

  test('解析抛 MusicFailure 时展示其文案', () async {
    final resolver = FakePlaybackResolver(
      failure: const MusicFailure(
        kind: MusicFailureKind.loginExpired,
        message: '登录已过期，请重新登录',
      ),
    );
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: resolver,
    );

    await controller.play(makeTrack('s1'));

    expect(controller.failed, isTrue);
    expect(controller.status, '登录已过期，请重新登录');
  });

  test('引擎加载失败归类为音频地址不可用', () async {
    final engine = FakeAudioEngine()..loadFailure = StateError('decode');
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );

    await controller.play(makeTrack('s1'));

    expect(controller.failed, isTrue);
    expect(controller.status, '音频地址不可用');
  });

  test('toggle 根据播放状态暂停或继续', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(makeTrack('1'));
    engine.emitSnapshot(
      playing: true,
      position: const Duration(seconds: 10),
      duration: const Duration(seconds: 200),
      seekable: true,
    );
    await settle();
    expect(controller.playing, isTrue);

    await controller.toggle();
    expect(engine.pauseCalls, 1);
    expect(controller.playing, isFalse);

    await controller.toggle();
    expect(engine.playCalls, 1);
    expect(controller.playing, isTrue);
  });

  test('seekFraction 按比例夹取到 0..1 并调用引擎', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(makeTrack('1'));
    engine.emitSnapshot(
      duration: const Duration(seconds: 200),
      seekable: true,
      playing: true,
    );
    await settle();

    await controller.seekFraction(0.5);
    await controller.seekFraction(-1);
    await controller.seekFraction(3);

    expect(engine.seeks, <Duration>[
      const Duration(seconds: 100),
      Duration.zero,
      const Duration(seconds: 200),
    ]);
  });

  test('不可 seek 时忽略 seekFraction', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(makeTrack('1'));
    engine.emitSnapshot(duration: const Duration(seconds: 200), seekable: false);
    await settle();

    await controller.seekFraction(0.5);

    expect(engine.seeks, isEmpty);
  });

  test('切换音质保存偏好、保留位置与暂停意图并重新加载', () async {
    final engine = FakeAudioEngine();
    final resolver = FakePlaybackResolver();
    final preferences = MemoryPreferencesStore();
    final controller = PlaybackController(
      engine: engine,
      resolver: resolver,
      preferences: preferences,
    );
    await controller.play(makeTrack('1'));
    engine.emitSnapshot(
      playing: false,
      position: const Duration(seconds: 30),
      duration: const Duration(seconds: 200),
      seekable: true,
    );
    await settle();

    await controller.setQuality(AudioQuality.lossless);

    expect(preferences.getString('quality'), 'lossless');
    expect(controller.quality, AudioQuality.lossless);
    expect(engine.loads.length, 2);
    expect(engine.loads.last.initialPosition, const Duration(seconds: 30));
    expect(engine.loads.last.startPaused, isTrue);
    expect(resolver.qualities.last, AudioQuality.lossless);
    expect(controller.loading, isFalse);
    expect(controller.failed, isFalse);
  });

  test('非法档位与重复档位被忽略', () async {
    final engine = FakeAudioEngine();
    final preferences = MemoryPreferencesStore();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
      preferences: preferences,
    );
    await controller.play(makeTrack('1'));

    await controller.setQuality(AudioQuality.ape);
    expect(engine.loads.length, 1);
    expect(controller.quality, AudioQuality.exhigh);

    await controller.setQuality(AudioQuality.exhigh);
    expect(engine.loads.length, 1);
    expect(preferences.getString('quality'), isNull);
  });

  test('试听音源标注为试听片段', () async {
    final resolver = FakePlaybackResolver(
      source: sourceWith(raw: <String, Object?>{
        'freeTrialInfo': <String, Object?>{'start': 0, 'end': 30},
      }),
    );
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: resolver,
    );

    await controller.play(makeTrack('1'));
    await settle();

    expect(controller.trial, isTrue);
    expect(controller.actualQuality, isEmpty);
    expect(controller.status, '当前音源为试听片段');
  });

  test('QQ 试听会把 preview 透传给解析器', () async {
    final resolver = FakePlaybackResolver();
    final queue = PlaybackQueue(provider: MusicProvider.qq);
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: resolver,
      queue: queue,
    );

    await controller.play(
      makeTrack('q1', provider: MusicProvider.qq),
      preview: true,
    );

    expect(resolver.previews.single, isTrue);
    expect(controller.previewRequested, isTrue);
    expect(controller.trial, isTrue);
  });

  test('播完自动切下一首', () async {
    final engine = FakeAudioEngine();
    final queue = PlaybackQueue();
    queue.replace(
      <Object?>[makeTrack('a'), makeTrack('b')],
      selected: makeTrack('a'),
    );
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
      queue: queue,
    );
    await controller.play(makeTrack('a'));
    await settle();

    engine.emitSnapshot(playing: true);
    await settle();
    engine.emitSnapshot(completed: true);
    await settle();
    await settle();

    expect(controller.current?.id, 'b');
    expect(engine.loads.length, 2);
    expect(engine.loads.last.url, defaultPlaybackSource.url);
  });

  test('顺序播放到底后提示队列已播放完且保留当前曲', () async {
    final engine = FakeAudioEngine();
    final queue = PlaybackQueue(mode: PlaybackMode.off);
    queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
      queue: queue,
    );
    await controller.play(makeTrack('a'));
    await settle();

    engine.emitSnapshot(playing: true);
    await settle();
    engine.emitSnapshot(completed: true);
    await settle();

    expect(controller.status, '队列已播放完');
    expect(controller.current?.id, 'a');
    expect(controller.sessionState().requested, isFalse);
    expect(engine.loads.length, 1);
  });

  test('播放错误最多自动恢复两次，之后失败', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
      recoveryDelays: const <Duration>[Duration.zero, Duration.zero],
    );
    await controller.play(makeTrack('1'));

    engine.emitSnapshot(error: 'decode-1');
    await settle();
    await settle();
    expect(controller.recoveryAttempts, 1);
    expect(engine.loads.length, 2);
    expect(controller.failed, isFalse);

    engine.emitSnapshot(error: 'decode-2');
    await settle();
    await settle();
    expect(controller.recoveryAttempts, 2);
    expect(engine.loads.length, 3);

    engine.emitSnapshot(error: 'decode-3');
    await settle();
    expect(controller.failed, isTrue);
    expect(controller.status, '音频地址不可用');
    expect(engine.loads.length, 3);
  });

  test('不可恢复的错误直接失败', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(makeTrack('1'));

    engine.emitSnapshot(error: 'fatal', recoverable: false);
    await settle();

    expect(controller.failed, isTrue);
    expect(controller.recoveryAttempts, 0);
  });

  test('stop 清空当前曲与队列，保留偏好', () async {
    final engine = FakeAudioEngine();
    final preferences = MemoryPreferencesStore();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
      preferences: preferences,
    );
    await controller.play(makeTrack('1'));

    await controller.stop();

    expect(controller.current, isNull);
    expect(controller.status, isEmpty);
    expect(controller.queue.items, isEmpty);
    expect(controller.loading, isFalse);
    expect(engine.stopCalls, 2);
    expect(preferences.getString('quality'), isNull);
  });

  test('替代音源开关写入偏好', () async {
    final preferences = MemoryPreferencesStore();
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: FakePlaybackResolver(),
      preferences: preferences,
    );

    await controller.setAlternative(true);

    expect(controller.alternative, isTrue);
    expect(preferences.getString('alternate-source'), 'on');

    await controller.setAlternative(false);
    expect(preferences.getString('alternate-source'), 'off');
  });

  test('会话快照携带队列、位置与播放意图，可恢复', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(
      makeTrack('a'),
      source: <Object?>[makeTrack('a'), makeTrack('b')],
    );
    engine.emitSnapshot(
      playing: true,
      position: const Duration(seconds: 42),
      duration: const Duration(seconds: 200),
      seekable: true,
    );
    await settle();

    final saved = controller.sessionState();
    expect(saved.current?.id, 'a');
    expect(saved.queue.length, 2);
    expect(saved.position, const Duration(seconds: 42));
    expect(saved.requested, isTrue);
    expect(saved.mode, PlaybackMode.all);

    final engine2 = FakeAudioEngine();
    final controller2 = PlaybackController(
      engine: engine2,
      resolver: FakePlaybackResolver(),
    );
    await controller2.restoreSessionState(saved);

    expect(controller2.current?.id, 'a');
    expect(engine2.loads.single.initialPosition, const Duration(seconds: 42));
    expect(engine2.loads.single.startPaused, isFalse);
    expect(controller2.queue.items.length, 2);
  });

  test('会话恢复按保存索引选曲，current 与 index 冲突时以 index 为准', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    final a = makeTrack('a');
    final b = makeTrack('b');

    await controller.restoreSessionState(SessionSnapshot(
      current: a,
      queue: <QueueItem>[QueueItem(track: a), QueueItem(track: b)],
      index: 1,
      position: const Duration(seconds: 7),
      requested: true,
    ));

    expect(controller.current?.id, 'b');
    expect(controller.queue.index, 1);
    expect(engine.loads.single.initialPosition, const Duration(seconds: 7));
    expect(engine.loads.single.startPaused, isFalse);
  });

  test('越界索引夹取到末曲恢复', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    final a = makeTrack('a');
    final b = makeTrack('b');

    await controller.restoreSessionState(SessionSnapshot(
      current: a,
      queue: <QueueItem>[QueueItem(track: a), QueueItem(track: b)],
      index: 99,
      position: Duration.zero,
      requested: true,
    ));

    expect(controller.current?.id, 'b');
    expect(controller.queue.index, 1);
    expect(engine.loads.single.startPaused, isFalse);
  });

  test('非法位置不触发恢复', () async {
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: FakePlaybackResolver(),
    );

    await controller.restoreSessionState(SessionSnapshot(
      current: makeTrack('a'),
      position: const Duration(milliseconds: 1000000000001),
    ));

    expect(controller.current, isNull);
  });

  test('平台不匹配时拒绝播放', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );

    await controller.play(makeTrack('q1', provider: MusicProvider.qq));

    expect(controller.current, isNull);
    expect(engine.loads, isEmpty);
  });

  test('remove/clearUpcoming/setMode 转发到队列并通知', () {
    final queue = PlaybackQueue();
    queue.replace(
      <Object?>[makeTrack('a'), makeTrack('b'), makeTrack('c')],
      selected: makeTrack('b'),
    );
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: FakePlaybackResolver(),
      queue: queue,
    );
    var notifications = 0;
    controller.addListener(() => notifications++);

    expect(controller.remove(0), isTrue);
    expect(controller.queue.items.map((item) => item.id).toList(),
        <String>['b', 'c']);

    controller.clearUpcoming();
    expect(controller.queue.items.map((item) => item.id).toList(),
        <String>['b']);

    expect(controller.setMode(PlaybackMode.shuffle), isTrue);
    expect(controller.queue.mode, PlaybackMode.shuffle);
    expect(notifications, 3);
  });

  test('位置与切歌回调供歌词同步', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    final positions = <Duration>[];
    final tracks = <Track?>[];
    controller.onPositionChanged = positions.add;
    controller.onCurrentTrackChanged = tracks.add;

    await controller.play(makeTrack('1'));
    engine.emitSnapshot(position: const Duration(seconds: 5), playing: true);
    await settle();

    expect(tracks.single?.id, '1');
    expect(positions, contains(const Duration(seconds: 5)));
  });

  test('切换平台会中止在途准备且不加载旧平台音源', () async {
    final pending = Completer<PlaybackSource?>();
    final resolver = ScriptedPlaybackResolver(
      (track, quality, alternative, preview) => pending.future,
    );
    final engine = FakeAudioEngine();
    final controller = PlaybackController(engine: engine, resolver: resolver);

    final playing = controller.play(makeTrack('n1'));
    await settle();
    expect(resolver.qualities, <AudioQuality>[AudioQuality.exhigh]);

    controller.setProvider(MusicProvider.qq);
    pending.complete(defaultPlaybackSource);
    await playing;
    await settle();

    expect(controller.provider, MusicProvider.qq);
    expect(controller.current, isNull);
    expect(controller.loading, isFalse);
    expect(engine.loads, isEmpty);
  });

  test('解析中切换音质会按新档位重新准备且只记一次历史', () async {
    final pending = Completer<PlaybackSource?>();
    final resolver = ScriptedPlaybackResolver(
      (track, quality, alternative, preview) => quality == AudioQuality.exhigh
          ? pending.future
          : Future<PlaybackSource?>.value(defaultPlaybackSource),
    );
    final engine = FakeAudioEngine();
    final preferences = MemoryPreferencesStore();
    final history = JsonPlaybackHistoryStore(preferences);
    final controller = PlaybackController(
      engine: engine,
      resolver: resolver,
      preferences: preferences,
      history: history,
    );

    final playing = controller.play(makeTrack('s1'));
    await settle();
    expect(resolver.qualities, <AudioQuality>[AudioQuality.exhigh]);

    await controller.setQuality(AudioQuality.lossless);
    expect(resolver.qualities,
        <AudioQuality>[AudioQuality.exhigh, AudioQuality.lossless]);
    expect(engine.loads, hasLength(1));
    expect(engine.loads.single.startPaused, isTrue);

    pending.complete(defaultPlaybackSource);
    await playing;
    await settle();

    expect(engine.loads, hasLength(1));
    expect(history.read().map((track) => track.id).toList(), <String>['s1']);
  });

  test('播放后切换音质不会重复写历史', () async {
    final engine = FakeAudioEngine();
    final preferences = MemoryPreferencesStore();
    final history = JsonPlaybackHistoryStore(preferences);
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
      preferences: preferences,
      history: history,
    );

    await controller.play(makeTrack('s1'));
    await settle();
    expect(history.read(), hasLength(1));

    engine.emitSnapshot(
      position: const Duration(seconds: 12),
      playing: false,
    );
    await settle();
    await controller.setQuality(AudioQuality.lossless);
    await settle();

    expect(engine.loads, hasLength(2));
    expect(history.read(), hasLength(1));
  });

  test('试听终点停止续播并提示完整版', () async {
    final engine = FakeAudioEngine();
    final queue = PlaybackQueue();
    queue.replace(
      <Object?>[makeTrack('a'), makeTrack('b')],
      selected: makeTrack('a'),
    );
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(
        source: sourceWith(raw: <String, Object?>{'preview': true}),
      ),
      queue: queue,
    );
    await controller.play(makeTrack('a'));
    await settle();
    engine.emitSnapshot(playing: true);
    await settle();

    engine.emitSnapshot(completed: true);
    await settle();

    expect(controller.trial, isTrue);
    expect(controller.current?.id, 'a');
    expect(controller.sessionState().requested, isFalse);
    expect(controller.status, '试听结束，请打开官方客户端播放完整版');
    expect(engine.loads, hasLength(1));
  });

  test('QQ 文件名前缀映射实际音质', () async {
    final queue = PlaybackQueue(provider: MusicProvider.qq);
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: FakePlaybackResolver(
        source: sourceWith(url: 'https://cdn.example.com/F000abc.mp3'),
      ),
      queue: queue,
    );

    await controller.play(makeTrack('q1', provider: MusicProvider.qq));

    expect(controller.actualQuality, '无损');
  });

  test('失败后重试从失败位置继续', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(makeTrack('1'));
    engine.emitSnapshot(
      position: const Duration(seconds: 42),
      playing: true,
      seekable: true,
    );
    await settle();
    engine.emitSnapshot(
      error: 'fatal',
      recoverable: false,
      position: const Duration(seconds: 42),
    );
    await settle();
    expect(controller.failed, isTrue);

    await controller.toggle();

    expect(engine.loads, hasLength(2));
    expect(engine.loads.last.initialPosition, const Duration(seconds: 42));
  });

  test('切换平台会把不可用档位映射为有效档位', () async {
    final preferences = MemoryPreferencesStore();
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: FakePlaybackResolver(),
      preferences: preferences,
    );

    controller.setProvider(MusicProvider.qq);
    await controller.setQuality(AudioQuality.best);
    controller.setProvider(MusicProvider.netease);
    await settle();

    expect(controller.quality, AudioQuality.lossless);
    expect(preferences.getString('quality'), 'lossless');
  });

  test('网易云 level 映射实际音质', () async {
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: FakePlaybackResolver(
        source: sourceWith(
          url: 'https://cdn.example.com/a.flac',
          extension: 'flac',
          bitRate: 0,
          raw: <String, Object?>{'level': 'hires'},
        ),
      ),
    );

    await controller.play(makeTrack('s1'));

    expect(controller.actualQuality, 'Hi-Res');
  });

  test('dispose 会释放引擎与订阅', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(makeTrack('1'));

    controller.dispose();
    await settle();

    expect(engine.disposeCalls, 1);
  });
}
