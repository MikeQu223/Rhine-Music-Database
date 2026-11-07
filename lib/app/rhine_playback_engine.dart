import '../domain/domain.dart';

/// 播放引擎边界；M4 `PlayerController` 接线前不伪造播放成功。
abstract interface class RhinePlaybackEngine {
  String get label;

  bool get isAvailable;

  String get unavailableReason;

  Future<void> load(PlaybackSource source);

  Future<void> play();

  Future<void> pause();

  Future<void> seek(Duration position);

  Future<void> dispose();
}

class PlaybackEngineUnavailable implements Exception {
  const PlaybackEngineUnavailable(this.message);

  final String message;

  @override
  String toString() => 'PlaybackEngineUnavailable: $message';
}

/// 首版占位：`just_audio` / `audio_service` 仍在 B1 阻塞清单，无法真实出声。
class UnavailablePlaybackEngine implements RhinePlaybackEngine {
  const UnavailablePlaybackEngine({
    this.reason = '播放引擎未接入（just_audio / audio_service 版本待批准）',
  });

  final String reason;

  @override
  String get label => '未接入';

  @override
  bool get isAvailable => false;

  @override
  String get unavailableReason => reason;

  @override
  Future<void> load(PlaybackSource source) =>
      Future<void>.error(PlaybackEngineUnavailable(reason));

  @override
  Future<void> play() => Future<void>.error(PlaybackEngineUnavailable(reason));

  @override
  Future<void> pause() =>
      Future<void>.error(PlaybackEngineUnavailable(reason));

  @override
  Future<void> seek(Duration position) =>
      Future<void>.error(PlaybackEngineUnavailable(reason));

  @override
  Future<void> dispose() async {}
}
