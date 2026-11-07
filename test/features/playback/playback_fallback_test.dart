/// 播放解析策略：档位降级、试听回退、错误分类与替代源透传。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/playback.dart';

import '../queue/support/queue_fakes.dart';
import 'support/playback_fakes.dart';

void main() {
  test('首选档位成功时只尝试一次且不降级', () async {
    final resolver = FakePlaybackResolver();

    final resolution = await const QualityFallbackPlaybackPolicy().resolve(
      resolver,
      makeTrack('s1'),
      provider: MusicProvider.netease,
      quality: AudioQuality.lossless,
    );

    expect(resolution, isNotNull);
    expect(resolution!.quality, AudioQuality.lossless);
    expect(resolution.degraded, isFalse);
    expect(resolution.qualityNote, isNull);
    expect(resolution.attemptCount, 1);
    expect(resolver.qualities, <AudioQuality>[AudioQuality.lossless]);
  });

  test('空地址按阶梯降级并记录尝试顺序', () async {
    final resolver = ScriptedPlaybackResolver((track, quality, _, __) {
      if (quality == AudioQuality.lossless) {
        return const PlaybackSource(url: '');
      }
      return defaultPlaybackSource;
    });

    final resolution = await const QualityFallbackPlaybackPolicy().resolve(
      resolver,
      makeTrack('s1'),
      provider: MusicProvider.netease,
      quality: AudioQuality.lossless,
    );

    expect(resolution!.quality, AudioQuality.exhigh);
    expect(resolution.degraded, isTrue);
    expect(resolution.qualityNote, '已回退至极高音质');
    expect(resolver.qualities,
        <AudioQuality>[AudioQuality.lossless, AudioQuality.exhigh]);
    expect(resolution.attempts.map((attempt) => attempt.succeeded).toList(),
        <bool>[false, true]);
  });

  test('可重试网络错误继续降级，全部失败时抛最后一个错误', () async {
    const failure = MusicFailure(
      kind: MusicFailureKind.network,
      message: '网络连接失败，请检查网络后重试',
      retryable: true,
    );
    final alive = ScriptedPlaybackResolver((track, quality, _, __) {
      if (quality == AudioQuality.lossless) {
        return const PlaybackSource(url: '');
      }
      if (quality == AudioQuality.exhigh) {
        throw failure;
      }
      return defaultPlaybackSource;
    });

    final resolution = await const QualityFallbackPlaybackPolicy().resolve(
      alive,
      makeTrack('s1'),
      provider: MusicProvider.netease,
      quality: AudioQuality.lossless,
    );
    expect(resolution!.quality, AudioQuality.higher);
    expect(
      resolution.attempts.map((attempt) => attempt.succeeded).toList(),
      <bool>[false, false, true],
    );

    final dead = ScriptedPlaybackResolver((track, quality, _, __) {
      throw failure;
    });
    await expectLater(
      const QualityFallbackPlaybackPolicy().resolve(
        dead,
        makeTrack('s1'),
        provider: MusicProvider.netease,
        quality: AudioQuality.exhigh,
      ),
      throwsA(same(failure)),
    );
    expect(dead.qualities.length, 3);
  });

  test('鉴权过期立即中止，不再换档位重试', () async {
    const failure = MusicFailure(
      kind: MusicFailureKind.authExpired,
      message: '登录已过期，请重新登录',
    );
    final resolver = ScriptedPlaybackResolver((track, quality, _, __) {
      throw failure;
    });

    await expectLater(
      const QualityFallbackPlaybackPolicy().resolve(
        resolver,
        makeTrack('s1'),
        provider: MusicProvider.netease,
        quality: AudioQuality.jymaster,
      ),
      throwsA(same(failure)),
    );
    expect(resolver.qualities, <AudioQuality>[AudioQuality.jymaster]);
  });

  test('试听请求失败后回退正式音源', () async {
    final resolver =
        ScriptedPlaybackResolver((track, quality, alternative, preview) {
      if (preview) {
        return null;
      }
      return defaultPlaybackSource;
    });

    final resolution = await const QualityFallbackPlaybackPolicy().resolve(
      resolver,
      makeTrack('q1', provider: MusicProvider.qq),
      provider: MusicProvider.qq,
      quality: AudioQuality.exhigh,
      preview: true,
    );

    expect(resolution!.preview, isTrue);
    expect(resolution.previewFallback, isTrue);
    expect(resolution.quality, AudioQuality.exhigh);
    expect(resolver.previews, <bool>[true, false]);
  });

  test('替代源标记透传到每一次尝试', () async {
    final resolver =
        ScriptedPlaybackResolver((track, quality, alternative, preview) {
      if (quality == AudioQuality.lossless) {
        return null;
      }
      return defaultPlaybackSource;
    });

    final resolution = await const QualityFallbackPlaybackPolicy().resolve(
      resolver,
      makeTrack('s1'),
      provider: MusicProvider.netease,
      quality: AudioQuality.lossless,
      alternative: true,
    );

    expect(resolution!.alternative, isTrue);
    expect(resolver.alternatives, <bool>[true, true]);
  });

  test('QQ 的 best 档位按最佳到标准的顺序回退', () async {
    final resolver = ScriptedPlaybackResolver((track, quality, _, __) {
      if (quality == AudioQuality.best) {
        return null;
      }
      return defaultPlaybackSource;
    });

    final resolution = await const QualityFallbackPlaybackPolicy().resolve(
      resolver,
      makeTrack('q1', provider: MusicProvider.qq),
      provider: MusicProvider.qq,
      quality: AudioQuality.best,
    );

    expect(resolver.qualities,
        <AudioQuality>[AudioQuality.best, AudioQuality.ape]);
    expect(resolution!.quality, AudioQuality.ape);
  });

  test('阶梯只包含不高于请求档位的候选', () {
    expect(
      fallbackQualityLadder(MusicProvider.netease, AudioQuality.exhigh),
      <AudioQuality>[
        AudioQuality.exhigh,
        AudioQuality.higher,
        AudioQuality.standard,
      ],
    );
    expect(
      fallbackQualityLadder(MusicProvider.kugou, AudioQuality.standard),
      <AudioQuality>[AudioQuality.standard],
    );
    expect(
      fallbackQualityLadder(MusicProvider.netease, AudioQuality.best),
      <AudioQuality>[
        AudioQuality.lossless,
        AudioQuality.exhigh,
        AudioQuality.higher,
        AudioQuality.standard,
      ],
    );
  });

  test('非 MusicFailure 异常立即中止，不被静默降级', () async {
    final error = StateError('boom');
    final resolver = ScriptedPlaybackResolver((track, quality, _, __) {
      throw error;
    });

    await expectLater(
      const QualityFallbackPlaybackPolicy().resolve(
        resolver,
        makeTrack('s1'),
        provider: MusicProvider.netease,
        quality: AudioQuality.exhigh,
      ),
      throwsA(same(error)),
    );
    expect(resolver.qualities, <AudioQuality>[AudioQuality.exhigh]);
  });

  test('试听请求遇到 unsupported 时继续回退正式音源', () async {
    const failure = MusicFailure(
      kind: MusicFailureKind.unsupported,
      message: '当前音源不支持试听',
    );
    final resolver =
        ScriptedPlaybackResolver((track, quality, alternative, preview) {
      if (preview) {
        throw failure;
      }
      return defaultPlaybackSource;
    });

    final resolution = await const QualityFallbackPlaybackPolicy().resolve(
      resolver,
      makeTrack('s1'),
      provider: MusicProvider.netease,
      quality: AudioQuality.exhigh,
      preview: true,
    );

    expect(resolution!.previewFallback, isTrue);
    expect(resolution.quality, AudioQuality.exhigh);
    expect(resolver.previews, <bool>[true, false]);
  });
}
