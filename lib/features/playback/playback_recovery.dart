/// 播放失败恢复策略：可重试分类 + 有限次退避。
///
/// 引擎只上报 [AudioEngineStatus.recoverable]；如果错误本身是 [MusicFailure]，
/// 这里再叠加一层语义分类，避免对鉴权过期、地区限制等换多少次都无用的错误
/// 反复重试。界面层不需要知道具体退避时长。
library;

import '../../domain/domain.dart';

/// 默认退避：第 1 次 500ms，第 2 次 2s；次数上限由控制器决定。
const List<Duration> defaultPlaybackRecoveryDelays = <Duration>[
  Duration(milliseconds: 500),
  Duration(seconds: 2),
];

/// 本次错误是否值得自动恢复。
///
/// 非 [MusicFailure] 的引擎文本错误没有分类信息，交给 recoverable 与次数约束；
/// [MusicFailure] 中只有网络/超时/限流/风控/上游格式/worker 退出等可重试，
/// 鉴权、地区、试听不可用、不支持、已取消、运行时不可用直接失败。
bool isRetryablePlaybackError(Object? error) {
  if (error is! MusicFailure) {
    return true;
  }
  if (error.isAuthExpired || error.isFatal) {
    return false;
  }
  switch (error.kind) {
    case MusicFailureKind.cancelled:
    case MusicFailureKind.regionRestricted:
    case MusicFailureKind.previewUnavailable:
    case MusicFailureKind.unsupported:
      return false;
    default:
      return error.retryable || error.isNetwork;
  }
}

/// 一次恢复安排：第 [attempt] 次（1 起）恢复前等待 [delay]。
class PlaybackRecoveryPlan {
  const PlaybackRecoveryPlan({required this.attempt, required this.delay});

  final int attempt;
  final Duration delay;
}

/// 计算恢复安排；返回 null 表示应直接进入失败态。
PlaybackRecoveryPlan? planPlaybackRecovery({
  required Object? error,
  required bool engineRecoverable,
  required bool online,
  required int attempts,
  int maxAttempts = 2,
  List<Duration> delays = defaultPlaybackRecoveryDelays,
}) {
  if (!engineRecoverable || !online || attempts >= maxAttempts) {
    return null;
  }
  if (!isRetryablePlaybackError(error)) {
    return null;
  }
  final index = delays.isEmpty
      ? -1
      : (attempts < delays.length ? attempts : delays.length - 1);
  return PlaybackRecoveryPlan(
    attempt: attempts + 1,
    delay: index < 0 ? Duration.zero : delays[index],
  );
}
