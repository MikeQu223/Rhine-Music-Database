/// 应用层网关适配器：把 MusicGateway 接到各功能层的端口上。
///
/// 所有适配器都通过 gateway 回调取当前网关，而不是持有实例：账号作用域切换
/// （尤其酷狗标准版/概念版）必须重建 worker 通道，回调让控制器无需重建即可
/// 继续工作。适配器自身不执行任何缓存或去重策略，写操作一律 dedupe: false。
library;

import 'dart:async';

import '../core/json.dart';
import '../data/credential_store.dart';
import '../data/repositories/gateway_account_repository.dart';
import '../data/repositories/gateway_repositories.dart';
import '../domain/domain.dart';
import '../domain/repositories/repositories.dart';
import '../features/accounts/domain/account_scope.dart';
import '../features/accounts/domain/login_gateway.dart';
import '../features/discover/discover_route.dart';
import '../features/library/domain/library_gateway.dart';
import '../features/playback/playback_resolver.dart';
import '../features/queue/playback_history.dart';
import '../features/search/domain/search_gateway.dart';
import '../bridge/music_gateway.dart';

typedef MusicGatewayLookup = MusicGateway Function();
typedef AccountScopeGuard = Future<void> Function(AccountScope scope);

/// 把 MusicGateway 当前平台/版本对齐到目标作用域；由组合根负责重建通道。
class ScopeAccountGateway implements LoginGateway {
  ScopeAccountGateway({
    required MusicGatewayLookup gateway,
    required AccountScopeGuard ensureScope,
    CredentialStore? credentials,
    void Function(String message)? log,
    DateTime Function()? clock,
  })  : _gateway = gateway,
        _ensureScope = ensureScope,
        _credentials = credentials,
        _log = log,
        _clock = clock;

  final MusicGatewayLookup _gateway;
  final AccountScopeGuard _ensureScope;
  final CredentialStore? _credentials;
  final void Function(String message)? _log;
  final DateTime Function()? _clock;

  GatewayAccountRepository _repository() => GatewayAccountRepository(
        _gateway(),
        credentials: _credentials,
        log: _log,
        clock: _clock,
      );

  @override
  Future<Account> fetchAccount(AccountScope scope) async {
    await _ensureScope(scope);
    final GatewayAccountRepository repository = _repository();
    final Account? restored = await repository.restore();
    if (restored != null) {
      return restored;
    }
    return repository.load();
  }

  @override
  Future<void> logout(AccountScope scope) async {
    await _ensureScope(scope);
    await _repository().logout();
  }

  @override
  Future<QrTicket> createQr({
    required LoginMethod method,
    required String timestamp,
  }) async {
    await _ensureScope(method.scope);
    final QrLoginChallenge challenge = await _repository().beginQrLogin();
    return QrTicket(key: challenge.key, image: challenge.imageData);
  }

  @override
  Future<QrPollResult> checkQr({
    required LoginMethod method,
    required String key,
    required String timestamp,
  }) async {
    await _ensureScope(method.scope);
    final QrLoginStatus status = await _repository().pollQrLogin(key);
    return QrPollResult(code: status.code, message: status.message);
  }

  @override
  Future<void> cancelQr({required LoginMethod method, required String key}) async {
    await _ensureScope(method.scope);
    await _repository().cancelQrLogin(key);
  }

  @override
  Future<void> sendSmsCode({required String phone}) async {
    await _repository().sendCaptcha(phone);
  }

  @override
  Future<Account> loginWithSms({
    required String phone,
    required String captcha,
  }) =>
      _repository().loginWithCaptcha(phone: phone, captcha: captcha);
}

/// 搜索结果仓库：桥接 SearchRepository。
class RepositorySearchGateway implements SearchGateway {
  RepositorySearchGateway(this._repository, this._gateway);

  final SearchRepository _repository;
  final MusicGatewayLookup _gateway;

  @override
  Future<PageResult<MediaItem>> search({
    required MusicProvider provider,
    required MediaKind kind,
    required String query,
    int offset = 0,
  }) async {
    if (_gateway().provider != provider) {
      throw MusicFailure(
        kind: MusicFailureKind.provider,
        message: '当前网关属于 ' + _gateway().provider.displayName,
      );
    }
    return _repository.search(query, kind: kind, offset: offset);
  }
}

/// 个人库仓库：读操作走 GatewayLibraryRepository，写操作统一经 mutate。
class RepositoryLibraryGateway implements LibraryGateway {
  RepositoryLibraryGateway(this._gateway);

  final MusicGatewayLookup _gateway;

  GatewayLibraryRepository get _library => GatewayLibraryRepository(_gateway());

  static const int _pageSize = 30;

  static PageResult<MediaItem> _asItems(PageResult<Track> page) =>
      PageResult<MediaItem>(
        items: page.items,
        total: page.total,
        rawCount: page.rawCount,
        more: page.more,
      );

  @override
  Future<PageResult<MediaItem>> likedTracks(Account account, {int offset = 0}) async {
    final PageResult<Track> page = await _gateway().likedSongs();
    return _asItems(page);
  }

  @override
  Future<PageResult<MediaItem>> playlists(Account account, {int offset = 0}) =>
      _gateway().userPlaylists(account.uid);

  @override
  Future<PageResult<MediaItem>> collectedAlbums(Account account, {int offset = 0}) =>
      _gateway().likedAlbums();

  @override
  Future<PageResult<MediaItem>> collectedArtists(
    Account account, {
    int offset = 0,
  }) async {
    final Map<String, Object?> body = await _gateway().raw(
      '/artist/sublist',
      params: <String, Object?>{'limit': _pageSize, 'offset': offset},
      dedupe: false,
    );
    final Object? value = body['data'] ?? body['artists'];
    return PageResult.fromJson(value, MediaKind.artist);
  }

  @override
  Future<PageResult<MediaItem>> playlistTracks(
    Account account,
    Playlist playlist, {
    int offset = 0,
  }) async {
    final PageResult<Track> page = await _gateway().trackPage(playlist, offset);
    return _asItems(page);
  }

  @override
  Future<bool> setLiked(Account account, Track track, bool liked) async {
    await _library.setLiked(track, liked);
    return liked;
  }

  @override
  Future<Playlist> createPlaylist(Account account, String name) async {
    final Map<String, Object?> body = await _library.mutate(
      '/playlist/create',
      <String, Object?>{'name': name, 'timestamp': _timestamp()},
    );
    final Object? raw = body['playlist'] ?? body['data'] ?? body;
    final MediaItem? parsed = MediaItemCodec.parse(raw, MediaKind.playlist);
    if (parsed != null) {
      return Playlist.fromItem(parsed);
    }
    final Object? id = asJsonMap(raw)?['id'] ?? body['id'];
    final String playlistId = asString(id).isNotEmpty
        ? asString(id)
        : 'local-' + _timestamp().toRadixString(36);
    return Playlist.fromItem(
      MediaItem(
        provider: _gateway().provider,
        kind: MediaKind.playlist,
        id: playlistId,
        title: name,
      ),
    );
  }

  @override
  Future<Playlist> renamePlaylist(Account account, Playlist playlist, String name) async {
    await _library.mutate(
      '/playlist/name',
      <String, Object?>{'id': playlist.id, 'name': name, 'timestamp': _timestamp()},
    );
    return playlist.copyWith(title: name);
  }

  @override
  Future<void> deletePlaylist(Account account, Playlist playlist) async {
    await _library.mutate(
      '/playlist/delete',
      <String, Object?>{
        'id': playlist.id,
        'pid': playlist.id,
        'timestamp': _timestamp(),
      },
    );
  }

  @override
  Future<void> addTrack(Account account, Playlist playlist, Track track) async {
    await _library.mutate(
      '/playlist/tracks',
      <String, Object?>{
        'op': 'add',
        'pid': playlist.id,
        'tracks': track.id,
        'timestamp': _timestamp(),
      },
    );
  }

  @override
  Future<void> removeTrack(Account account, Playlist playlist, Track track) async {
    await _library.mutate(
      '/playlist/tracks',
      <String, Object?>{
        'op': 'del',
        'pid': playlist.id,
        'tracks': track.id,
        'timestamp': _timestamp(),
      },
    );
  }

  static int _timestamp() => DateTime.now().millisecondsSinceEpoch;
}

/// 发现页加载器：执行 DiscoverRequest 并解析成条目。
class DiscoverGatewayLoader {
  DiscoverGatewayLoader({
    required MusicGatewayLookup gateway,
    required PlaybackHistoryStore history,
    int pageSize = 30,
  })  : _gateway = gateway,
        _history = history,
        _pageSize = pageSize;

  final MusicGatewayLookup _gateway;
  final PlaybackHistoryStore _history;
  final int _pageSize;

  Future<PageResult<MediaItem>> page(DiscoverRequest request) async {
    switch (request.mode) {
      case DiscoverRouteMode.local:
        final List<Track> all = _history.read();
        final List<MediaItem> slice = all
            .skip(request.offset)
            .take(_pageSize)
            .toList(growable: false);
        return PageResult<MediaItem>(
          items: slice,
          total: all.length,
          rawCount: all.length,
          more: request.offset + slice.length < all.length,
        );
      case DiscoverRouteMode.api:
        final Object? category = request.args.length > 2 ? request.args[2] : null;
        return _gateway().discover(
          request.tab.wire,
          offset: request.offset,
          category: category is String ? category : '',
        );
      case DiscoverRouteMode.raw:
        final String route = request.route ?? '';
        if (route.isEmpty) {
          return const PageResult<MediaItem>();
        }
        final Map<String, Object?> body = await _gateway().raw(
          route,
          params: request.params,
          dedupe: false,
        );
        Object? value = _lookup(body, request.field);
        if (!_hasItems(value) && request.fallbackField != null) {
          value = _lookup(body, request.fallbackField);
        }
        final PageResult<MediaItem> parsed = PageResult.fromJson(
          value,
          request.kind ?? MediaKind.song,
        );
        if (request.moreField == null) {
          return parsed;
        }
        final bool more = parsed.more || _truthy(_lookup(body, request.moreField));
        return parsed.copyWith(more: more);
    }
  }

  Future<List<MediaCategory>> categories() => _gateway().categories();

  Future<List<MediaItem>> history() async => _history.read();

  static bool _hasItems(Object? value) {
    if (value is List) {
      return value.isNotEmpty;
    }
    if (value is Map) {
      return value.isNotEmpty;
    }
    return value != null;
  }

  static bool _truthy(Object? value) {
    if (value is bool) {
      return value;
    }
    if (value is num) {
      return value != 0;
    }
    if (value is String) {
      return value == 'true' || value == '1';
    }
    return false;
  }

  static Object? _lookup(Object? body, String? path) {
    if (path == null || path.isEmpty) {
      return body;
    }
    Object? node = body;
    for (final String segment in path.split('.')) {
      final Map<String, Object?>? map = asJsonMap(node);
      if (map == null) {
        return null;
      }
      node = map[segment];
    }
    return node;
  }
}

/// 播放解析：替代音源与试听都必须真的传给上游，不做静默降级。
class RepositoryPlaybackResolver implements PlaybackResolver {
  RepositoryPlaybackResolver(this._repository);

  final PlaybackRepository Function() _repository;

  @override
  Future<PlaybackSource?> resolve(
    Track track, {
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  }) async {
    final PlaybackRepository repository = _repository();
    final PlaybackSource source = preview
        ? await repository.preview(track, quality: quality, alternative: alternative)
        : await repository.playback(track, quality: quality, alternative: alternative);
    return source.url.isEmpty ? null : source;
  }
}
