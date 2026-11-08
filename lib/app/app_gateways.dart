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
import '../features/search/domain/search_gateway.dart';
import 'app_response_cache.dart';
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
  RuntimeDetailRepository(
    this._runtime,
    this._scopeOf, {
    ResponseCacheClient? responseCache,
  }) : _responseCache = responseCache;

  final GatewayRuntime _runtime;
  final AccountScope Function() _scopeOf;
  final ResponseCacheClient? _responseCache;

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
    final ResponseCacheClient? cache = _responseCache;
    Future<DetailResult> load() => _runtime.withGateway(
          scope,
          (MusicGateway gateway) => _repositoryFor(gateway).detail(item),
        );
    if (cache == null) {
      return load();
    }
    return cache.readThrough<DetailResult>(
      scope: scope,
      key: ResponseCacheKeys.detail(item),
      ttl: ResponseCacheTtls.detail,
      decode: decodeDetailResult,
      encode: encodeDetailResult,
      load: load,
    );
  }

  @override
  Future<PageResult<MediaItem>> artistAlbums(
    String artistId, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    final ResponseCacheClient? cache = _responseCache;
    Future<PageResult<MediaItem>> load() => _runtime.withGateway(
          scope,
          (MusicGateway gateway) => _repositoryFor(gateway).artistAlbums(
            artistId,
            offset: offset,
          ),
        );
    if (cache == null) {
      return load();
    }
    return cache.readThrough<PageResult<MediaItem>>(
      scope: scope,
      key: ResponseCacheKeys.artistAlbums(artistId, offset),
      ttl: ResponseCacheTtls.artistAlbums,
      decode: decodeMediaPage,
      encode: encodeMediaPage,
      load: load,
    );
  }

  @override
  Future<String> wiki(String id) {
    final AccountScope scope = _scopeOf();
    final ResponseCacheClient? cache = _responseCache;
    Future<String> load() => _runtime.withGateway(
          scope,
          (MusicGateway gateway) => _repositoryFor(gateway).wiki(id),
        );
    if (cache == null) {
      return load();
    }
    return cache.readThrough<String>(
      scope: scope,
      key: ResponseCacheKeys.wiki(id),
      ttl: ResponseCacheTtls.wiki,
      decode: (Object? json) {
        if (json is! String) {
          throw const FormatException('缓存 wiki 不是字符串');
        }
        return json;
      },
      encode: (String value) => value,
      load: load,
    );
  }
}

/// 播放资源端口：正式音源、替代音源与试听都传真实参数，不做静默降级。
class RuntimePlaybackRepository implements PlaybackRepository {
  RuntimePlaybackRepository(
    this._runtime,
    this._scopeOf, {
    ResponseCacheClient? responseCache,
  }) : _responseCache = responseCache;

  final GatewayRuntime _runtime;
  final AccountScope Function() _scopeOf;
  final ResponseCacheClient? _responseCache;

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
    final ResponseCacheClient? cache = _responseCache;
    Future<PageResult<Track>> load() => _runtime.withGateway(
          scope,
          (MusicGateway gateway) =>
              _repositoryFor(gateway).trackPage(item, offset),
        );
    if (cache == null) {
      return load();
    }
    return cache.readThrough<PageResult<Track>>(
      scope: scope,
      key: ResponseCacheKeys.trackPage(item, offset),
      ttl: ResponseCacheTtls.trackPage,
      decode: decodeTrackPage,
      encode: encodeMediaPage,
      load: load,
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
    ResponseCacheClient? responseCache,
  })  : _clock = clock,
        _responseCache = responseCache;

  final GatewayRuntime _runtime;
  final AccountScope Function() _scopeOf;
  final DateTime Function()? _clock;
  final ResponseCacheClient? _responseCache;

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

  Future<void> _invalidatePrefixes(
    AccountScope scope,
    List<String> prefixes,
  ) async {
    final ResponseCacheClient? cache = _responseCache;
    if (cache == null) {
      return;
    }
    for (final String prefix in prefixes) {
      await cache.invalidatePrefix(scope, prefix);
    }
  }

  /// 失效单个条目的详情键；详情键按条目自身 provider 归属，可能不同于当前作用域。
  Future<void> _invalidateItemDetail(AccountScope scope, MediaItem item) async {
    final ResponseCacheClient? cache = _responseCache;
    if (cache == null) {
      return;
    }
    await cache.invalidate(
      _scopeForWire(item.provider, scope),
      ResponseCacheKeys.detail(item),
    );
  }

  Future<PageResult<MediaItem>> _readPage({
    required AccountScope scope,
    required String key,
    required Duration ttl,
    required PageResult<MediaItem> Function(Object? json) decode,
    required Future<PageResult<MediaItem>> Function() load,
  }) {
    final ResponseCacheClient? cache = _responseCache;
    if (cache == null) {
      return load();
    }
    return cache.readThrough<PageResult<MediaItem>>(
      scope: scope,
      key: key,
      ttl: ttl,
      decode: decode,
      encode: encodeMediaPage,
      load: load,
    );
  }

  @override
  Future<PageResult<MediaItem>> likedTracks(
    Account account, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _readPage(
      scope: scope,
      key: ResponseCacheKeys.likedTracks(offset),
      ttl: ResponseCacheTtls.libraryPage,
      decode: decodeTrackPage,
      load: () => _bridgeFor(scope).likedTracks(account, offset: offset),
    );
  }

  @override
  Future<PageResult<MediaItem>> playlists(
    Account account, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _readPage(
      scope: scope,
      key: ResponseCacheKeys.playlists(offset),
      ttl: ResponseCacheTtls.libraryPage,
      decode: decodeMediaPage,
      load: () => _bridgeFor(scope).playlists(account, offset: offset),
    );
  }

  @override
  Future<PageResult<MediaItem>> collectedAlbums(
    Account account, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _readPage(
      scope: scope,
      key: ResponseCacheKeys.collectedAlbums(offset),
      ttl: ResponseCacheTtls.libraryPage,
      decode: decodeMediaPage,
      load: () => _bridgeFor(scope).collectedAlbums(account, offset: offset),
    );
  }

  @override
  Future<PageResult<MediaItem>> collectedArtists(
    Account account, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _readPage(
      scope: scope,
      key: ResponseCacheKeys.collectedArtists(offset),
      ttl: ResponseCacheTtls.libraryPage,
      decode: decodeMediaPage,
      load: () => _bridgeFor(scope).collectedArtists(account, offset: offset),
    );
  }

  @override
  Future<PageResult<MediaItem>> playlistTracks(
    Account account,
    Playlist playlist, {
    int offset = 0,
  }) {
    final AccountScope scope = _scopeOf();
    return _readPage(
      scope: scope,
      key: ResponseCacheKeys.playlistTracks(playlist.id, offset),
      ttl: ResponseCacheTtls.libraryPage,
      decode: decodeTrackPage,
      load: () => _bridgeFor(scope).playlistTracks(
        account,
        playlist,
        offset: offset,
      ),
    );
  }

  @override
  Future<bool> setLiked(Account account, Track track, bool liked) async {
    final AccountScope scope = _scopeOf();
    final bool result =
        await _bridgeFor(scope).setLiked(account, track, liked);
    await _invalidatePrefixes(scope, <String>[ResponseCacheKeys.likedPrefix]);
    return result;
  }

  @override
  Future<Playlist> createPlaylist(Account account, String name) async {
    final AccountScope scope = _scopeOf();
    final Playlist playlist =
        await _bridgeFor(scope).createPlaylist(account, name);
    await _invalidatePrefixes(scope, <String>[ResponseCacheKeys.playlistsPrefix]);
    return playlist;
  }

  @override
  Future<Playlist> renamePlaylist(
    Account account,
    Playlist playlist,
    String name,
  ) async {
    final AccountScope scope = _scopeOf();
    final Playlist renamed =
        await _bridgeFor(scope).renamePlaylist(account, playlist, name);
    await _invalidatePrefixes(scope, <String>[ResponseCacheKeys.playlistsPrefix]);
    await _invalidateItemDetail(scope, renamed);
    return renamed;
  }

  @override
  Future<void> deletePlaylist(Account account, Playlist playlist) async {
    final AccountScope scope = _scopeOf();
    await _bridgeFor(scope).deletePlaylist(account, playlist);
    final AccountScope itemScope = _scopeForWire(playlist.provider, scope);
    await _invalidatePrefixes(
      scope,
      <String>[
        ResponseCacheKeys.playlistsPrefix,
        ResponseCacheKeys.playlistPrefix(playlist.id),
      ],
    );
    // 曲目页键由详情/播放仓储按条目 provider 作用域发出，必须按同一作用域失效。
    await _invalidatePrefixes(
      itemScope,
      <String>[ResponseCacheKeys.trackPagePrefix(playlist)],
    );
    await _invalidateItemDetail(scope, playlist);
  }

  @override
  Future<void> addTrack(Account account, Playlist playlist, Track track) async {
    final AccountScope scope = _scopeOf();
    await _bridgeFor(scope).addTrack(account, playlist, track);
    final AccountScope itemScope = _scopeForWire(playlist.provider, scope);
    await _invalidatePrefixes(
      scope,
      <String>[
        ResponseCacheKeys.playlistsPrefix,
        ResponseCacheKeys.playlistPrefix(playlist.id),
      ],
    );
    await _invalidatePrefixes(
      itemScope,
      <String>[ResponseCacheKeys.trackPagePrefix(playlist)],
    );
    await _invalidateItemDetail(scope, playlist);
  }

  @override
  Future<void> removeTrack(Account account, Playlist playlist, Track track) async {
    final AccountScope scope = _scopeOf();
    await _bridgeFor(scope).removeTrack(account, playlist, track);
    final AccountScope itemScope = _scopeForWire(playlist.provider, scope);
    await _invalidatePrefixes(
      scope,
      <String>[
        ResponseCacheKeys.playlistsPrefix,
        ResponseCacheKeys.playlistPrefix(playlist.id),
      ],
    );
    await _invalidatePrefixes(
      itemScope,
      <String>[ResponseCacheKeys.trackPagePrefix(playlist)],
    );
    await _invalidateItemDetail(scope, playlist);
  }

  /// 详情页的收藏/订阅动作不在 LibraryGateway 端口内，仍在同一租约里执行。
  Future<void> setSubscribed(MediaItem item, bool subscribed) async {
    final AccountScope scope = _scopeOf();
    await _runtime.withGateway(
      scope,
      (MusicGateway gateway) => GatewayLibraryRepository(gateway).setSubscribed(
        item.kind.wire,
        item.id,
        subscribed,
      ),
    );
    final List<String> prefixes = switch (item.kind) {
      MediaKind.album => <String>[ResponseCacheKeys.albumsPrefix],
      MediaKind.artist => <String>[ResponseCacheKeys.artistsPrefix],
      MediaKind.playlist => <String>[ResponseCacheKeys.playlistsPrefix],
      MediaKind.song => <String>[ResponseCacheKeys.likedPrefix],
    };
    await _invalidatePrefixes(scope, prefixes);
    await _invalidateItemDetail(scope, item);
  }
}

/// 发现页端口：本地历史留在应用层，远端页面交给固定 Bridge 适配器。
class RuntimeDiscoverGateway {
  RuntimeDiscoverGateway({
    required GatewayRuntime runtime,
    required AccountScope Function() scopeOf,
    required PlaybackHistoryStore history,
    int pageSize = 30,
    ResponseCacheClient? responseCache,
  })  : _scopeOf = scopeOf,
        _history = history,
        _pageSize = pageSize,
        _responseCache = responseCache,
        _bridge = BridgeDiscoverGateway(runtime);

  final AccountScope Function() _scopeOf;
  final PlaybackHistoryStore _history;
  final int _pageSize;
  final ResponseCacheClient? _responseCache;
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
    final ResponseCacheClient? cache = _responseCache;
    Future<PageResult<MediaItem>> load() =>
        _bridge.page(request, scope: scope);
    if (cache == null) {
      return load();
    }
    return cache.readThrough<PageResult<MediaItem>>(
      scope: scope,
      key: ResponseCacheKeys.discover(request),
      ttl: ResponseCacheTtls.discoverPage,
      decode: decodeMediaPage,
      encode: encodeMediaPage,
      load: load,
    );
  }

  Future<List<MediaCategory>> categories() {
    final AccountScope scope = _scopeOf();
    final ResponseCacheClient? cache = _responseCache;
    Future<List<MediaCategory>> load() => _bridge.categories(scope);
    if (cache == null) {
      return load();
    }
    return cache.readThrough<List<MediaCategory>>(
      scope: scope,
      key: ResponseCacheKeys.discoverCategories,
      ttl: ResponseCacheTtls.discoverCategories,
      decode: decodeMediaCategories,
      encode: encodeMediaCategories,
      load: load,
    );
  }

  Future<List<MediaItem>> history() async => _history.read();
}

/// 搜索端口：只缓存分页元数据；查询串与页码都进入键，避免跨查询串页。
class CachedSearchGateway implements SearchGateway {
  CachedSearchGateway({
    required SearchGateway inner,
    ResponseCacheClient? responseCache,
    AccountScope Function()? scopeOf,
  })  : _inner = inner,
        _responseCache = responseCache,
        _scopeOf = scopeOf;

  final SearchGateway _inner;
  final ResponseCacheClient? _responseCache;
  final AccountScope Function()? _scopeOf;

  @override
  Future<PageResult<MediaItem>> search({
    required MusicProvider provider,
    required MediaKind kind,
    required String query,
    int offset = 0,
  }) {
    final ResponseCacheClient? cache = _responseCache;
    if (cache == null) {
      return _inner.search(
        provider: provider,
        kind: kind,
        query: query,
        offset: offset,
      );
    }
    final String normalized = query.trim();
    // 只有当前作用域与搜索 provider 一致时才沿用其酷狗版本；跨 provider 搜索
    // 必须用该 provider 自己的作用域，不能把结果写到当前账号的键下。
    final AccountScope current =
        _scopeOf?.call() ?? AccountScope.forProvider(provider);
    final AccountScope scope = current.provider == provider
        ? current
        : AccountScope.forProvider(provider);
    return cache.readThrough<PageResult<MediaItem>>(
      scope: scope,
      key: ResponseCacheKeys.search(provider, kind, normalized, offset),
      ttl: ResponseCacheTtls.searchPage,
      decode: decodeMediaPage,
      encode: encodeMediaPage,
      load: () => _inner.search(
        provider: provider,
        kind: kind,
        query: query,
        offset: offset,
      ),
    );
  }
}
