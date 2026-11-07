/// 音乐库仓储：收藏、歌单、订阅状态与写操作。
library;

import '../models/library_item.dart';
import '../models/page_result.dart';

abstract class LibraryRepository {
  Future<PageResult<MediaItem>> userPlaylists(String uid);

  Future<List<String>> likedIDs(String uid);

  Future<PageResult<Track>> likedSongs({int offset = 0});

  Future<PageResult<MediaItem>> likedAlbums({int offset = 0});

  Future<String> subscriptionStatus(String kind, String id);

  Future<void> setLiked(Track track, bool liked);

  Future<void> setSubscribed(String kind, String id, bool subscribed);

  Future<void> createPlaylist(String name);

  Future<void> renamePlaylist(String id, String name);

  Future<void> deletePlaylist(String id);

  Future<void> updatePlaylistTracks(
    String id, {
    required String trackId,
    required bool add,
  });

  Future<Map<String, Object?>> mutate(String route, Map<String, Object?> values);
}
