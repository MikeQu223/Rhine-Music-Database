/// 播放测试替身：可手动推状态的音频引擎、可配置的解析器。
library;

import 'dart:async';

import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/playback.dart';

const PlaybackSource defaultPlaybackSource = PlaybackSource(
  url: 'https://cdn.example.com/a.mp3',
  extension: 'mp3',
  bitRate: 320000,
  size: 1024,
);

PlaybackSource sourceWith({
  String url = 'https://cdn.example.com/a.mp3',
  String extension = 'mp3',
  int bitRate = 320000,
  String qualityFallback = '',
  Map<String, Object?> raw = const <String, Object?>{},
}) =>
    PlaybackSource(
      url: url,
      extension: extension,
      bitRate: bitRate,
      qualityFallback: qualityFallback,
      raw: raw,
    );

class FakeAudioEngine implements AudioEngine {
  final StreamController<AudioEngineStatus> _controller =
      StreamController<AudioEngineStatus>.broadcast();

  final List<AudioRequest> loads = <AudioRequest>[];
  final List<Duration> seeks = <Duration>[];
  int playCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;
  int disposeCalls = 0;
  Object? loadFailure;
  Object? playFailure;

  @override
  Stream<AudioEngineStatus> get statusStream => _controller.stream;

  @override
  Future<void> load(AudioRequest request) async {
    loads.add(request);
    final failure = loadFailure;
    if (failure != null) {
      throw failure;
    }
  }

  @override
  Future<void> play() async {
    playCalls++;
    final failure = playFailure;
    if (failure != null) {
      throw failure;
    }
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
  }

  void emit(AudioEngineStatus status) => _controller.add(status);

  void emitSnapshot({
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    bool playing = false,
    bool seekable = false,
    bool completed = false,
    Object? error,
    bool recoverable = true,
  }) {
    emit(AudioEngineStatus(
      position: position,
      duration: duration,
      playing: playing,
      seekable: seekable,
      completed: completed,
      error: error,
      recoverable: recoverable,
    ));
  }

  Future<void> close() => _controller.close();
}

class FakePlaybackResolver implements PlaybackResolver {
  FakePlaybackResolver({this.source, this.failure, this.onResolve});

  PlaybackSource? source;
  Object? failure;
  Future<PlaybackSource?> Function(Track track, AudioQuality quality)? onResolve;

  final List<Track> tracks = <Track>[];
  final List<AudioQuality> qualities = <AudioQuality>[];
  final List<bool> alternatives = <bool>[];
  final List<bool> previews = <bool>[];

  @override
  Future<PlaybackSource?> resolve(
    Track track, {
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  }) async {
    tracks.add(track);
    qualities.add(quality);
    alternatives.add(alternative);
    previews.add(preview);
    final failure = this.failure;
    if (failure != null) {
      throw failure;
    }
    final custom = onResolve;
    if (custom != null) {
      return custom(track, quality);
    }
    return source ?? defaultPlaybackSource;
  }
}

/// 按档位/替代源/试听标记编排返回值的解析器；handler 抛错即模拟失败。
class ScriptedPlaybackResolver implements PlaybackResolver {
  ScriptedPlaybackResolver(this.handler);

  final FutureOr<PlaybackSource?> Function(
    Track track,
    AudioQuality quality,
    bool alternative,
    bool preview,
  ) handler;

  final List<AudioQuality> qualities = <AudioQuality>[];
  final List<bool> alternatives = <bool>[];
  final List<bool> previews = <bool>[];

  @override
  Future<PlaybackSource?> resolve(
    Track track, {
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  }) async {
    qualities.add(quality);
    alternatives.add(alternative);
    previews.add(preview);
    return handler(track, quality, alternative, preview);
  }
}
