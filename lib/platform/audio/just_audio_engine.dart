import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:just_audio/just_audio.dart';

import '../../features/playback/audio_engine.dart';
import '../../features/playback/playback_recovery.dart';
import 'audio_notification.dart';
import 'audio_session_policy.dart';
import 'audio_source_validation.dart';
import 'just_audio_transport.dart';
import 'notification_permission.dart';
import 'rhine_audio_handler.dart';

/// Real [AudioEngine] built on `just_audio` (playback), `audio_service`
/// (foreground service, media session and notification) and `audio_session`
/// (focus, interruptions, noisy devices).
///
/// Lifecycle is explicit:
/// * construction starts bootstrap; [ready] completes when it has finished;
/// * [load] auto-starts playback unless [AudioRequest.startPaused] is set,
///   because `PlaybackController` expects its prepare path to begin playback;
///   explicit [play]/[pause] during a slow load still override that decision;
/// * [dispose] makes every later call a no-op (except [load], which throws).
class JustAudioEngine implements AudioEngine {
  factory JustAudioEngine({
    AudioServiceConfig serviceConfig = const AudioServiceConfig(),
    NotificationPermissionRequester notificationPermissionRequester =
        const MethodChannelNotificationPermissionRequester(),
  }) {
    final current = _instance;
    if (current != null && !current.isDisposed) {
      return current;
    }
    if (_serviceInitializationAttempted) {
      throw StateError(
        'audio_service 只能在本 isolate 初始化一次；引擎销毁后无法重新创建，'
        '请重启应用进程。',
      );
    }
    final engine = JustAudioEngine._(
      serviceConfig,
      notificationPermissionRequester,
    );
    _instance = engine;
    return engine;
  }

  JustAudioEngine._(
    this._serviceConfig,
    this._notificationPermissionRequester,
  ) {
    _handler = RhineAudioHandler(
      onPlay: play,
      onPause: pause,
      onStop: _handleNotificationStop,
      onNext: _handleNotificationNext,
      onPrevious: _handleNotificationPrevious,
      onSeek: seek,
      onSelectQueueItem: _handleNotificationSelectQueueItem,
    );
    _ready = _bootstrap();
  }

  static JustAudioEngine? _instance;
  static bool _serviceInitializationAttempted = false;

  final AudioServiceConfig _serviceConfig;
  final NotificationPermissionRequester _notificationPermissionRequester;
  final AudioSessionPolicy _policy = AudioSessionPolicy();
  final StreamController<AudioEngineStatus> _statusController =
      StreamController<AudioEngineStatus>.broadcast();
  final List<StreamSubscription<Object?>> _subscriptions =
      <StreamSubscription<Object?>>[];

  late final RhineAudioHandler _handler;
  late final Future<void> _ready;

  AudioSession? _session;
  JustAudioTransport? _transport;
  Object? _bootstrapError;
  bool _disposed = false;
  bool _notificationPermissionRequested = false;

  Duration _position = Duration.zero;
  // 换源期间忽略旧音源的 position 流，避免把上一首的位置当作新音源起点。
  bool _loadingSource = false;
  // load 已受理但还在等 bootstrap/transport 就绪；此时还没有音源，但中断/拔耳机
  // 已应被视为作用于本次加载意图，否则初始化窗口内的事件会被漏掉。
  bool _loadRequested = false;
  // 每次换源/停止都会自增；旧音源的异步结果凭此判断是否已被取代。
  int _sourceGeneration = 0;
  // 换源期间用户主动按下的暂停/播放意图；load 尾部据此覆盖调用时冻结的 startPaused。
  bool _pauseRequestedWhileLoading = false;
  bool _playRequestedWhileLoading = false;
  // 中断开始前的显式播放意图；中断在 load 结束前结束时用它恢复，避免用户
  // 在来电前按下的播放被 _recordPauseWhileLoading 永久吞掉。
  bool _playIntentBeforeInterruption = false;
  // 引擎侧的中断状态：来电/未知中断开始即置位，结束才清除。
  // 它不随 onScopeSwitch 清除，因此 stop() 之后的新 load 仍知道中断尚未结束。
  bool _interruptionActive = false;
  // 起播请求已发出但播放器尚未确认 playing=true 的窗口。此窗口内
  // _loadingSource 已为 false、_playing 仍为 false，必须靠它让拔耳机/来电
  // 仍能取消起播，而不是等到声音已经送出。
  bool _startPending = false;
  // transport.play() 已经调用；用于区分“起播前的 paused 事件”和起播后的暂停/失败。
  bool _startPlayRequested = false;
  // 起播令牌：暂停/停止/新的起播都会自增，异步 setVolume 返回后据此取消过期起播。
  int _startEpoch = 0;
  // 本次 load 调用时的 startPaused；换源窗口内用于还原“本来是否该起播”。
  bool _loadingStartPaused = false;
  Duration? _duration;
  bool _playing = false;
  bool _completed = false;
  bool _hasSource = false;
  ProcessingState _processingState = ProcessingState.idle;

  Future<void> Function()? _onNext;
  Future<void> Function()? _onPrevious;
  Future<void> Function(int index)? _onSelectQueueItem;
  Future<void> Function()? _onStop;

  /// 当前正在播放，或本次 load 完成后按既有意图应当起播。
  ///
  /// 换源窗口内 _playing 已被置 false；若策略只看它，拔耳机/来电就会被
  /// 当成“未播放”而放过，load 尾部仍会自动起播并可能从扬声器外放。
  bool get _playbackActiveOrIntended {
    // 播放完成后的 _playing 仍为 true（just_audio 语义），但此时不应再触发
    // 中断暂停/恢复；真正的下一次起播会在 play() 里清掉 _completed。
    if (_playing && !_completed) {
      return true;
    }
    if (_startPending || _startPlayRequested) {
      return true;
    }
    if (!_loadingSource && !_loadRequested) {
      return false;
    }
    if (_playRequestedWhileLoading) {
      return true;
    }
    return !_loadingStartPaused && !_pauseRequestedWhileLoading;
  }

  /// Same singleton as the factory, but waits for bootstrap and throws when it
  /// failed.
  static Future<JustAudioEngine> create({
    AudioServiceConfig serviceConfig = const AudioServiceConfig(),
    NotificationPermissionRequester notificationPermissionRequester =
        const MethodChannelNotificationPermissionRequester(),
  }) async {
    final engine = JustAudioEngine(
      serviceConfig: serviceConfig,
      notificationPermissionRequester: notificationPermissionRequester,
    );
    await engine.ready;
    final error = engine._bootstrapError;
    if (error != null) {
      throw StateError('音频服务初始化失败：$error');
    }
    if (engine.isDisposed) {
      throw StateError('音频服务在初始化期间已被释放');
    }
    return engine;
  }

  /// Completes when bootstrap finished. It never completes with an error;
  /// bootstrap failures are reported through [statusStream] and [create].
  Future<void> get ready => _ready;

  /// Whether [dispose] already ran.
  bool get isDisposed => _disposed;

  @override
  Stream<AudioEngineStatus> get statusStream => _statusController.stream;

  @override
  Future<void> load(AudioRequest request) async {
    if (_disposed) {
      throw StateError('JustAudioEngine 已释放，无法加载音频');
    }
    final uri = parseHttpAudioUri(request.url);
    if (uri == null) {
      throw ArgumentError.value(
        request.url,
        'url',
        '仅支持 http/https 音频地址',
      );
    }
    final generation = ++_sourceGeneration;
    _cancelStart();
    _playIntentBeforeInterruption = false;
    // 若上一首因来电/其他中断暂停且中断仍未结束，新的 load 也不能自动起播。
    // _interruptionActive 不随 onScopeSwitch 清除，因为控制器在 play() 里先
    // engine.stop()（会清 pendingResume），再 load()；只看 policy 会永远漏掉。
    final interruptedBeforeLoad =
        _policy.pendingResume || _interruptionActive;
    _pauseRequestedWhileLoading = interruptedBeforeLoad;
    _playRequestedWhileLoading = false;
    _loadingStartPaused = request.startPaused;
    _loadRequested = true;

    await _ready;
    if (_disposed) {
      _loadRequested = false;
      throw StateError('JustAudioEngine 已释放，无法加载音频');
    }
    if (generation != _sourceGeneration) {
      // 本次 load 已被 stop 或更新的 load 取代；新请求拥有 _loadRequested，
      // 这里不能清掉它，也不能继续装载旧音源。
      return;
    }
    final bootstrapError = _bootstrapError;
    if (bootstrapError != null) {
      _loadRequested = false;
      throw StateError('音频服务初始化失败：$bootstrapError');
    }
    final transport = _transport;
    if (transport == null) {
      _loadRequested = false;
      throw StateError('音频传输层尚未就绪');
    }

    _policy.onScopeSwitch();
    _hasSource = true;
    _completed = false;
    _playing = false;
    _position = request.initialPosition < Duration.zero
        ? Duration.zero
        : request.initialPosition;
    _duration = null;
    _processingState = ProcessingState.loading;
    // 先冻结本次换源的起点：pause() 会同步发出旧音源的 position 事件，
    // 若继续使用 _position，新音源会被 seek 到上一首的位置。
    final startPosition = _position;
    _loadingSource = true;
    _loadRequested = false;
    _emit();
    _publishNotificationState();

    // Stop the previous source before replacing it so a failed load can never
    // leave the old track audibly playing under new metadata.
    await _pausePlayback();
    // 暂停旧音源期间可能又开始了新的 load/stop；此时绝不能把旧音源装回播放器。
    if (_disposed || generation != _sourceGeneration) {
      return;
    }

    try {
      final duration = await transport.load(
        uri,
        headers: request.headers,
        initialPosition: startPosition,
      );
      if (_disposed || generation != _sourceGeneration) {
        // 已被新的 load/stop 取代：旧音源的结果不得覆盖新音源状态。
        return;
      }
      _loadingSource = false;
      if (duration != null && duration > Duration.zero) {
        _duration = duration;
      }
    } catch (error) {
      if (_disposed || generation != _sourceGeneration) {
        // 已被 stop() 或新的 load 取代：这是调用方主动取消，不向控制器抛错。
        return;
      }
      _loadingSource = false;
      _loadRequested = false;
      _hasSource = false;
      _playing = false;
      _completed = false;
      _duration = null;
      _cancelStart();
      _playIntentBeforeInterruption = false;
      _processingState = ProcessingState.idle;
      _emit(error: error, recoverable: isRetryablePlaybackError(error));
      // 加载失败时通知不能停留在 loading；否则媒体通知/前台服务会一直显示加载中。
      _publishNotificationError(error);
      rethrow;
    }

    // 旧音源在换源窗口内发出的 completed 不能算到新音源头上。
    _completed = false;

    // 以换源期间最后一次用户意图为准，而不是调用 load 时冻结的 startPaused。
    final shouldPause = request.startPaused
        ? !_playRequestedWhileLoading
        : _pauseRequestedWhileLoading;
    _pauseRequestedWhileLoading = false;
    _playRequestedWhileLoading = false;
    _playIntentBeforeInterruption = false;
    if (shouldPause) {
      // 安全取舍：若来电/拔耳机跨越 load 结束，这里把隐式中断暂停固化为显式
      // 暂停（suppressAutoResume=true），通话结束后宁可保持暂停也不自动外放。
      // 若产品要求通话结束自动续播，应新增 onImplicitPause()，不能复用本分支。
      _policy.onExplicitPause();
      await _pausePlayback();
    } else {
      _policy.onExplicitPlay();
      await _startTransportPlayback(generation: generation);
    }
    if (_disposed || generation != _sourceGeneration) {
      return;
    }
    _emit();
    _publishNotificationState();
  }

  @override
  Future<void> play() async {
    if (_disposed || !_hasSource) {
      return;
    }
    _policy.onExplicitPlay();
    if (_loadingSource) {
      // 新音源仍在加载：先记录用户意图，由 load 尾部起播，避免拉起旧音源。
      _playRequestedWhileLoading = true;
      _pauseRequestedWhileLoading = false;
      return;
    }
    _completed = false;
    _emit();
    _publishNotificationState();
    await _startTransportPlayback();
  }

  @override
  Future<void> pause() async {
    if (_disposed) {
      return;
    }
    // 起播可能还卡在 setVolume 的异步窗口里；先取消令牌，避免暂停后又被拉起。
    _cancelStart();
    _policy.onExplicitPause();
    if (_loadingSource) {
      // 慢速加载中用户按了暂停：记录意图，load 尾部不得再自动起播。
      _pauseRequestedWhileLoading = true;
      _playRequestedWhileLoading = false;
    }
    await _pausePlayback();
    _emit();
    _publishNotificationState();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed || !_hasSource) {
      return;
    }
    final transport = _transport;
    if (transport == null) {
      return;
    }
    final generation = _sourceGeneration;
    final target = _clampPosition(position);
    _position = target;
    _emit();
    _publishNotificationState();
    try {
      await transport.seek(target);
    } catch (error) {
      // 换源/停止后旧 seek 的失败不能算到新音源头上。
      if (_disposed || !_hasSource || generation != _sourceGeneration) {
        return;
      }
      _reportPlaybackError(error);
    }
  }

  @override
  Future<void> stop() async {
    if (_disposed) {
      return;
    }
    _cancelStart();
    _policy.onScopeSwitch();
    _sourceGeneration++;
    _loadingSource = false;
    _loadRequested = false;
    _hasSource = false;
    _completed = false;
    _playing = false;
    _position = Duration.zero;
    _duration = null;
    _processingState = ProcessingState.idle;
    _emit();
    final transport = _transport;
    if (transport != null) {
      try {
        await transport.stop();
      } catch (error) {
        debugPrint('JustAudioEngine stop failed: $error');
      }
    }
    _publishNotificationState();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _cancelStart();
    _loadRequested = false;
    _playIntentBeforeInterruption = false;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();

    final session = _session;
    _session = null;
    if (session != null) {
      try {
        await session.setActive(false);
      } catch (error) {
        debugPrint('JustAudioEngine session release failed: $error');
      }
    }

    final transport = _transport;
    _transport = null;
    if (transport != null) {
      try {
        await transport.dispose();
      } catch (error) {
        debugPrint('JustAudioEngine transport dispose failed: $error');
      }
    }

    _handler.publishPlayback(
      playing: false,
      processingState: AudioProcessingState.idle,
      position: Duration.zero,
    );
    _handler.clearMediaItem();
    _handler.clearQueue();

    if (!_statusController.isClosed) {
      await _statusController.close();
    }
    if (identical(_instance, this)) {
      _instance = null;
    }
  }

  /// Binds notification actions to the app's existing controllers.
  ///
  /// Passing `null` disables that action; this method never creates a queue
  /// or a synthetic next/previous implementation.
  ///
  /// [onStop] should call `PlaybackController.stop`, not [stop]: only the
  /// controller can invalidate its own generation, so binding the engine's
  /// stop directly leaves an in-flight load looking successful to the
  /// controller (the engine is already idle by then).
  void bindNotificationCallbacks({
    Future<void> Function()? onNext,
    Future<void> Function()? onPrevious,
    Future<void> Function(int index)? onSelectQueueItem,
    Future<void> Function()? onStop,
  }) {
    _onNext = onNext;
    _onPrevious = onPrevious;
    _onSelectQueueItem = onSelectQueueItem;
    _onStop = onStop;
  }

  /// Publishes the current track metadata to the notification/media session.
  void updateNowPlaying(AudioQueueItem item) {
    if (_disposed) {
      return;
    }
    _handler.publishMediaItem(item.toMediaItem());
  }

  /// Publishes the real queue so notification skip actions can refer to rows.
  void updateQueue(
    List<AudioQueueItem> items, {
    int? currentIndex,
    String? title,
  }) {
    if (_disposed) {
      return;
    }
    final mediaItems = <MediaItem>[
      for (final item in items) item.toMediaItem(),
    ];
    _handler.publishQueue(mediaItems, index: currentIndex, title: title);
    _publishNotificationState();
  }

  /// Removes now-playing/queue metadata from the notification.
  void clearNotification() {
    if (_disposed) {
      return;
    }
    _handler.clearMediaItem();
    _handler.clearQueue();
  }

  Future<void> _bootstrap() async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      final session = await AudioSession.instance;
      await session.configure(
        AudioSessionConfiguration.music().copyWith(
          androidWillPauseWhenDucked: false,
        ),
      );
      if (_disposed) {
        return;
      }
      _session = session;
      _subscriptions.add(
        session.interruptionEventStream.listen(_onInterruptionEvent),
      );
      _subscriptions.add(
        session.becomingNoisyEventStream.listen((_) => _onBecomingNoisy()),
      );

      _serviceInitializationAttempted = true;
      await AudioService.init<RhineAudioHandler>(
        builder: () => _handler,
        config: _serviceConfig,
      );
      if (_disposed) {
        return;
      }

      final transport = JustAudioTransport();
      _transport = transport;
      _subscriptions.add(
        transport.playerStateStream.listen(_onPlayerState),
      );
      _subscriptions.add(transport.positionStream.listen(_onPosition));
      _subscriptions.add(transport.durationStream.listen(_onDuration));
      _subscriptions.add(transport.errorStream.listen(_onPlayerError));
      _emit();
      _publishNotificationState();
    } catch (error, stack) {
      _bootstrapError = error;
      debugPrint('JustAudioEngine bootstrap failed: $error');
      debugPrintStack(stackTrace: stack);
      if (!_disposed) {
        _emit(error: error, recoverable: false);
      }
    }
  }

  void _onInterruptionEvent(AudioInterruptionEvent event) {
    if (_disposed) {
      return;
    }
    if (event.begin) {
      if (event.type == AudioInterruptionType.pause) {
        // 独立于 AudioSessionPolicy 记录“中断仍 active”。控制器的 play() 会先
        // stop() 清掉 policy.pendingResume，只有引擎自己的标记能跨换源保留。
        // 只认 pause：它必有配对的 GAIN/end；unknown（AUDIOFOCUS_LOSS）可能
        // 因系统 abandonAudioFocus 而永远等不到 end，置位会让后续换源永久静音。
        _interruptionActive = true;
      }
      final action = _policy.onInterruptionBegan(
        event.type,
        playing: _playbackActiveOrIntended,
      );
      if (action == AudioDuckAction.pause) {
        // 加载/起播窗口内来电：先保存用户此前的播放意图，再记录暂停并取消起播。
        // 重复 begin 时 _playRequestedWhileLoading 可能已被前一次
        // _recordPauseWhileLoading 清成 false；只要任一次记录过显式播放，
        // 都应保留 true，供中断结束时恢复。
        _playIntentBeforeInterruption =
            _playIntentBeforeInterruption || _playRequestedWhileLoading;
        _cancelStart();
        _recordPauseWhileLoading();
        unawaited(_pausePlayback());
      } else if (action == AudioDuckAction.duck) {
        unawaited(_applyVolume());
      }
      return;
    }
    // 任何 end 都说明焦点状态已变化；duck 型 end 也必须清掉 pause 型 begin
    // 留下的标记，否则导航 duck 后接电话会把标记粘住。
    _interruptionActive = false;
    final action = _policy.onInterruptionEnded(event.type);
    if (action == AudioResumeAction.resume) {
      if (_loadingSource || _loadRequested) {
        // 新音源还没装好：恢复用户显式播放意图，由 load 尾部决定是否起播，
        // 不能在这里对尚未加载的播放器调用 play()。
        _pauseRequestedWhileLoading = false;
        if (_playIntentBeforeInterruption) {
          _playRequestedWhileLoading = true;
        }
      } else {
        unawaited(_resumeAfterInterruption());
      }
    } else if (action == AudioResumeAction.unduck) {
      unawaited(_applyVolume());
    }
    _playIntentBeforeInterruption = false;
  }

  void _onBecomingNoisy() {
    if (_disposed) {
      return;
    }
    final action = _policy.onBecomingNoisy(
      playing: _playbackActiveOrIntended,
    );
    if (action == AudioDuckAction.pause) {
      // 拔耳机/蓝牙断开时若正在换源或起播尚未确认，也必须阻止自动外放。
      _playIntentBeforeInterruption = false;
      _cancelStart();
      _recordPauseWhileLoading();
      unawaited(_pausePlayback());
    } else if (_startPending || _startPlayRequested) {
      // 兜底：起播窗口内即便策略因播放器状态滞后返回 none，也取消起播并暂停。
      _playIntentBeforeInterruption = false;
      _cancelStart();
      unawaited(_pausePlayback());
    }
    unawaited(_applyVolume());
  }

  void _onPlayerState(PlayerState state) {
    // 停止或加载失败后没有音源，迟到的旧音源事件不得再改写状态。
    if (_disposed || !_hasSource) {
      return;
    }
    // 换源窗口内旧音源的 completed 不得写进新音源；新音源完成后由后续事件正常上报。
    if (_loadingSource && state.processingState == ProcessingState.completed) {
      return;
    }
    if (state.playing) {
      // 播放器已确认起播，起播窗口结束；之后的拔耳机/来电走正常 playing 分支。
      _startPending = false;
      _startPlayRequested = false;
    }
    _playing = state.playing;
    _processingState = state.processingState;
    _completed = state.processingState == ProcessingState.completed;
    if (_completed) {
      _policy.onCompleted();
    }
    _emit();
    _publishNotificationState();
  }

  void _onPosition(Duration position) {
    // 换源期间以及停止后（无音源）都不接受旧音源的位置事件。
    if (_disposed || _loadingSource || !_hasSource) {
      return;
    }
    _position = _clampPosition(position);
    _emit();
  }

  void _onDuration(Duration? duration) {
    // 换源期间时长以 setAudioSource 的返回值为准，避免沿用旧音源时长；
    // 停止后没有音源，迟到事件同样不接受。
    if (_disposed ||
        _loadingSource ||
        !_hasSource ||
        duration == null ||
        duration <= Duration.zero) {
      return;
    }
    _duration = duration;
    _emit();
    _publishNotificationState();
  }

  void _onPlayerError(PlayerException error) {
    // 换源窗口内的错误由 load 的 catch 统一上报；停止/失败后没有音源，迟到错误同样忽略。
    if (_disposed || !_hasSource || _loadingSource) {
      return;
    }
    _reportPlaybackError(error);
  }

  void _beginStart() {
    _startEpoch++;
    _startPending = true;
    _startPlayRequested = false;
  }

  void _cancelStart() {
    _startEpoch++;
    _startPending = false;
    _startPlayRequested = false;
  }

  void _finishStart(int epoch) {
    if (epoch != _startEpoch) {
      return;
    }
    _startPending = false;
    _startPlayRequested = false;
  }

  void _recordPauseWhileLoading() {
    if (!_loadingSource && !_loadRequested) {
      return;
    }
    _pauseRequestedWhileLoading = true;
    _playRequestedWhileLoading = false;
  }

  Future<void> _resumeAfterInterruption() async {
    if (_disposed || !_hasSource) {
      return;
    }
    await _startTransportPlayback();
  }

  Future<void> _startTransportPlayback({int? generation}) async {
    if (_disposed) {
      return;
    }
    _beginStart();
    final startEpoch = _startEpoch;
    await _applyVolume();
    // 音量设置是平台通道异步调用；期间拔耳机/来电/用户暂停都会 _cancelStart()，
    // 因而这里必须先验令牌再调用 transport.play()，不能只依赖 getter。
    if (_disposed ||
        startEpoch != _startEpoch ||
        !_startPending ||
        (generation != null && generation != _sourceGeneration) ||
        (generation == null && !_hasSource)) {
      return;
    }
    unawaited(_ensureNotificationPermission());
    final transport = _transport;
    if (transport == null) {
      _cancelStart();
      return;
    }
    _startPlayRequested = true;
    unawaited(_playTransport(
      transport,
      generation: generation,
      startEpoch: startEpoch,
    ));
  }

  Future<void> _playTransport(
    JustAudioTransport transport, {
    int? generation,
    int? startEpoch,
  }) async {
    try {
      // `play()` only completes when playback is paused, stopped or finished,
      // so it is intentionally detached from the caller's future.
      await transport.play();
    } on PlayerInterruptedException {
      // Another load/pause/stop superseded this play request; not an error.
    } catch (error) {
      // 旧音源的播放失败不能污染已经换上的新音源状态。
      if (generation != null && generation != _sourceGeneration) {
        return;
      }
      _reportPlaybackError(error);
    } finally {
      if (startEpoch != null) {
        _finishStart(startEpoch);
      }
    }
  }

  Future<void> _pausePlayback() async {
    final transport = _transport;
    if (transport == null) {
      return;
    }
    try {
      await transport.pause();
    } catch (error) {
      debugPrint('JustAudioEngine pause failed: $error');
    }
  }

  Future<void> _applyVolume() async {
    final transport = _transport;
    if (transport == null) {
      return;
    }
    try {
      await transport.setVolume(
        _policy.ducked ? AudioSessionPolicy.duckedVolume : 1.0,
      );
    } catch (error) {
      debugPrint('JustAudioEngine volume update failed: $error');
    }
  }

  Future<void> _ensureNotificationPermission() async {
    if (_notificationPermissionRequested || _disposed) {
      return;
    }
    _notificationPermissionRequested = true;
    try {
      await _notificationPermissionRequester.requestNotificationPermission();
    } catch (error) {
      // Denial or a missing host channel only hides the notification.
      debugPrint('JustAudioEngine notification permission failed: $error');
    }
  }

  Future<void> _handleNotificationStop() async {
    final callback = _onStop;
    if (callback != null) {
      await _invokeExternal(callback);
      return;
    }
    await stop();
  }

  Future<void> _handleNotificationNext() async {
    final callback = _onNext;
    if (callback != null) {
      await _invokeExternal(callback);
    }
  }

  Future<void> _handleNotificationPrevious() async {
    final callback = _onPrevious;
    if (callback != null) {
      await _invokeExternal(callback);
    }
  }

  Future<void> _handleNotificationSelectQueueItem(int index) async {
    final callback = _onSelectQueueItem;
    if (callback != null) {
      try {
        await callback(index);
      } catch (error) {
        debugPrint('JustAudioEngine queue selection failed: $error');
      }
    }
  }

  Future<void> _invokeExternal(Future<void> Function() callback) async {
    try {
      await callback();
    } catch (error) {
      debugPrint('JustAudioEngine notification callback failed: $error');
    }
  }

  void _reportPlaybackError(Object error) {
    if (_disposed) {
      return;
    }
    _cancelStart();
    _playing = false;
    _completed = false;
    _processingState = ProcessingState.idle;
    _emit(error: error, recoverable: isRetryablePlaybackError(error));
    _publishNotificationError(error);
  }

  void _publishNotificationState() {
    if (_disposed) {
      return;
    }
    final index = _handler.queueIndex;
    _handler.publishPlayback(
      playing: _playing,
      processingState: _mapProcessingState(_processingState),
      position: _position,
      bufferedPosition: _transport?.bufferedPosition ?? Duration.zero,
      queueIndex: index >= 0 ? index : null,
    );
  }

  void _publishNotificationError(Object error) {
    // just_audio 的 PlayerException.code 是非空 int；非 PlayerException 用 -1 兜底。
    final code = error is PlayerException ? error.code : -1;
    final message = error is PlayerException
        ? (error.message ?? error.toString())
        : error.toString();
    _handler.publishPlayback(
      playing: false,
      processingState: AudioProcessingState.error,
      position: _position,
      bufferedPosition: _transport?.bufferedPosition ?? Duration.zero,
      errorCode: code,
      errorMessage: message,
    );
  }

  void _emit({Object? error, bool recoverable = true}) {
    if (_disposed || _statusController.isClosed) {
      return;
    }
    final duration = _duration ?? Duration.zero;
    _statusController.add(
      AudioEngineStatus(
        position: _clampPosition(_position),
        duration: duration,
        playing: _playing,
        seekable: duration > Duration.zero,
        completed: _completed,
        error: error,
        recoverable: error == null ? true : recoverable,
      ),
    );
  }

  Duration _clampPosition(Duration value) {
    if (value < Duration.zero) {
      return Duration.zero;
    }
    final duration = _duration;
    if (duration != null &&
        duration > Duration.zero &&
        value > duration) {
      return duration;
    }
    return value;
  }

  AudioProcessingState _mapProcessingState(ProcessingState state) {
    switch (state) {
      case ProcessingState.idle:
        return AudioProcessingState.idle;
      case ProcessingState.loading:
        return AudioProcessingState.loading;
      case ProcessingState.buffering:
        return AudioProcessingState.buffering;
      case ProcessingState.ready:
        return AudioProcessingState.ready;
      case ProcessingState.completed:
        return AudioProcessingState.completed;
    }
  }
}
