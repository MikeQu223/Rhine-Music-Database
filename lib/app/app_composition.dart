/// 生产组合根：唯一持有账号作用域运行时与全部控制器。
library;

import 'dart:async';

import 'package:flutter/material.dart' hide SearchController;
import 'package:flutter/services.dart';

import '../bridge/bridge_types.dart';
import '../bridge/music_gateway.dart';
import '../cache/scoped_response_cache.dart';
import '../data/cache_store.dart';
import '../data/credential_store.dart';
import '../data/key_value_store.dart';
import '../data/session_store.dart';
import '../data/settings_store.dart';
import '../domain/domain.dart';
import '../domain/models/session.dart';
import '../persistence/session_persistence.dart';
import '../features/accounts/accounts.dart';
import '../features/accounts/domain/account_store.dart';
import '../features/content/content.dart';
import '../features/discover/discover.dart';
import '../features/library/library.dart';
import '../features/lyrics/lyrics.dart';
import '../features/playback/audio_engine.dart';
import '../features/playback/playback.dart';
import '../features/queue/queue.dart';
import '../features/search/search.dart';
import '../features/settings/settings.dart';
import '../scene/scene_backend.dart';
import '../ui/core/images/rhine_cover_cache.dart';
import 'app_audio_notifications.dart';
import 'app_bridge_lifecycle.dart';
import 'app_detail_actions.dart';
import 'app_detail_page_host.dart';
import 'app_effects.dart';
import 'app_gateways.dart';
import 'app_media_actions.dart';
import 'app_response_cache.dart';
import 'app_router.dart';
import 'app_sheets.dart';
import 'app_storage.dart';
// 网关 barrel 的账号/会话持久化实现与本文件使用的 app_storage 版本同名；
// 生产组合根只装配 app_storage 版本，避免同名类型遮蔽带来的歧义。
import 'gateways/gateways.dart' hide KeyValueAccountStore, KeyValueSessionPreferences;

enum BootPhase { idle, loading, ready, failed }

/// 组合根只接受端口实例：生产入口负责提供真实 transport/platform/audio 实现。
class AppComposition extends ChangeNotifier {
  AppComposition({
    required KeyValueStore storage,
    required CredentialStore credentials,
    required AudioEngine audioEngine,
    required LocalCollectionsStore collections,
    required BridgeChannel channel,
    KeyValuePreferencesStore? preferencesStore,
    PlaybackNotificationPort? notifications,
    Future<void> Function(KugouEdition edition)? setChannelEdition,
    bool Function()? isChannelFatal,
    bool disposeAudioEngine = false,
    SceneBackendProvider? scene,
    AccountScope initialScope = const AccountScope(MusicProvider.netease),
    SessionStore? sessionStore,
    JsonCacheStore? cacheStore,
    ScopedResponseCache? responseCache,
    RhineCoverCache? coverCache,
    Future<void> Function()? clearPersistedCaches,
    void Function(String message)? log,
  })  : _storage = storage,
        _credentials = credentials,
        _audio = audioEngine,
        _collections = collections,
        _channel = channel,
        _preferences = preferencesStore,
        _notificationPort = notifications,
        _setChannelEdition = setChannelEdition,
        _isChannelFatal = isChannelFatal,
        _disposeAudioEngine = disposeAudioEngine,
        _sessionStore = sessionStore,
        _cacheStore = cacheStore,
        _coverCache = coverCache,
        _clearPersistedCaches = clearPersistedCaches,
        _scope = initialScope,
        _log = log,
        scene = scene ?? SceneBackendProvider() {
    preferences = _preferences ?? KeyValuePreferencesStore(_storage, log: log);
    settingsStore = SettingsStore(_storage);
    history = JsonPlaybackHistoryStore(preferences);
    final ScopedResponseCache? scopedResponseCache = responseCache;
    _responseCache = scopedResponseCache == null
        ? null
        : ResponseCacheClient(
            cache: scopedResponseCache,
            // 延迟读取 session：作用域键只在真实请求发生时求值。
            // 仅当账号属于该缓存作用域的 provider 时才写入 uid；跨平台条目
            // 必须用匿名键，不能把当前平台的账号 uid 记到别的 provider 下。
            scopeKeyOf: (AccountScope scope) => responseCacheScopeKey(
              scope,
              uid: session.account.provider == scope.provider
                  ? session.account.uid
                  : '',
            ),
            log: log,
          );
    // 唯一的热通道包装：GatewayRuntime 的协调器与网关都看到同一份 lifecycle，
    // 不会因为订阅晚到而丢掉首个 ready/exit 事件。
    _lifecycleChannel = LifecycleReplayChannel(_channel);
    _runtime = GatewayRuntime(
      channel: _lifecycleChannel,
      credentials: _credentials,
      onEditionChanged: _setChannelEdition,
      onHealth: _onHealth,
      log: log,
    );
    _detailRepository = RuntimeDetailRepository(
      _runtime,
      () => _scope,
      responseCache: _responseCache,
    );
    _playbackRepository = RuntimePlaybackRepository(
      _runtime,
      () => _scope,
      responseCache: _responseCache,
    );
    _lyricsRepository = RuntimeLyricsRepository(
      _runtime,
      () => _scope,
      cacheStore: _cacheStore,
      log: log,
    );
    _libraryGateway = RuntimeLibraryGateway(
      _runtime,
      () => _scope,
      responseCache: _responseCache,
    );
    _discoverGateway = RuntimeDiscoverGateway(
      runtime: _runtime,
      scopeOf: () => _scope,
      history: history,
      responseCache: _responseCache,
    );
    effects = AppSettingsEffects();
    router = AppRouter(navigatorKey: navigatorKey);
    router.coverProvider = _coverImage;
    session = SessionController(
      gateway: BridgeLoginGateway(_runtime),
      store: KeyValueAccountStore(_storage, log: log),
      preferences: KeyValueSessionPreferences(_storage, log: log),
      onScopeChanged: _handleScopeChanged,
      onAccountChanged: _handleAccountChanged,
      onLogout: _handleLogout,
    );
    settings = SettingsController(
      readPreference: (String key) async => preferences.getString(key),
      writePreference: preferences.setString,
      effects: effects,
      provider: initialScope.provider,
    );
    queue = PlaybackQueueController(
      queue: PlaybackQueue(
        provider: initialScope.provider,
        fetcher: CallbackQueueTrackFetcher(_fetchTracks),
      ),
      history: history,
    );
    playback = PlaybackController(
      engine: _audio,
      resolver: RuntimePlaybackResolver(_runtime, () => _scope),
      queue: queue.queue,
      preferences: preferences,
      history: history,
    );
    playbackNotifications = _notificationPort == null
        ? null
        : AppPlaybackNotifications(
            playback: playback,
            queue: queue,
            port: _notificationPort,
          );
    sirenCollections = SirenCollectionController(store: _collections);
    actions = AppMediaActions(
      playback: playback,
      queue: queue,
      detailRepository: () => _detailRepository,
      library: () => _libraryGateway,
      libraryController: () => library,
      setSubscribed: _libraryGateway.setSubscribed,
      siren: sirenCollections,
      account: () => session.account,
      router: router,
      onAddToPlaylist: _addToPlaylist,
      clipboard: _copyText,
      noteUserIntent: _noteUserIntent,
      appendOnPlay: () => effects.singlePlayMode.value == 'append',
    );
    detailActions = AppContentDetailActions(actions);
    router.detailBuilder = (MediaItem item) => AppDetailPageHost(
          item: item,
          detailRepository: () => _detailRepository,
          playbackRepository: () => _playbackRepository,
          actions: detailActions,
          playback: playback,
          router: router,
          autoplay: () => effects.detailAutoplay.value,
          coverProvider: _coverImage,
        );
    discover = _buildDiscover();
    search = _buildSearch();
    lyrics = _buildLyrics();
    library = _buildLibrary();
    runtime = _SettingsRuntime(this);
    effects.attach(runtime);
    playback.onCurrentTrackChanged = _onTrackChanged;
    playback.onPositionChanged = _onPosition;
    final SessionStore? store = _sessionStore;
    _sessionPersistence = store == null
        ? null
        : SessionPersistenceController(
            store: store,
            capturePlayback: playback.sessionState,
            readScope: () => SessionScope.fromAccountScope(
              _scope,
              uid: session.account.uid,
            ),
            readBrowse: _captureBrowse,
            onError: (SessionPersistenceError error) =>
                log?.call('session.' + error.message),
          );
  }

  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  final KeyValueStore _storage;
  final CredentialStore _credentials;
  final AudioEngine _audio;
  final LocalCollectionsStore _collections;
  final KeyValuePreferencesStore? _preferences;
  final PlaybackNotificationPort? _notificationPort;
  final Future<void> Function(KugouEdition edition)? _setChannelEdition;
  final bool Function()? _isChannelFatal;
  final bool _disposeAudioEngine;
  final SessionStore? _sessionStore;
  final JsonCacheStore? _cacheStore;
  late final ResponseCacheClient? _responseCache;
  final RhineCoverCache? _coverCache;
  final Future<void> Function()? _clearPersistedCaches;
  final void Function(String message)? _log;
  final SceneBackendProvider scene;

  final BridgeChannel _channel;
  late final LifecycleReplayChannel _lifecycleChannel;
  late final GatewayRuntime _runtime;
  late final RuntimeDetailRepository _detailRepository;
  late final RuntimePlaybackRepository _playbackRepository;
  late final RuntimeLyricsRepository _lyricsRepository;
  late final RuntimeLibraryGateway _libraryGateway;
  late final RuntimeDiscoverGateway _discoverGateway;
  AccountScope _scope;

  late final KeyValuePreferencesStore preferences;
  late final SettingsStore settingsStore;
  late final PlaybackHistoryStore history;
  late final AppSettingsEffects effects;
  late final SessionController session;
  late final SettingsController settings;
  late final PlaybackQueueController queue;
  late final PlaybackController playback;
  late final AppPlaybackNotifications? playbackNotifications;
  late final SirenCollectionController sirenCollections;
  late final AppMediaActions actions;
  late final AppContentDetailActions detailActions;
  late final AppRouter router;
  late final _SettingsRuntime runtime;
  late DiscoverController discover;
  late SearchController search;
  late LyricsController lyrics;
  late LibraryController library;
  static const int _pauseRestore = 1 << 0;
  static const int _pauseBootRetry = 1 << 1;
  static const int _pauseScopeSwitch = 1 << 2;
  static const int _pauseScopeFailure = 1 << 3;

  SessionPersistenceController? _sessionPersistence;
  final List<Listenable> _sessionListeners = <Listenable>[];
  Timer? _sessionSaveTimer;
  Future<void>? _sessionRestore;
  Future<void>? _scopeChange;
  int _scopeChangeGeneration = 0;
  int _playbackIntentToken = 0;
  VoidCallback? _playbackIntentListener;
  int _sessionSavePauseReasons = 0;
  Object? _scopeFailureError;
  bool _bootRunning = false;
  bool _sessionRestored = false;
  bool _disposed = false;

  BootPhase _phase = BootPhase.idle;
  Object? _bootError;
  bool _bootRetried = false;
  BridgeHealth _health = BridgeHealth.idle;
  String _healthDetail = '';

  BootPhase get bootPhase => _phase;
  Object? get bootError => _bootError;
  bool get isReady => _phase == BootPhase.ready;
  BridgeHealth get bridgeHealth => _health;
  String get bridgeDetail => _healthDetail;
  AccountScope get scope => _scope;

  @visibleForTesting
  bool get sessionSavePaused => _sessionSavePauseReasons != 0;

  @visibleForTesting
  Future<void> get scopeChangeSettled => _scopeChange ?? Future<void>.value();

  DiscoverController _buildDiscover() => DiscoverController(
        provider: _scope.provider,
        loadPage: _discoverGateway.page,
        loadCategories: (DiscoverRequest request) => _discoverGateway.categories(),
        loadHistory: _discoverGateway.history,
        signedIn: session.account.isSignedIn,
      );

  SearchController _buildSearch() => SearchController(
        gateway: CachedSearchGateway(
          inner: BridgeSearchGateway(_runtime),
          responseCache: _responseCache,
          scopeOf: () => _scope,
        ),
        provider: _scope.provider,
        onAuthExpired: session.markLoginExpired,
      );

  LyricsController _buildLyrics() => LyricsController(
        repository: _lyricsRepository,
        preferences: preferences,
      );

  LibraryController _buildLibrary() => LibraryController(
        gateway: _libraryGateway,
        account: _libraryAccount(),
        onAuthExpired: session.markLoginExpired,
      );

  Account _libraryAccount() => session.account.isSignedIn
      ? session.account
      : Account.guest(_scope.provider);

  Future<void> bootstrap() async {
    if (_phase == BootPhase.loading || _phase == BootPhase.ready) {
      return;
    }
    await _runBoot();
  }

  Future<void> retryBoot() async {
    if (_phase == BootPhase.loading || _phase == BootPhase.ready) {
      return;
    }
    if (_isChannelFatalNow() || _health == BridgeHealth.unrecoverable) {
      _phase = BootPhase.failed;
      _bootError = _fatalBootFailure();
      notifyListeners();
      return;
    }
    _bootRetried = false;
    await _runBoot();
  }

  Future<void> _runBoot() async {
    if (_health == BridgeHealth.unrecoverable) {
      _phase = BootPhase.failed;
      _bootError = _fatalBootFailure();
      _bootRunning = false;
      notifyListeners();
      return;
    }
    _phase = BootPhase.loading;
    _bootError = null;
    _bootRunning = true;
    notifyListeners();
    try {
      await preferences.hydrate();
      // 先亲手启动通道：start 自身幂等，协调器随后拿到的是同一通道的
      // replay 包装，不会重复物理启动 node，也不会丢掉首个 ready 事件。
      // 这里失败必须原样抛出：只有尚未启动原生 runtime 的失败才允许重试。
      await _channel.start();
      await session.initialize();
      _adoptSessionScope();
      // 首个租约把唯一网关/协调器预热起来（不发起网络请求）；若原生 runtime
      // 已不可恢复则让它进入 fatal 页，普通账号元数据错误只记录不阻断启动。
      try {
        await _runtime.withGateway(
          _scope,
          (MusicGateway gateway) async {},
        );
      } catch (error, stack) {
        if (_isChannelFatalNow()) {
          rethrow;
        }
        _log?.call('boot.gateway.failed ' + error.toString() + ' ' + stack.toString());
      }
      // 会话恢复必须在 UI 开放前完成：此时没有用户操作，不会把空初态写回。
      // 恢复失败由 helper 归类并只记录日志，绝不阻断启动。
      await _restoreSession();
      await settings.load();
      await _syncSettingsEffects();
      // 启动即预热塞壬本地收藏，避免未知状态被 UI 当成 false 再回写。
      unawaited(sirenCollections.load());
      if (_health == BridgeHealth.unrecoverable || _isChannelFatalNow()) {
        throw _fatalBootFailure();
      }
      if ((_sessionSavePauseReasons & _pauseScopeFailure) == 0) {
        // 启动期间发生的账号清理失败已经发布为可见失败；启动收尾不能把它
        // 覆盖成 ready，否则旧账号数据仍可能被随后自动保存写回。
        _phase = BootPhase.ready;
        _bootError = null;
      } else if (_health != BridgeHealth.unrecoverable &&
          !_isChannelFatalNow()) {
        // 启动重试会先把 phase 置回 loading、清空 _bootError；若这次重试
        // 成功但 scope 失败仍未解决，必须重新发布 failed，不能永久停在
        // loading（bootstrap/retryBoot 都会对 loading early-return）。
        _phase = BootPhase.failed;
        _bootError = _scopeFailureError ?? _bootError;
      }
    } catch (error, stack) {
      final bool fatal = _isChannelFatalNow() || _health == BridgeHealth.unrecoverable;
      _bootError = fatal ? _fatalBootFailure() : error;
      if (!fatal && !_bootRetried) {
        _bootRetried = true;
        try {
          await _resetForRetry();
        } catch (resetError, resetStack) {
          // 重试前的清理失败也必须落到可见 failed，不能永久停在 loading。
          _log?.call(
            'boot.retry.failed ' + resetError.toString() + ' ' + resetStack.toString(),
          );
          _phase = BootPhase.failed;
          _bootError = resetError;
          _bootRunning = false;
          notifyListeners();
          return;
        }
        return _runBoot();
      }
      _phase = BootPhase.failed;
      _log?.call('boot.failed ' + error.toString() + ' ' + stack.toString());
    }
    _bootRunning = false;
    notifyListeners();
  }

  bool _isChannelFatalNow() => _isChannelFatal?.call() ?? false;

  MusicFailure _fatalBootFailure() => const MusicFailure(
        kind: MusicFailureKind.runtimeUnavailable,
        message: '原生运行时已退出，请重启应用进程。',
        retryable: false,
      );

  Future<void> _syncSettingsEffects() async {
    for (final String id in <String>[
      'theme',
      'motion',
      'startup-animation',
      'detail-autoplay',
      'single-play-mode',
      'alternative',
      'quality',
      'archive-mask',
      'disc-rotation',
    ]) {
      await settings.setValue(id, settings.valueOf(id), force: true);
    }
  }

  /// 重试只清理业务现场并再次启动同一通道。绝不能 dispose 协调器/网关：
  /// MusicGateway.dispose 会关闭物理通道并结束唯一的原生 runtime。
  Future<void> _resetForRetry() async {
    // 首次启动失败后的重试会清空业务现场；自动保存必须暂停到用户真正起播，
    // 否则重试成功后的空状态会覆盖掉尚未成功恢复的磁盘会话。
    _pauseSessionSaves(_pauseBootRetry);
    unawaited(playback.stop());
    queue.clear();
    await history.clear();
    lyrics.clear();
    search.clear();
    session.resetLogin();
    _rebuildScopeControllers();
    notifyListeners();
  }

  /// 初始化时 SessionController 可能从持久化里恢复了另一个作用域：先同步采纳，
  /// 再预热网关，避免首个真实请求落到默认 netease 上。
  void _adoptSessionScope() {
    final AccountScope next = session.scope;
    if (next.key != _scope.key) {
      _scope = next;
      _rebuildScopeControllers();
    }
    playback.setProvider(next.provider);
    queue.setProvider(next.provider);
    settings.updateProvider(next.provider, account: session.account);
    library.updateAccount(_libraryAccount());
    discover.setSignedIn(session.account.isSignedIn);
    notifyListeners();
  }

  /// 只重建依赖 provider 的短生命周期控制器；播放、队列、个人库保留实例，
  /// 它们通过各自的 provider/account setter 跟随作用域。
  void _rebuildScopeControllers() {
    search.dispose();
    discover.dispose();
    lyrics.dispose();
    search = _buildSearch();
    discover = _buildDiscover();
    lyrics = _buildLyrics();
    library.updateAccount(_libraryAccount());
    if (_sessionRestored) {
      _bindSessionSaveListeners();
    }
  }

  Future<void> _restoreSession() => _sessionRestore ??= _restoreSessionOnce();

  Future<void> _restoreSessionOnce() async {
    final SessionPersistenceController? persistence = _sessionPersistence;
    if (persistence == null) {
      _sessionRestored = true;
      return;
    }
    final SessionRestoreResult result;
    try {
      result = await persistence.restore(
        apply: (SessionSnapshot snapshot) async {
          await playback.restoreSessionState(snapshot);
        },
      );
    } catch (error, stack) {
      // restore 自身抛出也视为“已尝试且可能已 apply”：重试只复位通道，绝不能
      // 再走一次恢复，把旧快照二次灌进新作用域。
      _sessionRestored = true;
      _pauseSessionSaves(_pauseRestore);
      _log?.call(
        'session.restore-failed ' + error.toString() + ' ' + stack.toString(),
      );
      try {
        await _reconcileAfterFailedRestore();
      } catch (reconcileError, reconcileStack) {
        _log?.call(
          'session.restore-reconcile-failed ' +
              reconcileError.toString() +
              ' ' +
              reconcileStack.toString(),
        );
      }
      if (!_disposed) {
        _bindSessionSaveListeners();
      }
      return;
    }
    _sessionRestored = true;
    if (_disposed) {
      return;
    }
    // apply 已经进入 PlaybackController（它会同步改写 provider/queue）后才失败或
    // 作用域/意图变化的，属于被污染的恢复：先回到当前安全 scope，再暂停自动保存，
    // 等用户真正产生新播放意图后由 _noteUserIntent(playbackChanged:true) 解除。
    final bool mayHaveApplied = result.outcome == SessionRestoreOutcome.applyFailed ||
        (result.snapshot != null &&
            (result.outcome == SessionRestoreOutcome.staleScope ||
                result.outcome == SessionRestoreOutcome.staleUserIntent ||
                result.outcome == SessionRestoreOutcome.readFailed));
    if (mayHaveApplied) {
      _pauseSessionSaves(_pauseRestore);
      // 恢复后的复位失败不能把 memoized restore future 变成永久失败：启动
      // 重试会再次 await 同一个 Future。记录后继续，保存仍由 _pauseRestore
      // 阻断，直到用户真正起播。
      try {
        await _reconcileAfterFailedRestore();
      } catch (reconcileError, reconcileStack) {
        _log?.call(
          'session.restore-reconcile-failed ' +
              reconcileError.toString() +
              ' ' +
              reconcileStack.toString(),
        );
      }
    }
    _log?.call(
      'session.restore.' +
          result.outcome.name +
          (result.restored ? '' : ' ' + (result.error?.message ?? '')),
    );
    _bindSessionSaveListeners();
  }

  Future<void> _reconcileAfterFailedRestore() async {
    try {
      await playback.stop();
    } catch (error, stack) {
      _log?.call('session.reconcile-stop-failed ' + error.toString() + ' ' + stack.toString());
    }
    queue.clear();
    playback.setProvider(_scope.provider);
    queue.setProvider(_scope.provider);
    library.updateAccount(_libraryAccount());
    _log?.call('session.restore.reconciled ' + _scope.key);
  }

  void _bindSessionSaveListeners() {
    _unbindSessionSaveListeners();
    _sessionListeners.addAll(<Listenable>[playback, queue, search, discover]);
    for (final Listenable listenable in _sessionListeners) {
      listenable.addListener(_scheduleSessionSave);
    }
  }

  void _unbindSessionSaveListeners() {
    for (final Listenable listenable in _sessionListeners) {
      listenable.removeListener(_scheduleSessionSave);
    }
    _sessionListeners.clear();
  }

  bool get _sessionSavePaused => _sessionSavePauseReasons != 0;

  void _pauseSessionSaves(int reason) {
    _sessionSavePauseReasons |= reason;
    _sessionSaveTimer?.cancel();
    _sessionSaveTimer = null;
  }

  void _scheduleSessionSave() {
    if (!_sessionRestored ||
        _sessionSavePaused ||
        _disposed ||
        _phase == BootPhase.failed || _phase == BootPhase.loading) {
      return;
    }
    _sessionSaveTimer?.cancel();
    _sessionSaveTimer = Timer(const Duration(milliseconds: 1200), () {
      _sessionSaveTimer = null;
      // 防抖期间可能发生账号切换、恢复失败或退出；落盘前必须重新验一遍。
      if (!_sessionRestored ||
          _sessionSavePaused ||
          _disposed ||
          _phase == BootPhase.failed || _phase == BootPhase.loading) {
        return;
      }
      unawaited(_sessionPersistence?.requestSave());
    });
  }

  void _noteUserIntent(bool playbackChanged) {
    if (!playbackChanged) {
      _sessionPersistence?.noteUserIntent(playbackChanged: false);
      return;
    }
    // AppMediaActions 对播放与仅入队都先报 true。这里先按普通意图记账，等本
    // 同步栈结束确认播放器真的换歌/起播后，才升级为可解除恢复或重试暂停的
    // genuine playback；否则 enqueue 会把“恢复失败后暂停保存”误解除。
    _sessionPersistence?.noteUserIntent(playbackChanged: false);
    final int token = ++_playbackIntentToken;
    final Track? before = playback.current;
    final bool wasActive = playback.playing || playback.loading;

    void confirm() {
      if (token != _playbackIntentToken || _disposed) {
        return;
      }
      final Track? now = playback.current;
      final bool genuine = now != null &&
          (before?.key != now.key ||
              (!wasActive && (playback.playing || playback.loading)));
      if (!genuine) {
        return;
      }
      _playbackIntentToken++;
      _removePlaybackIntentListener();
      _confirmPlaybackIntent();
    }

    _removePlaybackIntentListener();
    _playbackIntentListener = confirm;
    playback.addListener(confirm);
    scheduleMicrotask(() {
      if (token != _playbackIntentToken) {
        return;
      }
      _playbackIntentToken++;
      _removePlaybackIntentListener();
    });
  }

  void _removePlaybackIntentListener() {
    final VoidCallback? listener = _playbackIntentListener;
    if (listener == null) {
      return;
    }
    _playbackIntentListener = null;
    playback.removeListener(listener);
  }

  void _confirmPlaybackIntent() {
    if ((_sessionSavePauseReasons & _pauseScopeFailure) != 0) {
      // 旧作用域清理失败时保留暂停；只有成功清理后的新播放才允许恢复自动保存。
      return;
    }
    _sessionPersistence?.noteUserIntent(playbackChanged: true);
    _sessionSavePauseReasons &= ~(_pauseRestore | _pauseBootRetry);
    if (!_sessionSavePaused) {
      _scheduleSessionSave();
    }
  }

  /// 有序落盘：生命周期暂停与组合根退出都先取消防抖，再等待 helper flush。
  Future<void> flushSession() async {
    _sessionSaveTimer?.cancel();
    _sessionSaveTimer = null;
    if (!_sessionRestored || _sessionSavePaused) {
      return;
    }
    final SessionPersistenceController? persistence = _sessionPersistence;
    if (persistence == null) {
      return;
    }
    await persistence.requestSave();
    await persistence.flush();
  }

  BrowseSnapshot _captureBrowse() {
    final SearchState searchState = search.state;
    return BrowseSnapshot(
      provider: _scope.provider,
      keyword: searchState.keyword,
      searchKind: searchState.kind.wire,
      discoverTab: discover.tab.wire,
      discoverOffset: discover.offset,
      discoverCategory: discover.category,
      newSongArea: discover.area,
    );
  }

  void _handleScopeChanged(AccountScope previous, AccountScope next) {
    final int generation = ++_scopeChangeGeneration;
    final Future<void> change = _onScopeChanged(next, generation);
    final Future<void> settled =
        change.catchError((Object error, StackTrace stack) {
      // 回调异常（包括清理链之外的同步前缀异常）必须止于组合根，
      // 不能冒泡回 SessionController.switchTo 打断作用域持久化。
      _log?.call(
        'scope.change.callback-failed ' + error.toString() + ' ' + stack.toString(),
      );
    });
    _scopeChange = settled;
    unawaited(settled);
  }

  Future<void> _onScopeChanged(AccountScope next, int generation) async {
    _noteUserIntent(false);
    if (next.key == _scope.key) {
      return;
    }
    if (generation != _scopeChangeGeneration || _disposed) {
      return;
    }
    // 同步段一开始就冻结自动保存：即使清理失败，也绝不能把旧账号的
    // history/search/lyrics/queue 当作新账号状态写回磁盘。
    _pauseSessionSaves(_pauseScopeSwitch);
    try {
      // 同步段先切换作用域：任何随后发出的请求在调用开始就捕获新 scope，
      // GatewayRuntime 的 FIFO 租约再保证在途旧 scope 请求按旧账号/版本完成。
      _scope = next;
      _rebuildScopeControllers();
      playback.setProvider(next.provider);
      queue.setProvider(next.provider);
      settings.updateProvider(next.provider, account: session.account);
      library.updateAccount(_libraryAccount());
      discover.setSignedIn(session.account.isSignedIn);
      notifyListeners();
    } catch (error, stack) {
      _failScopeChange(generation, next, error, stack);
      return;
    }

    try {
      if (generation != _scopeChangeGeneration || _disposed) {
        return;
      }
      await playback.stop();
      // 每个破坏性步骤前后都验 generation：旧的清理链晚到时只能放弃，
      // 不能清掉新作用域刚恢复好的数据。
      if (generation != _scopeChangeGeneration || _disposed) {
        return;
      }
      queue.clear();
      if (generation != _scopeChangeGeneration || _disposed) {
        return;
      }
      await history.clear();
      if (generation != _scopeChangeGeneration || _disposed) {
        return;
      }
      lyrics.clear();
      search.clear();
      if (generation != _scopeChangeGeneration || _disposed) {
        return;
      }
      _completeScopeChange(generation);
    } catch (error, stack) {
      if (generation != _scopeChangeGeneration || _disposed) {
        _log?.call(
          'scope.change.stale-cleanup-failed ' +
              error.toString() +
              ' ' +
              stack.toString(),
        );
        return;
      }
      _failScopeChange(generation, next, error, stack);
    }
  }

  void _failScopeChange(
    int generation,
    AccountScope next,
    Object error,
    StackTrace stack,
  ) {
    if (generation != _scopeChangeGeneration || _disposed) {
      return;
    }
    _log?.call(
      'scope.change.cleanup-failed ' +
          next.key +
          ' ' +
          error.toString() +
          ' ' +
          stack.toString(),
    );
    _phase = BootPhase.failed;
    final MusicFailure failure = MusicFailure(
      kind: MusicFailureKind.unknown,
      message: '切换账号时无法清理上一账号的数据，请重启应用后重试。',
      retryable: false,
      details: <String, Object?>{
        'scope': next.key,
        'error': error.toString(),
      },
      cause: error,
    );
    _scopeFailureError = failure;
    _bootError = failure;
    _sessionSavePauseReasons |= _pauseScopeFailure;
    _sessionSavePauseReasons &= ~_pauseScopeSwitch;
    _sessionSaveTimer?.cancel();
    _sessionSaveTimer = null;
    notifyListeners();
  }

  void _completeScopeChange(int generation) {
    if (generation != _scopeChangeGeneration || _disposed) {
      return;
    }
    final bool recovering =
        (_sessionSavePauseReasons & _pauseScopeFailure) != 0;
    final bool ownsFailure = identical(_bootError, _scopeFailureError);
    _sessionSavePauseReasons &= ~(_pauseScopeSwitch | _pauseScopeFailure);
    _scopeFailureError = null;
    if (recovering &&
        ownsFailure &&
        !_bootRunning &&
        _health != BridgeHealth.unrecoverable) {
      // 上一次清理失败曾把整个应用压到失败页；新作用域完整清理成功后
      // 才能安全回到 ready，并解除该失败对应的自动保存暂停。启动仍在
      // 进行时则交给 _runBoot 收尾，避免提前开放 UI。
      _phase = BootPhase.ready;
      _bootError = null;
    }
    notifyListeners();
    _scheduleSessionSave();
  }

  void _handleAccountChanged(AccountScope scope) {
    if (scope.key != _scope.key) {
      return;
    }
    settings.updateProvider(scope.provider, account: session.account);
    library.updateAccount(_libraryAccount());
    discover.setSignedIn(session.account.isSignedIn);
    notifyListeners();
  }

  void _handleLogout(AccountScope scope) {
    if (scope.key != _scope.key) {
      return;
    }
    library.updateAccount(Account.guest(scope.provider));
    discover.setSignedIn(false);
    notifyListeners();
  }

  Future<void> _disposeSessionPersistence() async {
    try {
      final SessionPersistenceController? persistence = _sessionPersistence;
      if (persistence != null && _sessionRestored && !_sessionSavePaused) {
        // 退出前先捕获当前状态，再由 dispose 串行落盘；boot 未完成时绝不写空初态。
        await persistence.requestSave();
        await persistence.dispose();
      } else {
        await persistence?.dispose();
      }
    } catch (error, stack) {
      _log?.call('session.dispose-failed ' + error.toString() + ' ' + stack.toString());
    }
  }

  Future<void> _shutdownGateway() async {
    try {
      await _runtime.dispose();
    } catch (error, stack) {
      _log?.call('runtime.dispose-failed ' + error.toString() + ' ' + stack.toString());
    }
    try {
      await _lifecycleChannel.dispose();
    } catch (error, stack) {
      _log?.call('channel.dispose-failed ' + error.toString() + ' ' + stack.toString());
    }
  }

  void _onHealth(BridgeHealth health, String detail) {
    if (_disposed) {
      return;
    }
    _health = health;
    _healthDetail = detail;
    if (health == BridgeHealth.unrecoverable) {
      // 不可恢复的运行时不重新拉起 node：直接进入 fatal 页，停止对外表现为 ready。
      _phase = BootPhase.failed;
      _bootError = _fatalBootFailure();
      _sessionSaveTimer?.cancel();
      _sessionSaveTimer = null;
    }
    notifyListeners();
  }

  void _onTrackChanged(Track? track) {
    if (track == null) {
      lyrics.clear();
      return;
    }
    unawaited(lyrics.load(track));
    _prefetchCover(track.cover);
  }

  ImageProvider<Object>? _coverImage(String url) {
    if (_disposed) {
      return null;
    }
    final String trimmed = url.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final String lower = trimmed.toLowerCase();
    if (!lower.startsWith('https://') && !lower.startsWith('http://')) {
      // 非 http(s) 封面交给缓存 provider 会得到拒绝占位 provider；
      // 这里直接返回 null，让现有详情页显示中性占位。
      return null;
    }
    final RhineCoverCache? covers = _coverCache;
    return covers == null ? NetworkImage(trimmed) : covers.provider(trimmed);
  }

  void _prefetchCover(String url) {
    final RhineCoverCache? covers = _coverCache;
    final String trimmed = url.trim();
    final String lower = trimmed.toLowerCase();
    if (covers == null ||
        !(lower.startsWith('https://') || lower.startsWith('http://'))) {
      return;
    }
    try {
      unawaited(
        covers.prefetch(trimmed).catchError((Object error, StackTrace stack) {
          _log?.call('cover.prefetch-failed ' + error.toString());
        }),
      );
    } catch (error) {
      // 参数校验失败是同步抛出的；封面预取不能影响已开始的播放。
      // 不记录完整 URL，避免签名查询参数进入日志。
      _log?.call('cover.prefetch-rejected: ' + error.toString());
    }
  }

  void _onPosition(Duration position) {
    lyrics.sync(position);
  }

  /// 队列补曲：provider 在调用开始同步捕获，随后才进入唯一 runtime 租约。
  Future<List<Track>> _fetchTracks(List<String> ids, MusicProvider provider) {
    final AccountScope scope =
        provider == _scope.provider ? _scope : AccountScope.forProvider(provider);
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => gateway.songs(ids),
    );
  }

  /// 西琳页面按 id 解析曲目，仍走当前作用域的同一条热通道。
  Future<List<Track>> resolveTracks(List<String> ids) {
    final AccountScope scope = _scope;
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => gateway.songs(ids),
    );
  }

  Future<void> _addToPlaylist(MediaItem item, Track track) async {
    final BuildContext? context = router.context;
    if (context == null) {
      return;
    }
    await showAddToPlaylistSheet(
      context,
      item: item,
      track: track,
      account: () => session.account,
      gateway: () => _libraryGateway,
      siren: sirenCollections,
    );
  }

  Future<void> _copyText(String text) =>
      Clipboard.setData(ClipboardData(text: text));

  Future<void> _clearCaches() async {
    final AccountScope scope = _scope;
    // 先清本组合根拥有的文件缓存与搜索历史；失败原样上抛，不能谎报清理成功。
    await _clearPersistedCaches?.call();
    await _responseCache?.clear();
    await _coverCache?.clear();
    await _lyricsRepository.clearCache();
    await _runtime.withGateway<void>(
      scope,
      (MusicGateway gateway) {
        gateway.clearCache('settings');
        return Future<void>.value();
      },
    );
    lyrics.clearCache();
  }

  Future<void> _switchProvider() async {
    final List<MusicProvider> providers = PlatformFeatures.switchableProviders;
    final int current = providers.indexOf(session.provider);
    final MusicProvider next = providers[(current + 1) % providers.length];
    await session.switchTo(AccountScope.forProvider(next));
  }

  Future<void> _login() async {
    final List<LoginMethod> methods = LoginMethod.forProvider(session.provider);
    final List<LoginMethod> qr = methods.where((LoginMethod m) => m.isQr).toList();
    if (qr.isEmpty) {
      throw const MusicFailure(
        kind: MusicFailureKind.unsupported,
        message: '当前平台不支持扫码登录',
      );
    }
    await session.beginLogin(qr.first);
  }

  @override
  void dispose() {
    _disposed = true;
    _playbackIntentToken++;
    _removePlaybackIntentListener();
    _scopeChangeGeneration++;
    _sessionSaveTimer?.cancel();
    _sessionSaveTimer = null;
    _unbindSessionSaveListeners();
    unawaited(_disposeSessionPersistence());
    playback.onCurrentTrackChanged = null;
    playback.onPositionChanged = null;
    router.detailBuilder = null;
    router.coverProvider = null;
    unawaited(
      (_coverCache?.dispose() ?? Future<void>.value()).catchError(
        (Object error, StackTrace stack) {
          _log?.call('cover.dispose-failed ' + error.toString());
        },
      ),
    );
    playbackNotifications?.dispose();
    playback.dispose();
    if (_disposeAudioEngine) {
      unawaited(_audio.dispose());
    }
    queue.dispose();
    lyrics.dispose();
    search.dispose();
    discover.dispose();
    library.dispose();
    sirenCollections.dispose();
    session.dispose();
    settings.dispose();
    effects.dispose();
    scene.dispose();
    // 所有本地消费者先停止，最后才释放持有物理通道的 runtime；组合根自身
    // 绝不在任何 withGateway 回调内调用 dispose。
    unawaited(_shutdownGateway());
    super.dispose();
  }
}

class _SettingsRuntime implements SettingsRuntime {
  _SettingsRuntime(this._owner);

  final AppComposition _owner;

  @override
  void applyAlternative(bool enabled) {
    unawaited(_owner.playback.setAlternative(enabled));
  }

  @override
  void applyQuality(AudioQuality quality) {
    if (_owner.playback.quality == quality) {
      return;
    }
    unawaited(_owner.playback.setQuality(quality));
  }

  @override
  Future<void> clearCaches() => _owner._clearCaches();

  @override
  Future<void> login() => _owner._login();

  @override
  Future<void> logout() => _owner.session.logout();

  @override
  Future<void> switchProvider() => _owner._switchProvider();
}
