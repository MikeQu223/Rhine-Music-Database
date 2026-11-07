/// 基于 MusicGateway 的只读/轻写仓储实现。
library;

import '../../core/json.dart';
import '../../domain/models/detail_result.dart';
import '../../domain/models/library_item.dart';
import '../../domain/models/lyrics.dart';
import '../../domain/models/page_result.dart';
import '../../domain/models/playback_source.dart';
import '../../domain/music_failure.dart';
import '../../domain/provider.dart';
import '../../domain/repositories/detail_repository.dart';
import '../../domain/repositories/discover_repository.dart';
import '../../domain/repositories/library_repository.dart';
import '../../domain/repositories/lyrics_repository.dart';
import '../../domain/repositories/playback_repository.dart';
import '../../domain/repositories/search_repository.dart';
import '../../bridge/music_gateway.dart';

class GatewaySearchRepository implements SearchRepository {
  GatewaySearchRepository(this._gateway);

  final MusicGateway _gateway;

  @override
  Future<PageResult<MediaItem>> search(
    String query, {
    MediaKind kind = MediaKind.song,
    int offset = 0,
  }) =>
      _gateway.search(query, kind: kind, offset: offset);

  @override
  Future<List<String>> suggest(String query) async {
    if (_gateway.provider != MusicProvider.netease) {
      return const <String>[];
    }
    final body = await _gateway.raw(
      '/search/suggest',
      params: <String, Object?>{'keywords': query, 'type': 'mobile'},
      dedupe: false,
    );
    final result = asJsonMap(body['result']);
    final values = <String>[];
    for (final entry in asJsonList(result?['allMatch'])) {
      final keyword = asString(asJsonMap(entry)?['keyword']);
      if (keyword.isNotEmpty) {
        values.add(keyword);
      }
    }
    return List<String>.unmodifiable(values);
  }
}

class GatewayLibraryRepository implements LibraryRepository {
  GatewayLibraryRepository(this._gateway);

  final MusicGateway _gateway;

  @override
  Future<PageResult<MediaItem>> userPlaylists(String uid) => _gateway.userPlaylists(uid);

  @override
  Future<List<String>> likedIDs(String uid) => _gateway.likedIDs(uid);

  @override
  Future<PageResult<Track>> likedSongs({int offset = 0}) => _gateway.likedSongs(offset: offset);

  @override
  Future<PageResult<MediaItem>> likedAlbums({int offset = 0}) => _gateway.likedAlbums(offset: offset);

  @override
  Future<String> subscriptionStatus(String kind, String id) =>
      _gateway.subscriptionStatus(kind, id);

  @override
  Future<void> setLiked(Track track, bool liked) async {
    await mutate('/like', <String, Object?>{'id': track.id, 'like': liked ? 'true' : 'false'});
  }

  @override
  Future<void> setSubscribed(String kind, String id, bool subscribed) async {
    final route = kind == 'playlist'
        ? '/playlist/subscribe'
        : kind == 'album'
            ? '/album/sub'
            : kind == 'artist'
                ? '/artist/sub'
                : null;
    if (route == null) {
      throw MusicFailure.unsupported('不支持的收藏类型：' + kind);
    }
    await mutate(route, <String, Object?>{'id': id, 't': subscribed ? 1 : 0});
  }

  @override
  Future<void> createPlaylist(String name) async {
    await mutate('/playlist/create', <String, Object?>{'name': name});
  }

  @override
  Future<void> renamePlaylist(String id, String name) async {
    await mutate('/playlist/name/update', <String, Object?>{'id': id, 'name': name});
  }

  @override
  Future<void> deletePlaylist(String id) async {
    await mutate('/playlist/delete', <String, Object?>{'id': id});
  }

  @override
  Future<void> updatePlaylistTracks(
    String id, {
    required String trackId,
    required bool add,
  }) async {
    await mutate('/playlist/tracks', <String, Object?>{
      'pid': id,
      'tracks': trackId,
      'op': add ? 'add' : 'del',
    });
  }

  /// QQ 走 mutate operation，其它平台直接写原始路由；写操作一律不缓存、不去重。
  @override
  Future<Map<String, Object?>> mutate(String route, Map<String, Object?> values) {
    if (_gateway.provider == MusicProvider.qq) {
      return _gateway.mutate(route, values);
    }
    return _gateway.raw(route, params: values, dedupe: false);
  }
}

class GatewayDiscoverRepository implements DiscoverRepository {
  GatewayDiscoverRepository(this._gateway);

  final MusicGateway _gateway;

  @override
  Future<PageResult<MediaItem>> discover(
    String tab, {
    int offset = 0,
    String category = '',
    String newSongArea = '5',
  }) =>
      _gateway.discover(
        tab,
        offset: offset,
        category: category.isEmpty ? '全部' : category,
        newSongArea: newSongArea.isEmpty ? '5' : newSongArea,
      );

  @override
  Future<List<MediaCategory>> categories() => _gateway.categories();
}

class GatewayDetailRepository implements DetailRepository {
  GatewayDetailRepository(this._gateway);

  final MusicGateway _gateway;

  @override
  Future<DetailResult> detail(MediaItem item) => _gateway.detail(item);

  @override
  Future<PageResult<MediaItem>> artistAlbums(String artistId, {int offset = 0}) =>
      _gateway.artistAlbums(artistId, offset: offset);

  @override
  Future<String> wiki(String id) => _gateway.wiki(id);
}

class GatewayPlaybackRepository implements PlaybackRepository {
  GatewayPlaybackRepository(this._gateway);

  final MusicGateway _gateway;

  @override
  Future<PlaybackSource> playback(
    Track track, {
    AudioQuality quality = AudioQuality.defaultQuality,
    bool alternative = false,
  }) =>
      _gateway.playback(track, quality: quality, alternative: alternative);

  @override
  Future<PlaybackSource> preview(
    Track track, {
    AudioQuality quality = AudioQuality.defaultQuality,
    bool alternative = false,
  }) =>
      _gateway.preview(track, quality: quality, alternative: alternative);

  @override
  Future<PageResult<Track>> trackPage(MediaItem item, int offset) =>
      _gateway.trackPage(item, offset);
}

class GatewayLyricsRepository implements LyricsRepository {
  GatewayLyricsRepository(this._gateway);

  final MusicGateway _gateway;

  @override
  Future<LyricDocument> lyrics(Track track) => _gateway.lyrics(track);
}
