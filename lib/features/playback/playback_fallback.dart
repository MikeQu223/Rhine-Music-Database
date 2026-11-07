/// 播放解析策略：把「请求档位」展开成带降级、试听回退的多次解析尝试。
///
/// [PlaybackResolver] 端口只负责单次解析；M1 的适配器目前还会丢弃
/// alternative/preview（见 playback_resolver.dart 的 TODO(m1)），所以这里
/// 不假设上游真的支持，只如实记录每次尝试，供状态栏提示与测试断言。
library;

import '../../domain/domain.dart';
import 'playback_quality.dart';
import 'playback_resolver.dart';

/// 平台音质从高到低的候选顺序（M1 无法表达的线上档位已归一）。
List<AudioQuality> qualityLadder(MusicProvider provider) {
  switch (provider) {
    case MusicProvider.qq:
      return const <AudioQuality>[
        AudioQuality.best,
        AudioQuality.ape,
        AudioQuality.lossless,
        AudioQuality.exhigh,
        AudioQuality.standard,
      ];
    case MusicProvider.kugou:
      return const <AudioQuality>[
        AudioQuality.hires,
        AudioQuality.lossless,
        AudioQuality.exhigh,
        AudioQuality.standard,
      ];
    case MusicProvider.siren:
      return const <AudioQuality>[AudioQuality.lossless];
    case MusicProvider.netease:
    case MusicProvider.local:
      return const <AudioQuality>[
        AudioQuality.jymaster,
        AudioQuality.hires,
        AudioQuality.lossless,
        AudioQuality.exhigh,
        AudioQuality.higher,
        AudioQuality.standard,
      ];
  }
}

/// 从 [quality]（须已按 effectiveQuality 归一）开始向下的回退阶梯。
///
/// 例：网易云 exhigh -> [exhigh, higher, standard]；QQ best ->
/// [best, ape, lossless, exhigh, standard]。未知档位只尝试自身。
List<AudioQuality> fallbackQualityLadder(
  MusicProvider provider,
  AudioQuality quality,
) {
  final ladder = qualityLadder(provider);
  // 幂等归一：即使调用方传入平台不支持的档位（如网易云的 best），
  // 也先映射到 effectiveQuality，避免从更高档位开始请求。
  final normalized = effectiveQuality(provider, quality);
  final index = ladder.indexOf(normalized);
  if (index < 0) {
    return List<AudioQuality>.unmodifiable(<AudioQuality>[normalized]);
  }
  return List<AudioQuality>.unmodifiable(ladder.sublist(index));
}

/// 一次解析尝试的完整快照。
class PlaybackAttempt {
  const PlaybackAttempt({
    required this.quality,
    required this.alternative,
    required this.preview,
    this.source,
    this.error,
  });

  final AudioQuality quality;
  final bool alternative;
  final bool preview;
  final PlaybackSource? source;
  final Object? error;

  bool get succeeded => source != null && source!.url.isNotEmpty;

  @override
  String toString() =>
      'PlaybackAttempt(' +
      quality.wire +
      ', alternative=' +
      alternative.toString() +
      ', preview=' +
      preview.toString() +
      ', succeeded=' +
      succeeded.toString() +
      ')';
}

/// 一次成功解析的汇总结论。
class PlaybackResolution {
  const PlaybackResolution({
    required this.source,
    required this.requestedQuality,
    required this.effectiveQuality,
    required this.quality,
    required this.attempts,
    required this.alternative,
    required this.preview,
    required this.previewFallback,
  });

  final PlaybackSource source;

  /// 用户选择的原始档位（可能被平台归一）。
  final AudioQuality requestedQuality;

  /// 归一后实际请求的首选档位。
  final AudioQuality effectiveQuality;

  /// 最终成功的档位。
  final AudioQuality quality;

  /// 按发生顺序记录的尝试；最后一次即成功的那次。
  final List<PlaybackAttempt> attempts;

  /// 本次解析是否带替代源标记。
  final bool alternative;

  /// 用户是否请求了试听。
  final bool preview;

  /// 试听请求失败后是否回退到了正式音源。
  final bool previewFallback;

  bool get degraded => quality != effectiveQuality;

  /// 状态栏后缀，例如「已回退至标准音质」；没有降级时为 null。
  String? get qualityNote =>
      degraded ? '已回退至' + quality.label + '音质' : null;

  int get attemptCount => attempts.length;
}

/// 解析策略端口：控制器只依赖它，不依赖具体降级规则。
abstract interface class PlaybackResolutionPolicy {
  Future<PlaybackResolution?> resolve(
    PlaybackResolver resolver,
    Track track, {
    required MusicProvider provider,
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  });
}

/// 首选档位失败后逐级降档；试听失败后回退正式音源。
///
/// 鉴权、地区、限流、风控、运行时不支持等错误不会再换档位重试，
/// 因为同一首歌换档位也无法绕过；网络、超时、空地址则继续降级。
class QualityFallbackPlaybackPolicy implements PlaybackResolutionPolicy {
  const QualityFallbackPlaybackPolicy();

  @override
  Future<PlaybackResolution?> resolve(
    PlaybackResolver resolver,
    Track track, {
    required MusicProvider provider,
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  }) async {
    final effective = effectiveQuality(provider, quality);
    final attempts = <PlaybackAttempt>[];
    Object? lastError;

    Future<PlaybackSource?> attempt(
      AudioQuality attemptQuality, {
      required bool attemptPreview,
    }) async {
      try {
        final source = await resolver.resolve(
          track,
          quality: attemptQuality,
          alternative: alternative,
          preview: attemptPreview,
        );
        attempts.add(PlaybackAttempt(
          quality: attemptQuality,
          alternative: alternative,
          preview: attemptPreview,
          source: source,
        ));
        if (source == null || source.url.isEmpty) {
          return null;
        }
        return source;
      } catch (error) {
        attempts.add(PlaybackAttempt(
          quality: attemptQuality,
          alternative: alternative,
          preview: attemptPreview,
          error: error,
        ));
        lastError = error;
        // 非 MusicFailure 是编程错误或未知异常，不能当作「这一档不可用」
        // 静默吞掉；交给控制器给出统一失败提示。
        if (error is! MusicFailure) {
          rethrow;
        }
        if (_abortsFallback(error, previewAttempt: attemptPreview)) {
          rethrow;
        }
        return null;
      }
    }

    PlaybackResolution build(
      PlaybackSource source,
      AudioQuality used, {
      required bool previewFallback,
    }) =>
        PlaybackResolution(
          source: source,
          requestedQuality: quality,
          effectiveQuality: effective,
          quality: used,
          attempts: List<PlaybackAttempt>.unmodifiable(attempts),
          alternative: alternative,
          preview: preview,
          previewFallback: previewFallback,
        );

    if (preview) {
      final source = await attempt(effective, attemptPreview: true);
      if (source != null) {
        return build(source, effective, previewFallback: false);
      }
    }

    for (final candidate in fallbackQualityLadder(provider, effective)) {
      final source = await attempt(candidate, attemptPreview: false);
      if (source != null) {
        return build(source, candidate, previewFallback: preview);
      }
    }

    final error = lastError;
    if (error is MusicFailure) {
      throw error;
    }
    return null;
  }

  static bool _abortsFallback(
    MusicFailure error, {
    required bool previewAttempt,
  }) {
    switch (error.kind) {
      case MusicFailureKind.authExpired:
      case MusicFailureKind.loginExpired:
      case MusicFailureKind.cancelled:
      case MusicFailureKind.regionRestricted:
      case MusicFailureKind.rateLimited:
      case MusicFailureKind.riskControl:
      case MusicFailureKind.runtimeUnavailable:
        return true;
      case MusicFailureKind.unsupported:
        // 适配器未实现 preview 时通常返回 unsupported；试听请求应继续
        // 回退正式音源，而普通播放请求则无需再换档位。
        return !previewAttempt;
      default:
        return false;
    }
  }
}
