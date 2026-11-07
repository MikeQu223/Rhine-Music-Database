import 'dart:async';

import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/models/page_result.dart';
import 'package:rhine_music_database/features/library/domain/library_gateway.dart';

typedef SetLikedHandler = Future<bool> Function(
  Account account,
  Track track,
  bool liked,
);
typedef CreatePlaylistHandler = Future<Playlist> Function(
  Account account,
  String name,
);
typedef RenamePlaylistHandler = Future<Playlist> Function(
  Account account,
  Playlist playlist,
  String name,
);
typedef DeletePlaylistHandler = Future<void> Function(
  Account account,
  Playlist playlist,
);
typedef TrackMutationHandler = Future<void> Function(
  Account account,
  Playlist playlist,
  Track track,
);

class SetLikedCall {
  const SetLikedCall(this.account, this.track, this.liked);

  final Account account;
  final Track track;
  final bool liked;
}

class PlaylistNameCall {
  const PlaylistNameCall(this.account, this.playlist, this.name);

  final Account account;
  final Playlist? playlist;
  final String name;
}

class PlaylistCall {
  const PlaylistCall(this.account, this.playlist);

  final Account account;
  final Playlist playlist;
}

class TrackCall {
  const TrackCall(this.account, this.playlist, this.track);

  final Account account;
  final Playlist playlist;
  final Track track;
}

class FakeLibraryGateway implements LibraryGateway {
  FakeLibraryGateway({
    List<MediaItem> liked = const <MediaItem>[],
    List<MediaItem> playlists = const <MediaItem>[],
    Map<String, List<MediaItem>> playlistTracks =
        const <String, List<MediaItem>>{},
    this.pageSize = 50,
  })  : likedItems = List<MediaItem>.of(liked),
        playlistItems = List<MediaItem>.of(playlists),
        playlistTrackItems = <String, List<MediaItem>>{
          for (final entry in playlistTracks.entries)
            entry.key: List<MediaItem>.of(entry.value),
        };

  final List<MediaItem> likedItems;
  final List<MediaItem> playlistItems;
  final Map<String, List<MediaItem>> playlistTrackItems;
  int pageSize;

  Object? likedTracksError;
  Object? playlistsError;
  Object? collectedAlbumsError;
  Object? collectedArtistsError;
  Object? playlistTracksError;
  Object? setLikedError;
  Object? createPlaylistError;
  Object? renamePlaylistError;
  Object? deletePlaylistError;
  Object? addTrackError;
  Object? removeTrackError;

  SetLikedHandler? setLikedHandler;
  CreatePlaylistHandler? createPlaylistHandler;
  RenamePlaylistHandler? renamePlaylistHandler;
  DeletePlaylistHandler? deletePlaylistHandler;
  TrackMutationHandler? addTrackHandler;
  TrackMutationHandler? removeTrackHandler;

  int likedTracksCalls = 0;
  int playlistsCalls = 0;
  int playlistTracksCalls = 0;
  int createPlaylistCalls = 0;
  int renamePlaylistCalls = 0;
  int deletePlaylistCalls = 0;
  int addTrackCalls = 0;
  int removeTrackCalls = 0;

  final List<SetLikedCall> setLikedCalls = <SetLikedCall>[];
  final List<PlaylistNameCall> createCalls = <PlaylistNameCall>[];
  final List<PlaylistNameCall> renameCalls = <PlaylistNameCall>[];
  final List<PlaylistCall> deleteCalls = <PlaylistCall>[];
  final List<TrackCall> addTrackCallsLog = <TrackCall>[];
  final List<TrackCall> removeTrackCallsLog = <TrackCall>[];

  @override
  Future<PageResult<MediaItem>> likedTracks(
    Account account, {
    int offset = 0,
  }) async {
    likedTracksCalls++;
    final error = likedTracksError;
    if (error != null) {
      throw error;
    }
    return _page(likedItems, offset);
  }

  @override
  Future<PageResult<MediaItem>> playlists(
    Account account, {
    int offset = 0,
  }) async {
    playlistsCalls++;
    final error = playlistsError;
    if (error != null) {
      throw error;
    }
    return _page(playlistItems, offset);
  }

  @override
  Future<PageResult<MediaItem>> collectedAlbums(
    Account account, {
    int offset = 0,
  }) async {
    final error = collectedAlbumsError;
    if (error != null) {
      throw error;
    }
    return const PageResult<MediaItem>();
  }

  @override
  Future<PageResult<MediaItem>> collectedArtists(
    Account account, {
    int offset = 0,
  }) async {
    final error = collectedArtistsError;
    if (error != null) {
      throw error;
    }
    return const PageResult<MediaItem>();
  }

  @override
  Future<PageResult<MediaItem>> playlistTracks(
    Account account,
    Playlist playlist, {
    int offset = 0,
  }) async {
    playlistTracksCalls++;
    final error = playlistTracksError;
    if (error != null) {
      throw error;
    }
    final items = playlistTrackItems[playlist.key] ?? <MediaItem>[];
    return _page(items, offset);
  }

  @override
  Future<bool> setLiked(Account account, Track track, bool liked) async {
    setLikedCalls.add(SetLikedCall(account, track, liked));
    final error = setLikedError;
    if (error != null) {
      throw error;
    }
    final handler = setLikedHandler;
    if (handler != null) {
      return handler(account, track, liked);
    }
    return liked;
  }

  @override
  Future<Playlist> createPlaylist(Account account, String name) async {
    createPlaylistCalls++;
    createCalls.add(PlaylistNameCall(account, null, name));
    final error = createPlaylistError;
    if (error != null) {
      throw error;
    }
    final handler = createPlaylistHandler;
    if (handler != null) {
      return handler(account, name);
    }
    final created = Playlist(
      provider: account.provider.wire,
      id: 'created-$createPlaylistCalls',
      title: name,
      creatorId: account.uid,
      extra: const <String, Object?>{'owned': true},
    );
    playlistItems.add(created);
    return created;
  }

  @override
  Future<Playlist> renamePlaylist(
    Account account,
    Playlist playlist,
    String name,
  ) async {
    renamePlaylistCalls++;
    renameCalls.add(PlaylistNameCall(account, playlist, name));
    final error = renamePlaylistError;
    if (error != null) {
      throw error;
    }
    final handler = renamePlaylistHandler;
    if (handler != null) {
      return handler(account, playlist, name);
    }
    return _replacePlaylist(playlist, name);
  }

  @override
  Future<void> deletePlaylist(
    Account account,
    Playlist playlist,
  ) async {
    deletePlaylistCalls++;
    deleteCalls.add(PlaylistCall(account, playlist));
    final error = deletePlaylistError;
    if (error != null) {
      throw error;
    }
    final handler = deletePlaylistHandler;
    if (handler != null) {
      return handler(account, playlist);
    }
    playlistItems.removeWhere((item) => item.key == playlist.key);
  }

  @override
  Future<void> addTrack(
    Account account,
    Playlist playlist,
    Track track,
  ) async {
    addTrackCalls++;
    addTrackCallsLog.add(TrackCall(account, playlist, track));
    final error = addTrackError;
    if (error != null) {
      throw error;
    }
    final handler = addTrackHandler;
    if (handler != null) {
      return handler(account, playlist, track);
    }
    _changeTrackCount(playlist, 1);
  }

  @override
  Future<void> removeTrack(
    Account account,
    Playlist playlist,
    Track track,
  ) async {
    removeTrackCalls++;
    removeTrackCallsLog.add(TrackCall(account, playlist, track));
    final error = removeTrackError;
    if (error != null) {
      throw error;
    }
    final handler = removeTrackHandler;
    if (handler != null) {
      return handler(account, playlist, track);
    }
    _changeTrackCount(playlist, -1);
  }

  PageResult<MediaItem> _page(List<MediaItem> all, int offset) {
    final start = offset < 0
        ? 0
        : (offset > all.length ? all.length : offset);
    final end = start + pageSize > all.length ? all.length : start + pageSize;
    final slice = all.sublist(start, end);
    return PageResult<MediaItem>(
      items: List<MediaItem>.unmodifiable(slice),
      total: all.length,
      rawCount: slice.length,
      more: end < all.length,
    );
  }

  Playlist _replacePlaylist(Playlist playlist, String name) {
    final index = playlistItems.indexWhere((item) => item.key == playlist.key);
    final renamed = Playlist.fromItem(playlist.copyWith(title: name));
    if (index >= 0) {
      playlistItems[index] = renamed;
    }
    return renamed;
  }

  void _changeTrackCount(Playlist playlist, int delta) {
    final index = playlistItems.indexWhere((item) => item.key == playlist.key);
    if (index < 0) {
      return;
    }
    final current = playlistItems[index];
    final next = current.trackCount + delta;
    playlistItems[index] = Playlist.fromItem(
      current.copyWith(trackCount: next < 0 ? 0 : next),
    );
  }
}
