/// 失败恢复：可重试分类、有限退避、失败态复位。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/playback.dart';

import '../queue/support/queue_fakes.dart';
import 'support/playback_fakes.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('恢复计划遵守次数、在线状态与可恢复标记', () {
    expect(
      planPlaybackRecovery(
        error: 'decode',
        engineRecoverable: true,
        online: true,
        attempts: 0,
      )!.attempt,
      1,
    );
    expect(
      planPlaybackRecovery(
        error: 'decode',
        engineRecoverable: true,
        online: true,
        attempts: 0,
      )!.delay,
      const Duration(milliseconds: 500),
    );
    expect(
      planPlaybackRecovery(
        error: 'decode',
        engineRecoverable: true,
        online: true,
        attempts: 1,
      )!.delay,
      const Duration(seconds: 2),
    );
    expect(
      planPlaybackRecovery(
        error: 'decode',
        engineRecoverable: true,
        online: false,
        attempts: 0,
      ),
      isNull,
    );
    expect(
      planPlaybackRecovery(
        error: 'decode',
        engineRecoverable: true,
        online: true,
        attempts: 2,
      ),
      isNull,
    );
    expect(
      planPlaybackRecovery(
        error: 'decode',
        engineRecoverable: false,
        online: true,
        attempts: 0,
      ),
      isNull,
    );
  });

  test('可重试错误按退避延迟调度，期间不重复排队', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
      recoveryDelays: const <Duration>[Duration.zero],
    );
    await controller.play(makeTrack('1'));

    engine.emitSnapshot(error: 'decode');
    await settle();
    engine.emitSnapshot(error: 'decode');
    await settle();
    await settle();

    expect(controller.recoveryAttempts, 1);
    expect(engine.loads.length, 2);
  });

  test('地区限制不触发自动恢复，直接失败', () async {
    const failure = MusicFailure(
      kind: MusicFailureKind.regionRestricted,
      message: '当前地区不可播放',
    );
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(makeTrack('1'));

    engine.emitSnapshot(error: failure);
    await settle();

    expect(controller.recoveryAttempts, 0);
    expect(controller.failed, isTrue);
    expect(controller.status, '当前地区不可播放');
    expect(engine.loads.length, 1);
  });

  test('失败态复位播放中与可 seek 标记', () async {
    final engine = FakeAudioEngine();
    final controller = PlaybackController(
      engine: engine,
      resolver: FakePlaybackResolver(),
    );
    await controller.play(makeTrack('1'));
    engine.emitSnapshot(playing: true, seekable: true);
    await settle();
    expect(controller.playing, isTrue);
    expect(controller.seekable, isTrue);

    engine.emitSnapshot(
      playing: true,
      seekable: true,
      error: 'fatal',
      recoverable: false,
    );
    await settle();

    expect(controller.failed, isTrue);
    expect(controller.playing, isFalse);
    expect(controller.seekable, isFalse);
  });

  test('鉴权过期不属于可重试错误', () {
    expect(
      isRetryablePlaybackError(const MusicFailure(
        kind: MusicFailureKind.authExpired,
        message: '登录已过期',
      )),
      isFalse,
    );
    expect(
      isRetryablePlaybackError(const MusicFailure(
        kind: MusicFailureKind.network,
        message: '网络错误',
        retryable: true,
      )),
      isTrue,
    );
    expect(isRetryablePlaybackError('decode'), isTrue);
  });
}
