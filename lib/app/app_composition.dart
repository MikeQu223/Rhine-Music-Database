/// 生产组合根：唯一持有 MusicGateway、桥接运行时与全部控制器。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../bridge/bridge_coordinator.dart';
import '../bridge/bridge_types.dart';
import '../bridge/music_gateway.dart';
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
import 'app_gateways.dart';
import 'app_media_actions.dart';
import 'app_router.dart';
import 'app_sheets.dart';
import 'app_storage.dart';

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
        _setChannelEdition = setChannelEdition,
        _isChannelFatal = isChannelFatal,
        _disposeAudioEngine = disposeAudioEngine,
        _scope = initialScope,
        _log = log,
        scene = scene ?? SceneBackendProvider() {
    preferences = _preferences ?? KeyValuePreferencesStore(_storage, log: log);
    settingsStore = SettingsStore(_storage);
    history = JsonPlaybackHistoryStore(preferences);
    _gateway = MusicGateway(
      channel: _channel,
      provider: initialScope.provider,
      edition: initialScope.edition.wire,
      log: log,
    );
    _coordinator = BridgeCoordinator(
      channel: _lifecycleChannel = LifecycleReplayChannel(_channel),
      gateway: _gateway,
      onHealth: _onHealth,
    );
    effects = AppSettingsEffects();
    router = AppRouter(navigatorKey: navigatorKey);
    session = SessionController(
      gateway: ScopeAccountGateway(
        gateway: () => _gateway,
        ensureScope: ensureScope,
        credentials: _credentials,
        log: log,
      ),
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
      resolver: RepositoryPlaybackResolver(
        () => GatewayPlaybackRepository(_gateway),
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
    actions = AppMediaActions(
      playback: playback,
      queue: queue,
      gateway: () => _gateway,
      detailRepository: () => GatewayDetailRepository(_gateway),
      library: () => RepositoryLibraryGateway(() => _gateway),
      siren: sirenCollections,
      account: () => session.account,
      router: router,
      onAddToPlaylist: _addToPlaylist,
      clipboard: _copyText,
      appendOnPlay: () => effects.singlePlayMode.value == 'append',
    );
    detailActions = AppContentDetailActions(actions);
    router.detailBuilder = (MediaItem item) => AppDetailPageHost(
          item: item,
          detailRepository: () => GatewayDetailRepository(_gateway),
          playbackRepository: () => GatewayPlaybackRepository(_gateway),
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
  final Future<void> Function(KugouEdition edition)? _setChannelEdition;
  final bool Function()? _isChannelFatal;
  final bool _disposeAudioEngine;
  final void Function(String message)? _log;
  final SceneBackendProvider scene;

  final BridgeChannel _channel;
  late final LifecycleReplayChannel _lifecycleChannel;
  late MusicGateway _gateway;
  late BridgeCoordinator _coordinator;
  AccountScope _scope;
  Future<void> _scopeTail = Future<void>.value();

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

  BootPhase _phase = BootPhase.idle;
  Object? _bootError;
  bool _bootRetried = false;
  bool _coordinatorStarted = false;
  BridgeHealth _health = BridgeHealth.idle;
  String _healthDetail = '';

  BootPhase get bootPhase => _phase;
  Object? get bootError => _bootError;
  bool get isReady => _phase == BootPhase.ready;
  BridgeHealth get bridgeHealth => _health;
  String get bridgeDetail => _healthDetail;
  AccountScope get scope => _scope;
  MusicGateway get gateway => _gateway;
  BridgeChannel get channel => _channel;

  DiscoverController _buildDiscover() => DiscoverController(
        provider: _scope.provider,
        loadPage: DiscoverGatewayLoader(
          gateway: () => _gateway,
          history: history,
        ).page,
        loadCategories: (DiscoverRequest request) async =>
            DiscoverGatewayLoader(gateway: () => _gateway, history: history)
                .categories(),
        loadHistory: () async =>
            DiscoverGatewayLoader(gateway: () => _gateway, history: history)
                .history(),
        signedIn: session.account.isSignedIn,
      );

  SearchController _buildSearch() => SearchController(
        gateway: RepositorySearchGateway(
          GatewaySearchRepository(_gateway),
          () => _gateway,
        ),
        provider: _scope.provider,
        onAuthExpired: session.markLoginExpired,
      );

  LyricsController _buildLyrics() => LyricsController(
        repository: GatewayLyricsRepository(_gateway),
        preferences: preferences,
      );

  LibraryController _buildLibrary() => LibraryController(
        gateway: RepositoryLibraryGateway(() => _gateway),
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
    if (_isChannelFatalNow()) {
      _phase = BootPhase.failed;
      _bootError = _fatalBootFailure();
      notifyListeners();
      return;
    }
    _bootRetried = false;
    await _runBoot();
  }

  Future<void> _runBoot() async {
    _phase = BootPhase.loading;
    _bootError = null;
    notifyListeners();
    try {
      await preferences.hydrate();
      // 先亲手启动通道：BridgeCoordinator 会把 channel.start 失败交给 watchdog
      // 自动重启；若原生 runtime 已经启动失败，那会变成不可恢复并阻断本页重试。
      await _channel.start();
      if (!_coordinatorStarted) {
        // 协调器只启动一次：重复 start 会重新武装 watchdog 的 8s 握手计时器，
        // 而重试时通道早已 ready，不会再发一次 ready 事件。
        _coordinatorStarted = true;
        await _coordinator.start();
      }
      await session.initialize();
      await settings.load();
      await _syncSettingsEffects();
      _phase = BootPhase.ready;
    } catch (error, stack) {
      final bool fatal = _isChannelFatalNow();
      _bootError = fatal ? _fatalBootFailure() : error;
      if (!fatal && !_bootRetried) {
        _bootRetried = true;
        await _resetForRetry();
        return _runBoot();
      }
      _phase = BootPhase.failed;
      _log?.call('boot.failed ' + error.toString() + ' ' + stack.toString());
    }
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
    unawaited(playback.stop());
    queue.clear();
    await history.clear();
    lyrics.clear();
    search.clear();
    session.resetLogin();
    _rebindControllers();
    notifyListeners();
  }

  /// 作用域切换必须串行：并发调用会交错创建通道/网关，导致响应串台。
  Future<void> ensureScope(AccountScope scope) {
    if (scope.key == _scope.key) {
      return Future<void>.value();
    }
    final Future<void> next = _scopeTail.then((_) async {
      if (scope.key == _scope.key) {
        return;
      }
      await _rebind(scope);
    });
    _scopeTail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _rebind(AccountScope scope) async {
    if (scope.key == _scope.key) {
      return;
    }
    if (scope.edition != _scope.edition && _setChannelEdition != null) {
      // 同一 NodeHostBridgeChannel 内切换 edition：transport 只重启 worker 会话，
      // 不会再调用 node::Start；失败会向上抛给切换动作，不会留下半新半旧的作用域。
      await _setChannelEdition!(scope.edition);
    }
    _gateway.setProvider(scope.provider, edition: scope.edition.wire);
    _scope = scope;
    _rebindControllers();
    notifyListeners();
  }

  void _rebindControllers() {
    search.dispose();
    discover.dispose();
    lyrics.dispose();
    search = _buildSearch();
    discover = _buildDiscover();
    lyrics = _buildLyrics();
    library.updateAccount(
      session.account.isSignedIn ? session.account : Account.guest(_scope.provider),
    );
  }

  void _handleScopeChanged(AccountScope previous, AccountScope next) {
    unawaited(_onScopeChanged(next));
  }

  Future<void> _onScopeChanged(AccountScope next) async {
    unawaited(playback.stop());
    queue.clear();
    await history.clear();
    lyrics.clear();
    search.clear();
    await ensureScope(next);
    playback.setProvider(next.provider);
    queue.setProvider(next.provider);
    settings.updateProvider(next.provider, account: session.account);
    library.updateAccount(
      session.account.isSignedIn ? session.account : Account.guest(next.provider),
    );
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
      _gateway.songs(ids);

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
      gateway: () => RepositoryLibraryGateway(() => _gateway),
      siren: sirenCollections,
    );
  }

  Future<void> _copyText(String text) =>
      Clipboard.setData(ClipboardData(text: text));

  Future<void> _clearCaches() async {
    _gateway.clearCache('settings');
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
    playback.onCurrentTrackChanged = null;
    playback.onPositionChanged = null;
    router.detailBuilder = null;
    playbackNotifications?.dispose();
    _coordinator.dispose();
    unawaited(_lifecycleChannel.dispose());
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
