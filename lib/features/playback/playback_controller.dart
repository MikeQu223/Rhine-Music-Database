/// 播放状态机：对齐 Qt MusicPlayer.cpp 的播放/暂停/切歌/seek/恢复/试听/音质/替代源。
///
/// 边界：
/// - 只依赖端口（AudioEngine / PlaybackResolver / PlaybackQueue / 偏好 / 历史），
///   真实 just_audio + audio_service + audio_session 适配在 M0/M1 引入依赖后注入；
/// - 后台续播归属未由 M0 判定，本类不假设 handler isolate，锁屏续播标 unverified-by-M4；
/// - 应用内音量不实现（移动端 PlatformFeatures.ApplicationVolume=false）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/domain.dart';
import '../queue/playback_history.dart';
import '../queue/playback_queue.dart';
import 'audio_engine.dart';
import 'playback_fallback.dart';
import 'playback_quality.dart';
import 'playback_recovery.dart';
import 'playback_resolver.dart';
import 'preferences_store.dart';

class PlaybackController extends ChangeNotifier {
  PlaybackController({
    required AudioEngine engine,
    required PlaybackResolver resolver,
    PlaybackQueue? queue,
    PreferencesStore? preferences,
    PlaybackHistoryStore? history,
    PlaybackResolutionPolicy? resolutionPolicy,
    List<Duration>? recoveryDelays,
    this.headersProvider,
  })  : _engine = engine,
        _resolver = resolver,
        _resolutionPolicy =
            resolutionPolicy ?? const QualityFallbackPlaybackPolicy(),
        _recoveryDelays = List<Duration>.unmodifiable(
            recoveryDelays ?? defaultPlaybackRecoveryDelays),
        queue = queue ?? PlaybackQueue(),
        _preferences = preferences ?? MemoryPreferencesStore(),
        _history = history {
    _quality = AudioQuality.tryParse(_preferences.getString('quality')) ??
        AudioQuality.defaultQuality;
    _alternative = _preferences.getString('alternate-source') == 'on';
    _statusSubscription = _engine.statusStream.listen(_handleStatus);
  }

  /// 与 Qt 的 maxRecoveryAttempts 一致。
  static const int maxRecoveryAttempts = 2;

  final AudioEngine _engine;
  final PlaybackResolver _resolver;
  final PlaybackResolutionPolicy _resolutionPolicy;
  final List<Duration> _recoveryDelays;
  final PreferencesStore _preferences;
  final PlaybackHistoryStore? _history;
  final PlaybackQueue queue;

  /// 需要 Referer/UA/Cookie 时的注入点；默认空（当前 Qt 源码也没有头逻辑）。
  final Future<Map<String, String>> Function(Track track)? headersProvider;

  /// 切歌回调，供歌词控制器换源。
  void Function(Track? track)? onCurrentTrackChanged;

  /// 位置回调（约 100ms 一次由适配层节流），供歌词逐句同步。
  void Function(Duration position)? onPositionChanged;

  late AudioQuality _quality;
  bool _alternative = false;

  late final StreamSubscription<AudioEngineStatus> _statusSubscription;

  Track? _current;
  bool _loading = false;
  bool _failed = false;
  bool _playing = false;
  bool _trial = false;
  bool _previewRequested = false;
  bool _seekable = false;
  bool _endedHandled = false;
  bool _restoringSession = false;
  bool _disposed = false;
  int _generation = 0;
  int _recoveryAttempts = 0;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration? _resumePosition;
  bool _resumePaused = false;
  String _status = '';
  String _actualQuality = '';
  PlaybackResolution? _lastResolution;
  Timer? _recoveryTimer;

  MusicProvider get provider => queue.provider;

  Track? get current => _current;

  bool get loading => _loading;

  bool get failed => _failed;

  bool get playing => _playing;

  bool get trial => _trial;

  bool get previewRequested => _previewRequested;

  bool get seekable => _seekable;

  AudioQuality get quality => _quality;

  String get actualQuality => _actualQuality;

  bool get alternative => _alternative;

  String get status => _status;

  /// 最近一次成功解析的详情（尝试档位、是否降级、是否回退正式音源）。
  PlaybackResolution? get lastResolution => _lastResolution;

  Duration get position => _position;

  Duration get duration => _duration;

  int get recoveryAttempts => _recoveryAttempts;

  bool get hasCurrent => _current != null;

  void setProvider(MusicProvider value) {
    if (queue.provider == value) {
      return;
    }
    queue.provider = value;
    final options = qualityOptions(value);
    if (!options.any((option) => option.quality == _quality)) {
      _quality = options.isEmpty ? AudioQuality.defaultQuality : options.first.quality;
    }
    _notify();
  }

  /// 播放一首歌；[source] 非空时先整体替换队列，[queueIndex] 用于跳播定位。
  Future<void> play(
    Track track, {
    List<Object?>? source,
    int? queueIndex,
    bool preview = false,
    Duration? resumePosition,
    bool resumePaused = false,
    bool restoringSession = false,
  }) async {
    if (!track.isSong || track.id.isEmpty) {
      return;
    }
    if (track.provider != queue.provider.wire) {
      return;
    }
    if (source != null) {
      queue.replace(source, selected: track);
    }
    queue.selectTrack(track);
    if (queueIndex != null) {
      queue.select(queueIndex);
    }
    _cancelRecovery();
    _generation++;
    _resumePosition = resumePosition;
    _resumePaused = resumePosition != null && resumePaused;
    _restoringSession = restoringSession;
    _recoveryAttempts = 0;
    _previewRequested = preview && queue.provider == MusicProvider.qq;
    _trial = false;
    _failed = false;
    _loading = true;
    _endedHandled = false;
    _current = track;
    _actualQuality = '';
    _lastResolution = null;
    _position = resumePosition ?? Duration.zero;
    _duration = track.duration;
    _status = '正在准备：' + track.title;
    _notify();
    onCurrentTrackChanged?.call(track);
    await _safeStop();
    await _prepare(track);
  }

  Future<void> _prepare(Track track) async {
    final generation = _generation;
    PlaybackResolution? resolution;
    try {
      resolution = await _resolutionPolicy.resolve(
        _resolver,
        track,
        provider: queue.provider,
        quality: _quality,
        alternative: _alternative,
        preview: _previewRequested,
      );
    } on MusicFailure catch (failure) {
      if (generation != _generation) {
        return;
      }
      _fail(failure.message);
      return;
    } catch (_) {
      if (generation != _generation) {
        return;
      }
      _fail('音频地址不可用');
      return;
    }
    if (generation != _generation) {
      return;
    }
    if (resolution == null || resolution.source.url.isEmpty) {
      _fail('此歌曲暂无可用音源，请检查登录和歌曲权限');
      return;
    }
    final audio = resolution.source;
    Map<String, String> headers = const <String, String>{};
    final hook = headersProvider;
    if (hook != null) {
      try {
        headers = await hook(track);
      } catch (_) {
        if (generation != _generation) {
          return;
        }
        _fail('音频地址不可用');
        return;
      }
    }
    if (generation != _generation) {
      return;
    }
    final startAt = _resumePosition;
    try {
      await _engine.load(
        AudioRequest(
          url: audio.url,
          headers: headers,
          alternative: _alternative,
          initialPosition: startAt ?? Duration.zero,
          startPaused: startAt != null && _resumePaused,
        ),
      );
    } catch (_) {
      if (generation != _generation) {
        return;
      }
      _fail('音频地址不可用');
      return;
    }
    if (generation != _generation) {
      return;
    }
    if (startAt != null) {
      _position = startAt;
    }
    _resumePosition = null;
    _resumePaused = false;
    _loading = false;
    _failed = false;
    _lastResolution = resolution;
    _actualQuality = _describeQuality(audio);
    _trial = _previewRequested || _hasFreeTrial(audio);
    _status = _trial
        ? '当前音源为试听片段'
        : '正在播放：' +
            track.title +
            _playingSuffix(audio, trial: _trial, resolution: resolution);
    _notify();
    unawaited(_recordHistory(track));
  }

  void _handleStatus(AudioEngineStatus status) {
    if (_current == null) {
      return;
    }
    _position = status.position;
    if (status.duration > Duration.zero) {
      _duration = status.duration;
    }
    _seekable = status.seekable;
    _playing = status.playing;
    onPositionChanged?.call(status.position);
    if (!_loading && status.completed && !_endedHandled) {
      _endedHandled = true;
      unawaited(next());
      return;
    }
    if (!_loading && status.error != null) {
      final error = status.error!;
      final plan = _failed
          ? null
          : planPlaybackRecovery(
              error: error,
              engineRecoverable: status.recoverable,
              online: queue.provider.isOnline,
              attempts: _recoveryAttempts,
              maxAttempts: maxRecoveryAttempts,
              delays: _recoveryDelays,
            );
      if (plan != null) {
        _scheduleRecovery(plan);
        return;
      }
      _fail(_errorMessage(error));
      return;
    }
    _notify();
  }

  void _scheduleRecovery(PlaybackRecoveryPlan plan) {
    if (_recoveryTimer != null) {
      return;
    }
    final generation = _generation;
    _status = '播放中断，正在恢复（' +
        plan.attempt.toString() +
        '/' +
        maxRecoveryAttempts.toString() +
        '）…';
    _notify();
    _recoveryTimer = Timer(plan.delay, () {
      _recoveryTimer = null;
      if (_disposed || generation != _generation) {
        return;
      }
      unawaited(recoverPlayback());
    });
  }

  void _cancelRecovery() {
    _recoveryTimer?.cancel();
    _recoveryTimer = null;
  }

  Future<void> recoverPlayback() async {
    final track = _current;
    if (track == null || _recoveryAttempts >= maxRecoveryAttempts) {
      return;
    }
    _cancelRecovery();
    _recoveryAttempts++;
    _generation++;
    _resumePosition = _position;
    _resumePaused = !_playing;
    _loading = true;
    _failed = false;
    _actualQuality = '';
    _status = '正在恢复播放（' +
        _recoveryAttempts.toString() +
        '/' +
        maxRecoveryAttempts.toString() +
        '）…';
    _notify();
    await _safeStop();
    await _prepare(track);
  }

  Future<void> toggle() async {
    final track = _current;
    if (track != null && _failed) {
      await play(track, queueIndex: queue.index, preview: _previewRequested);
      return;
    }
    if (_resumePosition != null) {
      await setPaused(!_resumePaused);
      return;
    }
    if (!_loading && track != null) {
      await setPaused(_playing);
    }
  }

  Future<void> setPaused(bool paused) async {
    if (_resumePosition != null) {
      _resumePaused = paused;
      _playing = !paused;
      _notify();
      return;
    }
    try {
      if (paused) {
        await _engine.pause();
      } else {
        await _engine.play();
      }
    } catch (error) {
      debugPrint('AudioEngine 播放/暂停失败: ' + error.toString());
    }
    _playing = !paused;
    _notify();
  }

  /// 按比例 seek（0..1），与 Qt 的 seek(fraction) 一致。
  Future<void> seekFraction(double fraction) async {
    final ratio = fraction.isNaN ? 0.0 : (fraction < 0 ? 0.0 : (fraction > 1 ? 1.0 : fraction));
    final target = Duration(
      milliseconds: (_duration.inMilliseconds * ratio).round(),
    );
    if (_resumePosition != null) {
      _resumePosition = target;
      _position = target;
      _notify();
      return;
    }
    if (!_seekable) {
      return;
    }
    try {
      await _engine.seek(target);
    } catch (error) {
      debugPrint('AudioEngine.seek 失败: ' + error.toString());
    }
    _position = target;
    _notify();
  }

  Future<void> next() => _advance(1);

  Future<void> previous() => _advance(-1);

  Future<void> _advance(int direction) async {
    final row = queue.navigate(direction);
    if (row < 0) {
      _status = '队列已播放完';
      _notify();
      return;
    }
    await play(queue.items[row].track, queueIndex: row);
  }

  bool remove(int row) {
    final changed = queue.remove(row);
    if (changed) {
      _notify();
    }
    return changed;
  }

  void clearUpcoming() {
    queue.clearUpcoming();
    _notify();
  }

  bool setMode(PlaybackMode mode) {
    final changed = queue.setMode(mode);
    if (changed) {
      _notify();
    }
    return changed;
  }

  Future<void> setQuality(AudioQuality value) async {
    final options = qualityOptions(queue.provider);
    if (!options.any((option) => option.quality == value) || value == _quality) {
      return;
    }
    _quality = value;
    _cancelRecovery();
    await _preferences.setString('quality', value.wire);
    final track = _current;
    if (track == null || (_loading && _resumePosition == null)) {
      _notify();
      return;
    }
    if (_resumePosition == null) {
      _resumePosition = _position;
      _resumePaused = !_playing;
    }
    _generation++;
    _actualQuality = '';
    _lastResolution = null;
    _failed = false;
    _trial = false;
    _loading = true;
    _status = '正在切换音质…';
    _notify();
    await _safeStop();
    await _prepare(track);
  }

  Future<void> setAlternative(bool enabled) async {
    _alternative = enabled;
    await _preferences.setString('alternate-source', enabled ? 'on' : 'off');
    _notify();
  }

  Future<void> stop() async {
    _cancelRecovery();
    _generation++;
    _resumePosition = null;
    _resumePaused = false;
    _recoveryAttempts = 0;
    _current = null;
    _loading = false;
    _failed = false;
    _playing = false;
    _trial = false;
    _previewRequested = false;
    _seekable = false;
    _endedHandled = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    _status = '';
    _actualQuality = '';
    _lastResolution = null;
    queue.clear();
    await _safeStop();
    onCurrentTrackChanged?.call(null);
    _notify();
  }

  /// 供会话持久化使用；position 取 resume 意图优先，requested 表示用户想播。
  SessionSnapshot sessionState() {
    final resuming = _resumePosition != null;
    return SessionSnapshot(
      provider: queue.provider,
      current: _current,
      queue: queue.items,
      index: queue.index < 0 ? 0 : queue.index,
      mode: queue.mode,
      position: resuming ? _resumePosition! : _position,
      requested: resuming ? !_resumePaused : (_loading || _playing),
      preview: _previewRequested,
    );
  }

  /// 恢复会话：位置非法则整体忽略；队列先恢复再开播，避免索引跳到别的歌。
  Future<void> restoreSessionState(SessionSnapshot saved) async {
    final rawPosition = saved.position.inMilliseconds;
    if (rawPosition < 0 || rawPosition > SessionSnapshot.maxPositionMs) {
      return;
    }
    queue.provider = saved.provider;
    if (queue.mode != saved.mode) {
      queue.setMode(saved.mode);
    }
    final Track? track;
    if (saved.queue.isEmpty) {
      queue.replace(const <Object?>[], selected: saved.current);
      track = saved.current;
    } else {
      // 按持久化索引恢复选中项：current 与 index 不一致时以 index 为准。
      queue.restore(
        saved.queue,
        savedIndex: saved.safeIndex,
        provider: saved.provider,
      );
      // current 为空时只恢复队列（与既有语义一致），不因索引而自动开播。
      track = saved.current == null ? null : (queue.currentTrack ?? saved.current);
    }
    if (track == null) {
      // 与 Qt 一致：没有当前曲时只恢复队列，不自动开播。
      _notify();
      return;
    }
    if (!track.isSong || track.provider != saved.provider.wire) {
      return;
    }
    await play(
      track,
      resumePosition: saved.position,
      resumePaused: !saved.requested,
      preview: saved.preview,
      restoringSession: true,
    );
  }

  void _fail(String message) {
    _cancelRecovery();
    if (!_restoringSession) {
      _resumePosition = null;
    }
    _failed = true;
    _loading = false;
    _playing = false;
    _seekable = false;
    _actualQuality = '';
    _status = message;
    _notify();
  }

  Future<void> _recordHistory(Track track) async {
    final history = _history;
    if (history == null) {
      return;
    }
    try {
      await history.record(track);
    } catch (error) {
      debugPrint('播放历史写入失败: ' + error.toString());
    }
  }

  Future<void> _safeStop() async {
    try {
      await _engine.stop();
    } catch (error) {
      debugPrint('AudioEngine.stop 失败: ' + error.toString());
    }
  }

  void _notify() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  static String _errorMessage(Object error) =>
      error is MusicFailure ? error.message : '音频地址不可用';

  static bool _hasFreeTrial(PlaybackSource source) {
    final info = source.raw['freeTrialInfo'];
    if (info == null) {
      return false;
    }
    if (info is bool) {
      return info;
    }
    if (info is num) {
      return info != 0;
    }
    if (info is String) {
      return info.isNotEmpty && info != 'null';
    }
    return true;
  }

  static String _describeQuality(PlaybackSource source) {
    final extension = source.extension.toLowerCase();
    if (extension == 'flac' ||
        extension == 'ape' ||
        extension == 'alac' ||
        extension == 'wav') {
      return source.sampleRate > 48000 && source.bitDepth > 16 ? 'Hi-Res' : '无损';
    }
    if (source.bitRate >= 192000) {
      return '高品质';
    }
    return '标准';
  }

  static String _playingSuffix(
    PlaybackSource source, {
    required bool trial,
    PlaybackResolution? resolution,
  }) {
    if (trial) {
      return '';
    }
    var suffix = '（' + _describeQuality(source) + '）';
    if (source.qualityFallback.isNotEmpty) {
      suffix += '（已切换为' + source.qualityFallback + '音质）';
    }
    final note = resolution?.qualityNote;
    if (note != null) {
      suffix += '（' + note + '）';
    }
    return suffix;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelRecovery();
    unawaited(_statusSubscription.cancel());
    super.dispose();
  }
}
