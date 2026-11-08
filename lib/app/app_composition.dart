/// 生产组合根：唯一持有网关运行时（GatewayRuntime）与全部控制器。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge/bridge_types.dart';
import '../data/credential_store.dart';
import '../data/key_value_store.dart';
import '../data/settings_store.dart';
import '../data/repositories/gateway_repositories.dart';
import '../domain/domain.dart';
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
import 'app_audio_notifications.dart';
import 'app_bridge_lifecycle.dart';
import 'app_detail_actions.dart';
import 'app_detail_page_host.dart';
import 'app_effects.dart';
import 'app_lease_adapters.dart';
import 'app_media_actions.dart';
import 'app_router.dart';
import 'app_sheets.dart';
import 'app_storage.dart';
import 'gateways/gateways.dart';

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
    void Function(String message)? log,
  })  : _storage = storage,
        _credentials = credentials,
        _audio = audioEngine,
        _collections = collections,
        _channel = channel,
        _preferences = preferencesStore,
        _notificationPort = notifications,
        _isChannelFatal = isChannelFatal,
        _disposeAudioEngine = disposeAudioEngine,
        _scope = initialScope,
        _log = log,
        scene = scene ?? SceneBackendProvider() {
    preferences = _preferences ?? KeyValuePreferencesStore(_storage, log: log);
    settingsStore = SettingsStore(_storage);
    history = JsonPlaybackHistoryStore(preferences);
    _gatewayRuntime = GatewayRuntime(
      channel: _lifecycleChannel = LifecycleReplayChannel(_channel),
      credentials: _credentials,
      onEditionChanged: setChannelEdition,
      onHealth: _onHealth,
      log: log,
    );
    _discoverGateway = LeaseDiscoverGateway(
      _gatewayRuntime,
      () => _scope,
      history,
    );
    effects = AppSettingsEffects();
    router = AppRouter(navigatorKey: navigatorKey);
    session = SessionController(
      gateway: BridgeLoginGateway(_gatewayRuntime),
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
      resolver: LeasePlaybackResolver(
        LeasePlaybackRepository(_gatewayRuntime, () => _scope),
      ),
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
    unawaited(sirenCollections.load());
    actions = AppMediaActions(
      playback: playback,
      queue: queue,
      detailRepository: () => LeaseDetailRepository(_gatewayRuntime, () => _scope),
      library: () => BridgeLibraryGateway(
        _gatewayRuntime,
        preferredScope: _scope,
      ),
      siren: sirenCollections,
      account: () => session.account,
      router: router,
      onAddToPlaylist: _addToPlaylist,
      clipboard: _copyText,
      setSubscribed: _setSubscribed,
      appendOnPlay: () => effects.singlePlayMode.value == 'append',
    );
    detailActions = AppContentDetailActions(actions);
    router.detailBuilder = (MediaItem item) => AppDetailPageHost(
          item: item,
          detailRepository: () =>
              LeaseDetailRepository(_gatewayRuntime, () => _scope),
          playbackRepository: () =>
              LeasePlaybackRepository(_gatewayRuntime, () => _scope),
          actions: detailActions,
          playback: playback,
          router: router,
          autoplay: () => effects.detailAutoplay.value,
        );
    discover = _buildDiscover();
    search = _buildSearch();
    lyrics = _buildLyrics();
    library = _buildLibrary();
    runtime = _SettingsRuntime(this);
    effects.attach(runtime);
    playback.onCurrentTrackChanged = _onTrackChanged;
    playback.onPositionChanged = _onPosition;
  }

  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  final KeyValueStore _storage;
  final CredentialStore _credentials;
  final AudioEngine _audio;
  final LocalCollectionsStore _collections;
  final KeyValuePreferencesStore? _preferences;
  final PlaybackNotificationPort? _notificationPort;
  final bool Function()? _isChannelFatal;
  final bool _disposeAudioEngine;
  final void Function(String message)? _log;
  final SceneBackendProvider scene;

  final BridgeChannel _channel;
  late final LifecycleReplayChannel _lifecycleChannel;
  late final GatewayRuntime _gatewayRuntime;
  AccountScope _scope;
  Future<void> _scopeTail = Future<void>.value();
  bool _scopeInstalled = false;
  AccountScope? _pendingScope;

  late final KeyValuePreferencesStore preferences;
  late final SettingsStore settingsStore;
  late final PlaybackHistoryStore history;
  late final LeaseDiscoverGateway _discoverGateway;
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
  BridgeChannel get channel => _channel;
  bool get canRetryBoot =>
      _pendingScope != null ||
      (!_isChannelFatalNow() && !_gatewayRuntime.isUnrecoverable);

  Future<List<Track>> sirenSongs(List<String> ids) => _gatewayRuntime.withGateway(
        AccountScope.forProvider(MusicProvider.siren),
        (gateway) => gateway.songs(ids),
      );

  DiscoverController _buildDiscover() => DiscoverController(
        provider: _scope.provider,
        loadPage: _discoverGateway.page,
        loadCategories: (DiscoverRequest request) async =>
            _discoverGateway.categories(),
        loadHistory: _discoverGateway.history,
        signedIn: session.account.isSignedIn,
      );

  SearchController _buildSearch() => SearchController(
        gateway: BridgeSearchGateway(_gatewayRuntime),
        provider: _scope.provider,
        onAuthExpired: session.markLoginExpired,
      );

  LyricsController _buildLyrics() => LyricsController(
        repository: LeaseLyricsRepository(_gatewayRuntime, () => _scope),
        preferences: preferences,
      );

  LibraryController _buildLibrary() => LibraryController(
        gateway: BridgeLibraryGateway(
          _gatewayRuntime,
          preferredScope: _scope,
        ),
        account: session.account.isSignedIn
            ? session.account
            : Account.guest(_scope.provider),
        onAuthExpired: session.markLoginExpired,
      );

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
    if (_pendingScope != null) {
      await _retryPendingScope();
      return;
    }
    if (_isChannelFatalNow() || _gatewayRuntime.isUnrecoverable) {
      _phase = BootPhase.failed;
      _bootError = _fatalBootFailure();
      notifyListeners();
      return;
    }
    _bootRetried = false;
    await _runBoot();
  }

  Future<void> _retryPendingScope() async {
    final AccountScope? pending = _pendingScope;
    if (pending == null) {
      return;
    }
    _phase = BootPhase.loading;
    _bootError = null;
    notifyListeners();
    try {
      await ensureScope(pending);
      if (_pendingScope?.key == pending.key) {
        _pendingScope = null;
      }
      _phase = BootPhase.ready;
    } catch (error, stack) {
      _phase = BootPhase.failed;
      _bootError = error;
      _log?.call('scope.retry-failed ' + error.toString() + ' ' + stack.toString());
    }
    notifyListeners();
  }

  Future<void> _runBoot() async {
    _phase = BootPhase.loading;
    _bootError = null;
    notifyListeners();
    try {
      await preferences.hydrate();
      // 先亲手启动通道：BridgeRuntime 的协调器会把后续 channel.start 失败
      // 交给 watchdog 自动重启；这里保留首次启动以尽早暴露原生退出。
      await _channel.start();
      await session.initialize();
      // 首个租约同时完成运行时安装：edition/setProvider/cookie 恢复都在
      // withGateway 内，绝不在租约外裸切 MusicGateway。
      await _installBootScope(session.scope);
      await settings.load();
      await _syncSettingsEffects();
      _phase = BootPhase.ready;
    } catch (error, stack) {
      final bool fatal =
          _isChannelFatalNow() || _gatewayRuntime.isUnrecoverable;
      _bootError = fatal ? _fatalBootFailure() : error;
      if (!fatal && !_bootRetried) {
        _bootRetried = true;
        try {
          await _resetForRetry();
          return _runBoot();
        } catch (resetError, resetStack) {
          _phase = BootPhase.failed;
          _bootError = resetError;
          _log?.call(
            'boot.reset-failed ' +
                resetError.toString() +
                ' ' +
                resetStack.toString(),
          );
          notifyListeners();
          return;
        }
      }
      _phase = BootPhase.failed;
      _log?.call('boot.failed ' + error.toString() + ' ' + stack.toString());
    }
    notifyListeners();
  }

  Future<void> _installBootScope(AccountScope scope) => _rebind(scope);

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
    try {
      await playback.stop();
    } catch (error, stack) {
      _log?.call('boot.reset-stop-failed ' + error.toString() + ' ' + stack.toString());
    }
    queue.clear();
    try {
      await history.clear();
    } catch (error, stack) {
      _log?.call('boot.reset-history-failed ' + error.toString() + ' ' + stack.toString());
    }
    lyrics.clear();
    search.clear();
    session.resetLogin();
    _rebindControllers();
    notifyListeners();
  }

  /// 作用域切换必须串行：并发调用会交错创建通道/网关，导致响应串台。
  Future<void> ensureScope(AccountScope scope) {
    if (scope.key == _scope.key && _scopeInstalled) {
      return Future<void>.value();
    }
    final Future<void> next = _scopeTail.then((_) async {
      if (scope.key == _scope.key && _scopeInstalled) {
        return;
      }
      await _rebind(scope);
    });
    _scopeTail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _rebind(AccountScope scope) async {
    if (scope.key == _scope.key && _scopeInstalled) {
      return;
    }
    // edition、setProvider、cookie/QQ/酷狗凭据恢复全部发生在同一个租约内；
    // 租约失败时不改写应用层作用域，由调用方把 pending 作用域留待重试。
    await _gatewayRuntime.withGateway(scope, (_) async {});
    if (_isChannelFatalNow() || _gatewayRuntime.isUnrecoverable) {
      throw _fatalBootFailure();
    }
    _scope = scope;
    _scopeInstalled = true;
    _rebindControllers();
    notifyListeners();
  }

  void _rebindControllers() {
    search.dispose();
    discover.dispose();
    lyrics.dispose();
    // 资料库适配器在构造时固定 preferredScope，用于区分酷狗标准版/概念版；
    // 作用域变化后必须重建，否则同一 uid 双版本登录时无法定位账号版本。
    library.dispose();
    search = _buildSearch();
    discover = _buildDiscover();
    lyrics = _buildLyrics();
    library = _buildLibrary();
    _applyScopeProviders();
  }

  void _applyScopeProviders() {
    playback.setProvider(_scope.provider);
    queue.setProvider(_scope.provider);
    settings.updateProvider(_scope.provider, account: session.account);
    library.updateAccount(
      session.account.isSignedIn ? session.account : Account.guest(_scope.provider),
    );
  }

  void _handleScopeChanged(AccountScope previous, AccountScope next) {
    unawaited(_onScopeChanged(next));
  }

  Future<void> _onScopeChanged(AccountScope next) async {
    try {
      try {
        await playback.stop();
      } catch (error, stack) {
        _log?.call('scope.stop-failed ' + error.toString() + ' ' + stack.toString());
      }
      queue.clear();
      try {
        await history.clear();
      } catch (error, stack) {
        _log?.call(
          'scope.history-failed ' + error.toString() + ' ' + stack.toString(),
        );
      }
      lyrics.clear();
      search.clear();
      await ensureScope(next);
      _pendingScope = null;
    } catch (error, stack) {
      _pendingScope = next;
      _phase = BootPhase.failed;
      _bootError = error;
      _log?.call('scope.switch-failed ' + error.toString() + ' ' + stack.toString());
    }
    notifyListeners();
  }

  void _handleAccountChanged(AccountScope scope) {
    settings.updateProvider(scope.provider, account: session.account);
    library.updateAccount(
      session.account.isSignedIn ? session.account : Account.guest(scope.provider),
    );
    discover.setSignedIn(session.account.isSignedIn);
    notifyListeners();
  }

  void _handleLogout(AccountScope scope) {
    library.updateAccount(Account.guest(scope.provider));
    discover.setSignedIn(false);
    notifyListeners();
  }

  void _onHealth(BridgeHealth health, String detail) {
    _health = health;
    _healthDetail = detail;
    if (health == BridgeHealth.unrecoverable &&
        (_phase == BootPhase.loading || _phase == BootPhase.ready)) {
      _phase = BootPhase.failed;
      _bootError = _fatalBootFailure();
    }
    notifyListeners();
  }

  void _onTrackChanged(Track? track) {
    if (track == null) {
      lyrics.clear();
      return;
    }
    unawaited(lyrics.load(track));
  }

  void _onPosition(Duration position) {
    lyrics.sync(position);
  }

  Future<List<Track>> _fetchTracks(List<String> ids, MusicProvider provider) =>
      _gatewayRuntime.withGateway(
        scopeForProvider(_scope, provider),
        (gateway) => gateway.songs(ids),
      );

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
      gateway: () => BridgeLibraryGateway(
        _gatewayRuntime,
        preferredScope: _scope,
      ),
      siren: sirenCollections,
    );
  }

  Future<void> _copyText(String text) =>
      Clipboard.setData(ClipboardData(text: text));

  Future<void> _clearCaches() async {
    await _gatewayRuntime.withGateway(
      _scope,
      (gateway) async => gateway.clearCache('settings'),
    );
    lyrics.clearCache();
  }

  Future<void> _setSubscribed(String kind, String id, bool subscribed) =>
      _gatewayRuntime.withGateway(
        _scope,
        (gateway) => GatewayLibraryRepository(gateway).setSubscribed(
          kind,
          id,
          subscribed,
        ),
      );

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
    playback.onCurrentTrackChanged = null;
    playback.onPositionChanged = null;
    router.detailBuilder = null;
    playbackNotifications?.dispose();
    // 运行时独占物理通道；dispose 会关闭它，包装层只释放生命周期重放订阅。
    final Future<void> closing = _gatewayRuntime.dispose();
    unawaited(
      closing.catchError((Object error, StackTrace stack) {
        _log?.call(
          'runtime.dispose-failed ' + error.toString() + ' ' + stack.toString(),
        );
      }).whenComplete(() => _lifecycleChannel.dispose()),
    );
    playback.dispose();
    if (_disposeAudioEngine) {
      unawaited(
        _audio.dispose().catchError((Object error, StackTrace stack) {
          _log?.call(
            'audio.dispose-failed ' +
                error.toString() +
                ' ' +
                stack.toString(),
          );
        }),
      );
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
