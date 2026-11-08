/// 生产组合根：把真实 transport/platform/audio 适配器装配成唯一的应用图。
library;

import 'dart:io';

import '../bootstrap/node_host_bridge_channel.dart';
import '../bootstrap/node_host_platform.dart';
import '../cache/scoped_response_cache.dart';
import '../data/cache_store.dart';
import '../data/session_store.dart';
import '../data/settings_store.dart';
import '../domain/domain.dart';
import '../features/accounts/accounts.dart';
import '../features/content/collections/file_local_collections_store.dart';
import '../platform/audio/audio.dart';
import '../platform/shared_preferences_key_value_store.dart';
import '../platform/storage/platform_cache_paths.dart';
import '../platform/storage/platform_cache_store_factory.dart';
import '../platform/storage/secure_credential_store.dart';
import '../ui/core/images/rhine_cover_cache.dart';
import 'app_audio_notifications.dart';
import 'app_composition.dart';
import 'app_scene.dart';
import 'app_storage.dart';

/// 装配生产应用图。
///
/// 资源初始化顺序是契约的一部分：
/// 1. SharedPreferences 单例先打开并灌入 [KeyValuePreferencesStore]，
///    因为 `PlaybackController` 的构造函数会同步读取 quality/alternate-source；
/// 2. 安全存储、缓存目录与本地收藏目录；
/// 3. audio_service 只允许在本 isolate 初始化一次，因此只创建一次 `JustAudioEngine`；
/// 4. 唯一 `NodeHostBridgeChannel` 与唯一 MusicGateway（在 AppComposition 内）。
///
/// 任何一步失败都会让 main 进入装配错误页，而不是带着半初始化状态启动。
Future<AppComposition> createProductionComposition({
  void Function(String message)? log,
}) async {
  JustAudioEngine? audioRef;
  NodeHostBridgeChannel? channelRef;
  PlatformCacheStoreFactory? cacheFactoryRef;
  RhineCoverCache? coverRef;
  try {
    final SharedPreferencesKeyValueStore storage =
        await SharedPreferencesKeyValueStore.open(log: log);
    final KeyValuePreferencesStore preferences =
        KeyValuePreferencesStore(storage, log: log);
    await preferences.hydrate();

    final FlutterSecureCredentialStore credentials =
        FlutterSecureCredentialStore(log: log);
    final PlatformCachePaths paths = PlatformCachePaths();
    final Directory support = await paths.support();
    final PlatformCacheStoreFactory cacheFactory = PlatformCacheStoreFactory(paths);
    cacheFactoryRef = cacheFactory;
    final JsonCacheStore cacheStore = await cacheFactory.open(
      namespace: 'lyrics',
      log: log,
    );
    // 响应缓存独占一个磁盘命名空间，避免歌词缓存清理误删详情/分页响应。
    final JsonCacheStore responseStore = await cacheFactory.open(
      namespace: 'responses',
      log: log,
    );
    final ScopedResponseCache responseCache = ScopedResponseCache(
      responseStore,
      log: log,
    );
    final SessionStore sessionStore = SessionStore(
      FileSessionDocumentStore(File('${support.path}/session.json')),
      log: log,
    );
    final Directory collectionsDir = Directory('${support.path}/collections');
    await collectionsDir.create(recursive: true);
    final FileLocalCollectionsStore collections = FileLocalCollectionsStore(
      directory: () async => collectionsDir,
    );

    final JustAudioEngine audio = await JustAudioEngine.create();
    audioRef = audio;
    final _JustAudioPlaybackNotifications notifications =
        _JustAudioPlaybackNotifications(audio);

    const AccountScope initialScope = AccountScope(MusicProvider.netease);
    final NodeHostBridgeChannel channel = NodeHostBridgeChannel(
      platform: MethodChannelNodeHostPlatform(),
      edition: initialScope.edition,
      log: log,
    );
    channelRef = channel;

    // 官方封面缓存默认 backend：provider 解析与磁盘预取都在真实插件上执行。
    final RhineCoverCache coverCache = RhineCoverCache(log: log);
    coverRef = coverCache;

    return AppComposition(
      storage: storage,
      credentials: credentials,
      audioEngine: audio,
      collections: collections,
      channel: channel,
      preferencesStore: preferences,
      notifications: notifications,
      setChannelEdition: channel.setEdition,
      isChannelFatal: () => channel.isFatal,
      disposeAudioEngine: true,
      initialScope: initialScope,
      scene: createProductionSceneBackendProvider(),
      sessionStore: sessionStore,
      cacheStore: cacheStore,
      responseCache: responseCache,
      coverCache: coverCache,
      clearPersistedCaches: () async {
        // 只清应用拥有的缓存根与搜索历史；support/凭据/偏好/收藏绝不触碰。
        await paths.clearCache();
        await storage.remove(SettingsStore.keySearchHistory);
      },
      log: log,
    );
  } catch (error) {
    // 装配失败时收回已经创建的原生资源；AppComposition 尚未接管这些实例。
    final NodeHostBridgeChannel? channel = channelRef;
    if (channel != null) {
      try {
        await channel.close();
      } catch (_) {
        // 清理失败不能覆盖原始装配错误。
      }
    }
    final PlatformCacheStoreFactory? cacheFactory = cacheFactoryRef;
    if (cacheFactory != null) {
      try {
        await cacheFactory.dispose();
      } catch (_) {
        // 清理失败不能覆盖原始装配错误。
      }
    }
    final RhineCoverCache? covers = coverRef;
    if (covers != null) {
      try {
        await covers.dispose();
      } catch (_) {
        // 清理失败不能覆盖原始装配错误。
      }
    }
    final JustAudioEngine? audio = audioRef;
    if (audio != null) {
      try {
        await audio.dispose();
      } catch (_) {
        // 同上。
      }
    }
    rethrow;
  }
}

/// 把平台层 [AudioQueueItem] 适配到 app 层通知端口。
class _JustAudioPlaybackNotifications implements PlaybackNotificationPort {
  _JustAudioPlaybackNotifications(this._engine);

  final JustAudioEngine _engine;

  @override
  void bind({
    Future<void> Function()? onNext,
    Future<void> Function()? onPrevious,
    Future<void> Function(int index)? onSelectQueueItem,
    Future<void> Function()? onStop,
  }) {
    _engine.bindNotificationCallbacks(
      onNext: onNext,
      onPrevious: onPrevious,
      onSelectQueueItem: onSelectQueueItem,
      onStop: onStop,
    );
  }

  @override
  void showTrack(Track track) {
    _engine.updateNowPlaying(_item(track));
  }

  @override
  void showQueue(List<Track> tracks, {int? currentIndex}) {
    _engine.updateQueue(
      tracks.map(_item).toList(growable: false),
      currentIndex: currentIndex,
    );
  }

  @override
  void clear() {
    _engine.clearNotification();
  }

  @override
  void dispose() {
    _engine.clearNotification();
  }

  AudioQueueItem _item(Track track) => AudioQueueItem(
        id: track.key,
        title: track.title,
        artist: track.artistsLabel.isEmpty ? null : track.artistsLabel,
        album: track.album.isEmpty ? null : track.album,
        duration: track.duration == Duration.zero ? null : track.duration,
        artUri: track.cover.isEmpty ? null : Uri.tryParse(track.cover),
      );
}
