import '../../../domain/models/account.dart';
import '../../../domain/models/library_item.dart';
import '../../../domain/models/page_result.dart';

/// 资料库的 feature-local 端口；真实实现后续接入 bridge，UI 与控制器只依赖此接口。
abstract class LibraryGateway {
  Future<PageResult<MediaItem>> likedTracks(
    Account account, {
    int offset = 0,
  });

  Future<PageResult<MediaItem>> playlists(
    Account account, {
    int offset = 0,
  });

  Future<PageResult<MediaItem>> collectedAlbums(
    Account account, {
    int offset = 0,
  });

  Future<PageResult<MediaItem>> collectedArtists(
    Account account, {
    int offset = 0,
  });

  Future<PageResult<MediaItem>> playlistTracks(
    Account account,
    Playlist playlist, {
    int offset = 0,
  });

  /// 返回服务端最终的红心状态；调用方据此校正乐观更新。
  Future<bool> setLiked(Account account, Track track, bool liked);

  Future<Playlist> createPlaylist(Account account, String name);

  Future<Playlist> renamePlaylist(
    Account account,
    Playlist playlist,
    String name,
  );

  Future<void> deletePlaylist(Account account, Playlist playlist);

  Future<void> addTrack(Account account, Playlist playlist, Track track);

  Future<void> removeTrack(Account account, Playlist playlist, Track track);
}
