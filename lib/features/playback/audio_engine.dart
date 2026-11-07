/// 音频引擎端口：把 just_audio / audio_service 隔离在适配层之后。
///
/// M4 的 pubspec 不允许新增依赖（由 M1/M2 统一引入），因此这里只定义端口，
/// 真实 Adapter 等在依赖就绪后实现；单元测试用内存 Fake。
/// 与 Qt 的 mediaLoad/mediaControl 语义对齐：load 可带起始位置与暂停意图。
library;

/// 一次音频加载请求。
class AudioRequest {
  const AudioRequest({
    required this.url,
    this.headers = const <String, String>{},
    this.alternative = false,
    this.initialPosition = Duration.zero,
    this.startPaused = false,
  });

  /// HTTP(S) 直链；需要 Referer/UA/Cookie 时通过 [headers] 注入。
  final String url;
  final Map<String, String> headers;

  /// 是否走了替代音源（Qt 的 alternative 标志）。
  final bool alternative;
  final Duration initialPosition;
  final bool startPaused;
}

/// 引擎状态快照；由适配层把 just_audio 的多条流合并后推送。
class AudioEngineStatus {
  const AudioEngineStatus({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.playing = false,
    this.seekable = false,
    this.completed = false,
    this.error,
    this.recoverable = true,
  });

  final Duration position;
  final Duration duration;
  final bool playing;
  final bool seekable;
  final bool completed;

  /// 非空表示播放出错；[recoverable] 为 false 时不做自动恢复。
  final Object? error;
  final bool recoverable;

  AudioEngineStatus copyWith({
    Duration? position,
    Duration? duration,
    bool? playing,
    bool? seekable,
    bool? completed,
    Object? error,
    bool? recoverable,
  }) =>
      AudioEngineStatus(
        position: position ?? this.position,
        duration: duration ?? this.duration,
        playing: playing ?? this.playing,
        seekable: seekable ?? this.seekable,
        completed: completed ?? this.completed,
        error: error ?? this.error,
        recoverable: recoverable ?? this.recoverable,
      );

  @override
  String toString() =>
      'AudioEngineStatus(position=' + position.toString() + ', duration=' +
      duration.toString() + ', playing=' + playing.toString() + ', completed=' +
      completed.toString() + ', error=' + error.toString() + ')';
}

/// 播放器端口；Adapter 需保证 load/play/pause/seek/stop 幂等且不抛未分类异常。
abstract interface class AudioEngine {
  Stream<AudioEngineStatus> get statusStream;

  Future<void> load(AudioRequest request);

  Future<void> play();

  Future<void> pause();

  Future<void> seek(Duration position);

  Future<void> stop();

  Future<void> dispose();
}
