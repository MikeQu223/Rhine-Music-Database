/// 个人资料库端口的生产适配器：所有读写都包在目标账号的独占租约内。
///
/// 酷狗标准版与概念版共用 uid 空间，必须先用 [GatewayRuntime.scopeForAccount]
/// 找回账号实际所属版本；查不到时明确失败，绝不默认写进标准版。
library;

import '../../bridge/music_gateway.dart';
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
  static const int _trackPageSize = 100;

  @override
  Future<PageResult<MediaItem>> likedTracks(
    Account account, {
    int offset = 0,
  }) {
    final scope = _scopeOf(account);
    return _runtime.withGateway(scope, (gateway) async {
      if (gateway.provider == MusicProvider.netease) {
        // 网易云客户端只暴露 likedIDs + songs，没有 likedSongs。
        final ids = await gateway.likedIDs(account.uid);
        return _songsPage(gateway, ids, offset);
      }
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
    return _runtime.withGateway(scope, (gateway) async {
      // 三个来源的 userPlaylists 都返回完整列表且不接受 offset；这里在完整
      // 结果上切页，保证端口调用方拿到的 offset 不被静默丢弃。
      final page = await gateway.userPlaylists(account.uid);
      if (offset <= 0) {
        return page;
      }
      final start = offset < page.items.length ? offset : page.items.length;
      final items = page.items.sublist(start);
      return PageResult<MediaItem>(
        items: items,
        total: page.total > 0 ? page.total : page.items.length,
        rawCount: items.length,
        more: false,
      );
    });
  }

  @override
  Future<PageResult<MediaItem>> collectedAlbums(
    Account account, {
    int offset = 0,
  }) {
    final scope = _scopeOf(account);
    if (account.provider == MusicProvider.kugou) {
      // 酷狗 worker 的 likedAlbums 明确抛出不支持，这里提前给出可读文案。
      return Future<PageResult<MediaItem>>.error(
        const MusicFailure(
          kind: MusicFailureKind.unsupported,
          message: '酷狗 API 未提供收藏专辑读取，请从搜索或歌单浏览专辑',
        ),
      );
    }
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
    if (account.provider != MusicProvider.netease) {
      return Future<PageResult<MediaItem>>.error(
        const MusicFailure(
          kind: MusicFailureKind.unsupported,
          message: '当前来源暂不支持收藏歌手',
        ),
      );
    }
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
      if (gateway.provider == MusicProvider.netease) {
        // 网易云客户端没有 trackPage；详情返回全量 trackIds，按 100 分页取歌。
        final body = await gateway.raw(
          '/playlist/detail',
          params: <String, Object?>{'id': playlist.id},
          dedupe: false,
        );
        final info = asJsonMap(body['playlist']);
        final ids = _ids(info?['trackIds']);
        return _songsPage(gateway, ids, offset);
      }
      if (gateway.provider == MusicProvider.qq) {
        // QQ 客户端没有 trackPage；detail 会按真实歌单路由分页。
        final detail = await gateway.detail(playlist);
        final start = offset < 0 ? 0 : offset;
        final end = start + _trackPageSize < detail.tracks.length
            ? start + _trackPageSize
            : detail.tracks.length;
        final items = start < detail.tracks.length
            ? detail.tracks.sublist(start, end)
            : const <Track>[];
        // detail 返回完整歌单；trackCount 缺失时不能只拿当前页长度当总数，
        // 否则超过一页的歌单会被误判为没有下一页。
        final total = playlist.trackCount > detail.tracks.length
            ? playlist.trackCount
            : detail.tracks.length;
        return PageResult<MediaItem>(
          items: items,
          total: total,
          rawCount: items.length,
          more: start + items.length < total,
        );
      }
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
        '/playlist/name/update',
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

  /// 把一组歌曲 id 按 100 条分页，并调用各来源都实际存在的 songs 接口。
  Future<PageResult<MediaItem>> _songsPage(
    MusicGateway gateway,
    List<String> ids,
    int offset,
  ) async {
    final start = offset < 0 ? 0 : offset;
    if (start >= ids.length) {
      return PageResult<MediaItem>(total: ids.length);
    }
    final end = start + _trackPageSize < ids.length
        ? start + _trackPageSize
        : ids.length;
    final pageIds = ids.sublist(start, end);
    final tracks = await gateway.songs(pageIds);
    return PageResult<MediaItem>(
      items: tracks,
      total: ids.length,
      rawCount: pageIds.length,
      more: end < ids.length,
    );
  }

  List<String> _ids(Object? value) {
    final result = <String>[];
    for (final entry in asJsonList(value)) {
      if (entry is String && entry.isNotEmpty) {
        result.add(entry);
      } else if (entry is num) {
        result.add(entry.toString());
      } else {
        final id = asJsonMap(entry)?['id'];
        if (id is String && id.isNotEmpty) {
          result.add(id);
        } else if (id is num) {
          result.add(id.toString());
        }
      }
    }
    return result;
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
