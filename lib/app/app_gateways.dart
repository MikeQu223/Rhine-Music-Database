/// 应用层租约适配器：每个真实请求都通过唯一的 [GatewayRuntime] 租约执行。
///
/// 作用域在调用开始的同步段捕获，随后才进入异步请求；账号切换不会让在途请求
/// 落到新账号或另一个酷狗版本上。组合根不再持有裸 MusicGateway，也不在这里
/// 创建第二个 BridgeCoordinator。
library;

import '../bridge/music_gateway.dart';
import '../data/cache_store.dart';
import '../data/repositories/gateway_repositories.dart';
import '../domain/domain.dart';
import '../domain/repositories/detail_repository.dart';
import '../domain/repositories/playback_repository.dart';
import '../features/accounts/domain/account_scope.dart';
import '../features/discover/discover_route.dart';
import '../features/library/domain/library_gateway.dart';
import '../features/lyrics/lyrics_repository.dart';
import '../features/playback/playback_resolver.dart';
import '../features/queue/playback_history.dart';
import 'gateways/gateways.dart';

AccountScope _scopeForProvider(
  MusicProvider provider,
  AccountScope fallback,
) {
  if (provider == fallback.provider) {
    return fallback;
  }
  return AccountScope.forProvider(provider);
}

AccountScope _scopeForWire(String wire, AccountScope fallback) {
  final MusicProvider? provider = MusicProvider.tryParse(wire);
  if (provider == null) {
    return fallback;
  }
  return _scopeForProvider(provider, fallback);
}

/// 详情端口：每次调用在当前作用域租约内复用同一个无状态仓储。
class RuntimeDetailRepository implements DetailRepository {
  RuntimeDetailRepository(this._runtime, this._scopeOf);

  final GatewayRuntime _runtime;
  final AccountScope Function() _scopeOf;

  GatewayDetailRepository? _repository;
  MusicGateway? _repositoryGateway;

  GatewayDetailRepository _repositoryFor(MusicGateway gateway) {
    if (!identical(_repositoryGateway, gateway)) {
      _repositoryGateway = gateway;
      _repository = GatewayDetailRepository(gateway);
    }
    return _repository!;
  }

  @override
  Future<DetailResult> detail(MediaItem item) {
    final AccountScope scope = _scopeForWire(item.provider, _scopeOf());
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => _repositoryFor(gateway).detail(item),
    );
  }

  @override
  Future<PageResult<MediaItem>> artistAlbums(
    String artistId, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => _repositoryFor(gateway).artistAlbums(
        artistId,
        offset: offset,
      ),
    );
  }

  @override
  Future<String> wiki(String id) {
    final AccountScope scope = _scopeOf();
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => _repositoryFor(gateway).wiki(id),
    );
  }
}

/// 播放资源端口：正式音源、替代音源与试听都传真实参数，不做静默降级。
class RuntimePlaybackRepository implements PlaybackRepository {
  RuntimePlaybackRepository(this._runtime, this._scopeOf);

  final GatewayRuntime _runtime;
  final AccountScope Function() _scopeOf;

  GatewayPlaybackRepository? _repository;
  MusicGateway? _repositoryGateway;

  GatewayPlaybackRepository _repositoryFor(MusicGateway gateway) {
    if (!identical(_repositoryGateway, gateway)) {
      _repositoryGateway = gateway;
      _repository = GatewayPlaybackRepository(gateway);
    }
    return _repository!;
  }

  @override
  Future<PlaybackSource> playback(
    Track track, {
    AudioQuality quality = AudioQuality.defaultQuality,
    bool alternative = false,
  }) {
    final AccountScope scope = _scopeForWire(track.provider, _scopeOf());
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => _repositoryFor(gateway).playback(
        track,
        quality: quality,
        alternative: alternative,
      ),
    );
  }

  @override
  Future<PlaybackSource> preview(
    Track track, {
    AudioQuality quality = AudioQuality.defaultQuality,
    bool alternative = false,
  }) {
    final AccountScope scope = _scopeForWire(track.provider, _scopeOf());
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => _repositoryFor(gateway).preview(
        track,
        quality: quality,
        alternative: alternative,
      ),
    );
  }

  @override
  Future<PageResult<Track>> trackPage(MediaItem item, int offset) {
    final AccountScope scope = _scopeForWire(item.provider, _scopeOf());
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => _repositoryFor(gateway).trackPage(item, offset),
    );
  }
}

/// 播放解析端口：空地址按不可播放处理，其余错误原样向上抛。
class RuntimePlaybackResolver implements PlaybackResolver {
  RuntimePlaybackResolver(this._runtime, this._scopeOf);

  final GatewayRuntime _runtime;
  final AccountScope Function() _scopeOf;
  late final RuntimePlaybackRepository _repository =
      RuntimePlaybackRepository(_runtime, _scopeOf);

  @override
  Future<PlaybackSource?> resolve(
    Track track, {
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  }) async {
    final PlaybackSource source = preview
        ? await _repository.preview(
            track,
            quality: quality,
            alternative: alternative,
          )
        : await _repository.playback(
            track,
            quality: quality,
            alternative: alternative,
          );
    return source.url.isEmpty ? null : source;
  }
}

/// 歌词端口：来源切换到其它平台时，用该平台作用域的租约请求。
class RuntimeLyricsRepository implements LyricsRepository {
  RuntimeLyricsRepository(
    this._runtime,
    this._scopeOf, {
    JsonCacheStore? cacheStore,
    void Function(String message)? log,
  })  : _cacheStore = cacheStore,
        _log = log;

  /// 文件缓存里歌词的最大存活时间；过期后仍会由源请求刷新。
  static const Duration _cacheTtl = Duration(days: 7);

  final GatewayRuntime _runtime;
  final AccountScope Function() _scopeOf;
  final JsonCacheStore? _cacheStore;
  final void Function(String message)? _log;

  GatewayLyricsRepository? _repository;
  MusicGateway? _repositoryGateway;

  GatewayLyricsRepository _repositoryFor(MusicGateway gateway) {
    if (!identical(_repositoryGateway, gateway)) {
      _repositoryGateway = gateway;
      _repository = GatewayLyricsRepository(gateway);
    }
    return _repository!;
  }

  @override
  Future<LyricDocument?> fetch(Track track, {String? source}) async {
    final String requested = (source ?? '').trim();
    if (requested == 'local') {
      throw MusicFailure.unsupported('本地歌词来源尚未接入');
    }
    final MusicProvider? provider =
        requested.isEmpty || requested == 'auto'
            ? null
            : MusicProvider.tryParse(requested);
    final AccountScope current = _scopeOf();
    final AccountScope scope = provider == null
        ? _scopeForWire(track.provider, current)
        : _scopeForProvider(provider, current);
    // scope.key 区分酷狗标准版/概念版，避免两个版本共用歌词缓存。
    final String cacheKey = 'lyrics:' +
        scope.key +
        ':' +
        track.id +
        ':' +
        (requested.isEmpty ? 'auto' : requested);
    final LyricDocument? cached = await _readCache(cacheKey);
    if (cached != null) {
      return cached;
    }
    final LyricDocument document = await _runtime.withGateway(
      scope,
      (MusicGateway gateway) => _repositoryFor(gateway).lyrics(track),
    );
    await _writeCache(cacheKey, document);
    return document;
  }

  Future<LyricDocument?> _readCache(String key) async {
    final JsonCacheStore? cache = _cacheStore;
    if (cache == null) {
      return null;
    }
    try {
      final Object? raw = await cache.get(key);
      if (raw == null) {
        return null;
      }
      final LyricDocument document = LyricDocument.fromJson(raw);
      return isValidLyricDocument(document) ? document : null;
    } catch (error) {
      _log?.call('lyrics.cache-read-failed ' + key + ': ' + error.toString());
      return null;
    }
  }

  Future<void> _writeCache(String key, LyricDocument document) async {
    final JsonCacheStore? cache = _cacheStore;
    if (cache == null || !isValidLyricDocument(document)) {
      return;
    }
    try {
      await cache.put(key, document.toJson(), ttl: _cacheTtl);
    } catch (error) {
      _log?.call('lyrics.cache-write-failed ' + key + ': ' + error.toString());
    }
  }

  /// 只清理歌词自己的文件缓存；失败向上抛，由清缓存入口如实报告。
  Future<void> clearCache() async {
    final JsonCacheStore? cache = _cacheStore;
    if (cache != null) {
      await cache.clear();
    }
  }
}

/// 个人库端口：酷狗版本在调用开始时捕获，Bridge 适配器的 preferredScope 是 final。
class RuntimeLibraryGateway implements LibraryGateway {
  RuntimeLibraryGateway(
    this._runtime,
    this._scopeOf, {
    DateTime Function()? clock,
  }) : _clock = clock;

  final GatewayRuntime _runtime;
  final AccountScope Function() _scopeOf;
  final DateTime Function()? _clock;

  BridgeLibraryGateway? _bridge;
  String? _bridgeScopeKey;

  BridgeLibraryGateway _bridgeFor(AccountScope scope) {
    if (_bridge == null || _bridgeScopeKey != scope.key) {
      _bridgeScopeKey = scope.key;
      _bridge = BridgeLibraryGateway(
        _runtime,
        clock: _clock,
        preferredScope: scope,
      );
    }
    return _bridge!;
  }

  @override
  Future<PageResult<MediaItem>> likedTracks(
    Account account, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).likedTracks(account, offset: offset);
  }

  @override
  Future<PageResult<MediaItem>> playlists(
    Account account, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).playlists(account, offset: offset);
  }

  @override
  Future<PageResult<MediaItem>> collectedAlbums(
    Account account, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).collectedAlbums(account, offset: offset);
  }

  @override
  Future<PageResult<MediaItem>> collectedArtists(
    Account account, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).collectedArtists(account, offset: offset);
  }

  @override
  Future<PageResult<MediaItem>> playlistTracks(
    Account account,
    Playlist playlist, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).playlistTracks(
      account,
      playlist,
      offset: offset,
    );
  }

  @override
  Future<bool> setLiked(Account account, Track track, bool liked) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).setLiked(account, track, liked);
  }

  @override
  Future<Playlist> createPlaylist(Account account, String name) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).createPlaylist(account, name);
  }

  @override
  Future<Playlist> renamePlaylist(
    Account account,
    Playlist playlist,
    String name,
  ) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).renamePlaylist(account, playlist, name);
  }

  @override
  Future<void> deletePlaylist(Account account, Playlist playlist) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).deletePlaylist(account, playlist);
  }

  @override
  Future<void> addTrack(Account account, Playlist playlist, Track track) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).addTrack(account, playlist, track);
  }

  @override
  Future<void> removeTrack(Account account, Playlist playlist, Track track) {
    final AccountScope scope = _scopeOf();
    return _bridgeFor(scope).removeTrack(account, playlist, track);
  }

  /// 详情页的收藏/订阅动作不在 LibraryGateway 端口内，仍在同一租约里执行。
  Future<void> setSubscribed(MediaItem item, bool subscribed) {
    final AccountScope scope = _scopeOf();
    return _runtime.withGateway(
      scope,
      (MusicGateway gateway) => GatewayLibraryRepository(gateway).setSubscribed(
        item.kind.wire,
        item.id,
        subscribed,
      ),
    );
  }
}

/// 发现页端口：本地历史留在应用层，远端页面交给固定 Bridge 适配器。
class RuntimeDiscoverGateway {
  RuntimeDiscoverGateway({
    required GatewayRuntime runtime,
    required AccountScope Function() scopeOf,
    required PlaybackHistoryStore history,
    int pageSize = 30,
  })  : _scopeOf = scopeOf,
        _history = history,
        _pageSize = pageSize,
        _bridge = BridgeDiscoverGateway(runtime);

  final AccountScope Function() _scopeOf;
  final PlaybackHistoryStore _history;
  final int _pageSize;
  final BridgeDiscoverGateway _bridge;

  Future<PageResult<MediaItem>> page(DiscoverRequest request) {
    if (request.mode == DiscoverRouteMode.local) {
      final List<Track> all = _history.read();
      final List<MediaItem> slice = all
          .skip(request.offset)
          .take(_pageSize)
          .toList(growable: false);
      return Future<PageResult<MediaItem>>.value(
        PageResult<MediaItem>(
          items: slice,
          total: all.length,
          rawCount: all.length,
          more: request.offset + slice.length < all.length,
        ),
      );
    }
    final AccountScope scope = _scopeOf();
    return _bridge.page(request, scope: scope);
  }

  Future<List<MediaCategory>> categories() {
    final AccountScope scope = _scopeOf();
    return _bridge.categories(scope);
  }

  Future<List<MediaItem>> history() async => _history.read();
}
