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
import 'app_detail_actions.dart';
import 'app_detail_page_host.dart';
import 'app_effects.dart';
import 'app_gateways.dart';
import 'app_media_actions.dart';
import 'app_router.dart';
import 'app_sheets.dart';
import 'app_storage.dart';

typedef BridgeChannelFactory = Future<BridgeChannel> Function(AccountScope scope);

enum BootPhase { idle, loading, ready, failed }

/// 组合根只接受端口实例：生产入口负责提供真实 transport/platform/audio 实现。
class AppComposition extends ChangeNotifier {
  AppComposition({
    required KeyValueStore storage,
    required CredentialStore credentials,
    required AudioEngine audioEngine,
    required LocalCollectionsStore collections,
    required BridgeChannel channel,
    BridgeChannelFactory? channelFactory,
    SceneBackendProvider? scene,
    AccountScope initialScope = const AccountScope(MusicProvider.netease),
    void Function(String message)? log,
  })  : _storage = storage,
        _credentials = credentials,
        _audio = audioEngine,
        _collections = collections,
        _channel = channel,
        _channelFactory = channelFactory,
        _scope = initialScope,
        _log = log,
        scene = scene ?? SceneBackendProvider() {
    preferences = KeyValuePreferencesStore(_storage, log: log);
    settingsStore = SettingsStore(_storage);
    history = JsonPlaybackHistoryStore(preferences);
    _gateway = MusicGateway(
      channel: _channel,
      provider: initialScope.provider,
      edition: initialScope.edition.wire,
      log: log,
    );
    _coordinator = BridgeCoordinator(
      channel: _channel,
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
    );
    detailActions = AppContentDetailActions(actions);
    router.detailBuilder = (MediaItem item) => AppDetailPageHost(
          item: item,
          detailRepository: () => GatewayDetailRepository(_gateway),
          playbackRepository: () => GatewayPlaybackRepository(_gateway),
          actions: detailActions,
          playback: playback,
          router: router,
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

  /// 生产装配的入口由最终阶段实现；当前端口尚缺真实 transport/platform/audio。
  factory AppComposition.production() {
    throw UnimplementedError(
      '生产装配尚未接入：等待 transport/platform/audio 适配器落地后由最终阶段完成。',
    );
  }

  final KeyValueStore _storage;
  final CredentialStore _credentials;
  final AudioEngine _audio;
  final LocalCollectionsStore _collections;
  final void Function(String message)? _log;
  final BridgeChannelFactory? _channelFactory;
  final SceneBackendProvider scene;

  BridgeChannel _channel;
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
    _bootRetried = false;
    await _runBoot();
  }

  Future<void> _runBoot() async {
    _phase = BootPhase.loading;
    _bootError = null;
    notifyListeners();
    try {
      await preferences.hydrate();
      await _coordinator.start();
      await session.initialize();
      await settings.load();
      await _syncSettingsEffects();
      _phase = BootPhase.ready;
    } catch (error, stack) {
      _bootError = error;
      if (!_bootRetried) {
        _bootRetried = true;
        await _resetForRetry();
        return _runBoot();
      }
      _phase = BootPhase.failed;
      _log?.call('boot.failed ' + error.toString() + ' ' + stack.toString());
    }
    notifyListeners();
  }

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

  /// 一次性重试前必须重建协调器/网关：协调器 dispose 会释放网关，复用旧实例会永久拒绝请求。
  Future<void> _resetForRetry() async {
    unawaited(playback.stop());
    queue.clear();
    await history.clear();
    lyrics.clear();
    search.clear();
    session.resetLogin();
    if (_channelFactory == null) {
      // 没有通道工厂时无法在 close 后重建物理通道，保留现有运行时重试启动前的失败步骤。
      _rebindControllers();
      notifyListeners();
      return;
    }
    BridgeChannel nextChannel;
    try {
      nextChannel = await _channelFactory!(_scope);
    } catch (error) {
      _log?.call('boot.channel-retry-failed ' + error.toString());
      _rebindControllers();
      notifyListeners();
      return;
    }
    await _coordinator.dispose();
    try {
      await _channel.close();
    } catch (error) {
      _log?.call('boot.channel-close-failed ' + error.toString());
    }
    final MusicGateway gateway = MusicGateway(
      channel: nextChannel,
      provider: _scope.provider,
      edition: _scope.edition.wire,
      log: _log,
    );
    _channel = nextChannel;
    _gateway = gateway;
    _coordinator = BridgeCoordinator(
      channel: nextChannel,
      gateway: gateway,
      onHealth: _onHealth,
    );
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
    final BridgeChannel previousChannel = _channel;
    final BridgeCoordinator previousCoordinator = _coordinator;
    final BridgeChannel nextChannel = _channelFactory == null
        ? previousChannel
        : await _channelFactory(scope);
    final MusicGateway nextGateway = MusicGateway(
      channel: nextChannel,
      provider: scope.provider,
      edition: scope.edition.wire,
      log: _log,
    );
    previousCoordinator.dispose();
    if (_channelFactory != null) {
      try {
        await previousChannel.close();
      } catch (error) {
        _log?.call('scope.channel-close-failed ' + error.toString());
      }
    }
    _channel = nextChannel;
    _gateway = nextGateway;
    _scope = scope;
    _coordinator = BridgeCoordinator(
      channel: nextChannel,
      gateway: nextGateway,
      onHealth: _onHealth,
    );
    await _coordinator.start();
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
    _coordinator.dispose();
    unawaited(_channel.close());
    playback.dispose();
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
