/// 个人资料库端口的生产适配器：所有读写都包在目标账号的独占租约内。
///
/// 酷狗标准版与概念版共用 uid 空间，必须先用 [GatewayRuntime.scopeForAccount]
/// 找回账号实际所属版本；查不到时明确失败，绝不默认写进标准版。
library;

import '../../core/json.dart';
import '../../data/repositories/gateway_repositories.dart';
import '../../domain/domain.dart';
import '../../features/accounts/domain/account_scope.dart';
import '../../features/library/domain/library_gateway.dart';
import 'gateway_runtime.dart';

class BridgeLibraryGateway implements LibraryGateway {
  BridgeLibraryGateway(
    this._runtime, {
    DateTime Function()? clock,
    AccountScope? preferredScope,
  })  : _clock = clock ?? DateTime.now,
        _preferredScope = preferredScope;

  final GatewayRuntime _runtime;
  final DateTime Function() _clock;

  /// 调用方所在入口的酷狗版本；同一 uid 两个版本都登录过时用它消歧。
  final AccountScope? _preferredScope;

  static const int _artistPageSize = 30;

  @override
  Future<PageResult<MediaItem>> likedTracks(
    Account account, {
    int offset = 0,
  }) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      final page = await gateway.likedSongs(offset: offset);
      return PageResult<MediaItem>(
        items: page.items,
        total: page.total,
        rawCount: page.rawCount,
        more: page.more,
      );
    });
  }

  @override
  Future<PageResult<MediaItem>> playlists(Account account, {int offset = 0}) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(
      scope,
      (gateway) => gateway.userPlaylists(account.uid),
    );
  }

  @override
  Future<PageResult<MediaItem>> collectedAlbums(
    Account account, {
    int offset = 0,
  }) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(
      scope,
      (gateway) => gateway.likedAlbums(offset: offset),
    );
  }

  @override
  Future<PageResult<MediaItem>> collectedArtists(
    Account account, {
    int offset = 0,
  }) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      final body = await gateway.raw(
        '/artist/sublist',
        params: <String, Object?>{
          'limit': _artistPageSize,
          'offset': offset,
        },
        dedupe: false,
      );
      final value = body['data'] ?? body['artists'];
      return PageResult.fromJson(value, MediaKind.artist);
    });
  }

  @override
  Future<PageResult<MediaItem>> playlistTracks(
    Account account,
    Playlist playlist, {
    int offset = 0,
  }) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      final page = await gateway.trackPage(playlist, offset);
      return PageResult<MediaItem>(
        items: page.items,
        total: page.total,
        rawCount: page.rawCount,
        more: page.more,
      );
    });
  }

  @override
  Future<bool> setLiked(Account account, Track track, bool liked) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      await GatewayLibraryRepository(gateway).setLiked(track, liked);
      return liked;
    });
  }

  @override
  Future<Playlist> createPlaylist(Account account, String name) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      final body = await GatewayLibraryRepository(gateway).mutate(
        '/playlist/create',
        <String, Object?>{'name': name, 'timestamp': _timestamp()},
      );
      final raw = body['playlist'] ?? body['data'] ?? body;
      final parsed = MediaItemCodec.parse(raw, MediaKind.playlist);
      if (parsed != null) {
        return Playlist.fromItem(parsed);
      }
      final id = asJsonMap(raw)?['id'] ?? body['id'];
      final playlistId = asString(id).isNotEmpty
          ? asString(id)
          : 'local-' + _timestamp().toRadixString(36);
      return Playlist.fromItem(
        MediaItem(
          provider: gateway.provider,
          kind: MediaKind.playlist,
          id: playlistId,
          title: name,
        ),
      );
    });
  }

  @override
  Future<Playlist> renamePlaylist(
    Account account,
    Playlist playlist,
    String name,
  ) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      await GatewayLibraryRepository(gateway).mutate(
        '/playlist/name',
        <String, Object?>{
          'id': playlist.id,
          'name': name,
          'timestamp': _timestamp(),
        },
      );
      return Playlist.fromItem(playlist.copyWith(title: name));
    });
  }

  @override
  Future<void> deletePlaylist(Account account, Playlist playlist) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      await GatewayLibraryRepository(gateway).mutate(
        '/playlist/delete',
        <String, Object?>{
          'id': playlist.id,
          'pid': playlist.id,
          'timestamp': _timestamp(),
        },
      );
    });
  }

  @override
  Future<void> addTrack(Account account, Playlist playlist, Track track) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      await GatewayLibraryRepository(gateway).mutate(
        '/playlist/tracks',
        <String, Object?>{
          'op': 'add',
          'pid': playlist.id,
          'tracks': track.id,
          'timestamp': _timestamp(),
        },
      );
    });
  }

  @override
  Future<void> removeTrack(Account account, Playlist playlist, Track track) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      await GatewayLibraryRepository(gateway).mutate(
        '/playlist/tracks',
        <String, Object?>{
          'op': 'del',
          'pid': playlist.id,
          'tracks': track.id,
          'timestamp': _timestamp(),
        },
      );
    });
  }

  AccountScope _scopeOf(Account account) {
    final scope = _runtime.scopeForAccount(
      account,
      preferred: _preferredScope,
    );
    if (scope == null) {
      throw const MusicFailure(
        kind: MusicFailureKind.provider,
        message: '该酷狗账号在标准版与概念版均已登录，请从对应入口操作',
      );
    }
    return scope;
  }

  int _timestamp() => _clock().millisecondsSinceEpoch;
}
