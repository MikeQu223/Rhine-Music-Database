/// 运行时租约适配器：把各功能端口接到唯一的 [GatewayRuntime] 上。
///
/// 每个请求都在目标账号的独占租约内完成，租约覆盖上游调用的全部 await；
/// 组合根不再持有可被别处切换 provider 的裸 [MusicGateway]。
library;

import '../data/repositories/gateway_repositories.dart';
import '../domain/domain.dart';
import '../domain/repositories/repositories.dart';
import '../features/accounts/domain/account_scope.dart';
import '../features/discover/discover_route.dart';
import '../features/library/domain/library_gateway.dart';
import '../features/playback/playback_resolver.dart';
import '../features/queue/playback_history.dart';
import 'gateways/gateways.dart';

/// 由当前作用域和条目/曲目所属平台决定租约作用域。
///
/// 同平台优先复用当前作用域（酷狗标准版/概念版不能丢 edition）；跨平台条目
/// 明确按 provider 选择默认作用域，绝不把网易云请求发到刚切换的酷狗会话。
AccountScope scopeForProvider(
  AccountScope current,
  MusicProvider provider,
) {
  if (provider == current.provider) {
    return current;
  }
  return AccountScope.forProvider(provider);
}

/// 详情读取：条目详情按条目平台，歌手专辑/百科按当前作用域。
class LeaseDetailRepository implements DetailRepository {
  LeaseDetailRepository(this._runtime, this._currentScope);

  final GatewayRuntime _runtime;
  final AccountScope Function() _currentScope;

  @override
  Future<DetailResult> detail(MediaItem item) {
    final scope = scopeForProvider(
      _currentScope(),
      MusicProvider.parse(item.provider),
    );
    return _runtime.withGateway(
      scope,
      (gateway) => GatewayDetailRepository(gateway).detail(item),
    );
  }

  @override
  Future<PageResult<MediaItem>> artistAlbums(String artistId, {int offset = 0}) {
    return _runtime.withGateway(
      _currentScope(),
      (gateway) => GatewayDetailRepository(gateway).artistAlbums(
        artistId,
        offset: offset,
      ),
    );
  }

  @override
  Future<String> wiki(String id) {
    return _runtime.withGateway(
      _currentScope(),
      (gateway) => GatewayDetailRepository(gateway).wiki(id),
    );
  }
}

/// 播放仓储：曲目地址按曲目平台，歌单分页按条目平台。
class LeasePlaybackRepository implements PlaybackRepository {
  LeasePlaybackRepository(this._runtime, this._currentScope);

  final GatewayRuntime _runtime;
  final AccountScope Function() _currentScope;

  @override
  Future<PlaybackSource> playback(
    Track track, {
    AudioQuality quality = AudioQuality.defaultQuality,
    bool alternative = false,
  }) {
    return _runtime.withGateway(
      scopeForProvider(
        _currentScope(),
        MusicProvider.parse(track.provider),
      ),
      (gateway) => GatewayPlaybackRepository(gateway).playback(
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
    return _runtime.withGateway(
      scopeForProvider(
        _currentScope(),
        MusicProvider.parse(track.provider),
      ),
      (gateway) => GatewayPlaybackRepository(gateway).preview(
        track,
        quality: quality,
        alternative: alternative,
      ),
    );
  }

  @override
  Future<PageResult<Track>> trackPage(MediaItem item, int offset) {
    return _runtime.withGateway(
      scopeForProvider(
        _currentScope(),
        MusicProvider.parse(item.provider),
      ),
      (gateway) => GatewayPlaybackRepository(gateway).trackPage(item, offset),
    );
  }
}

/// 播放解析：保留试听/替代音源参数，空地址视为不可播放。
class LeasePlaybackResolver implements PlaybackResolver {
  LeasePlaybackResolver(this._repository);

  final LeasePlaybackRepository _repository;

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

/// 歌词读取：按曲目平台选择作用域。
class LeaseLyricsRepository implements LyricsRepository {
  LeaseLyricsRepository(this._runtime, this._currentScope);

  final GatewayRuntime _runtime;
  final AccountScope Function() _currentScope;

  @override
  Future<LyricDocument> lyrics(Track track) {
    return _runtime.withGateway(
      scopeForProvider(
        _currentScope(),
        MusicProvider.parse(track.provider),
      ),
      (gateway) => GatewayLyricsRepository(gateway).lyrics(track),
    );
  }
}

/// 发现页：本地历史由应用层切片，api/raw 交给冻结的发现适配器。
class LeaseDiscoverGateway {
  LeaseDiscoverGateway(
    this._runtime,
    this._currentScope,
    this._history, {
    int pageSize = 30,
  }) : _pageSize = pageSize;

  final GatewayRuntime _runtime;
  final AccountScope Function() _currentScope;
  final PlaybackHistoryStore _history;
  final int _pageSize;

  BridgeDiscoverGateway get _remote => BridgeDiscoverGateway(_runtime);

  Future<PageResult<MediaItem>> page(DiscoverRequest request) async {
    if (request.mode == DiscoverRouteMode.local) {
      final List<Track> all = _history.read();
      final List<MediaItem> slice = all
          .skip(request.offset)
          .take(_pageSize)
          .map<MediaItem>((Track track) => track)
          .toList(growable: false);
      return PageResult<MediaItem>(
        items: slice,
        total: all.length,
        rawCount: all.length,
        more: request.offset + slice.length < all.length,
      );
    }
    return _remote.page(request, scope: _currentScope());
  }

  Future<List<MediaCategory>> categories() =>
      _remote.categories(_currentScope());

  Future<List<MediaItem>> history() async =>
      _history.read().map<MediaItem>((Track track) => track).toList(growable: false);
}