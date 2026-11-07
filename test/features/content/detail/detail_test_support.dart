import 'package:rhine_music_database/domain/domain.dart';

import 'package:rhine_music_database/features/content/detail/content_detail_controller.dart';

Track buildTrack({
  String id = 't1',
  String title = '歌曲',
  String provider = 'netease',
  String album = '专辑',
  String artist = '歌手',
  String wiki = '',
  String description = '',
  String date = '',
  Duration duration = const Duration(seconds: 200),
}) {
  return Track(
    provider: provider,
    id: id,
    title: title,
    artist: artist,
    album: album,
    albumId: 'a1',
    wiki: wiki,
    description: description,
    date: date,
    duration: duration,
  );
}

Playlist buildPlaylist({
  String id = 'p',
  String title = '歌单',
  String provider = 'netease',
  String description = '',
  int trackCount = 0,
}) {
  return Playlist(
    provider: provider,
    id: id,
    title: title,
    description: description,
    trackCount: trackCount,
  );
}

MediaItem buildItem({
  MediaKind kind = MediaKind.song,
  String id = 't1',
  String title = '歌曲',
  String provider = 'netease',
  String album = '专辑',
  String artist = '歌手',
  String description = '',
  String wiki = '',
  String date = '',
  int trackCount = 0,
}) {
  return MediaItem(
    provider: provider,
    kind: kind,
    id: id,
    title: title,
    artist: artist,
    album: album,
    albumId: 'a1',
    description: description,
    wiki: wiki,
    date: date,
    trackCount: trackCount,
  );
}

class RecordingDetailActions extends ContentDetailActions {
  final List<String> calls = <String>[];
  MusicFailure? failure;

  MediaItem? playedItem;
  bool? replaceQueue;
  Track? playedTrack;
  List<Track>? playedQueue;
  bool? likedValue;
  bool? subscribedValue;

  void _maybeFail() {
    final error = failure;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<void> play(MediaItem item, {required bool replaceQueue}) async {
    _maybeFail();
    calls.add('play');
    playedItem = item;
    this.replaceQueue = replaceQueue;
  }

  @override
  Future<void> playTrack(Track track, {required List<Track> queue}) async {
    _maybeFail();
    calls.add('playTrack');
    playedTrack = track;
    playedQueue = queue;
  }

  @override
  Future<void> setLiked(Track track, {required bool liked}) async {
    _maybeFail();
    calls.add('setLiked');
    likedValue = liked;
  }

  @override
  Future<void> addToPlaylist(MediaItem item) async {
    _maybeFail();
    calls.add('addToPlaylist');
  }

  @override
  Future<void> addToQueue(MediaItem item) async {
    _maybeFail();
    calls.add('addToQueue');
  }

  @override
  Future<void> playNext(MediaItem item) async {
    _maybeFail();
    calls.add('playNext');
  }

  @override
  Future<void> openArtist(Artist artist) async {
    _maybeFail();
    calls.add('openArtist');
  }

  @override
  Future<void> copyLink(MediaItem item) async {
    _maybeFail();
    calls.add('copyLink');
  }

  @override
  Future<void> setSubscribed(MediaItem item, {required bool subscribed}) async {
    _maybeFail();
    calls.add('setSubscribed');
    subscribedValue = subscribed;
  }

  @override
  Future<void> removeFromPlaylist(MediaItem item) async {
    _maybeFail();
    calls.add('removeFromPlaylist');
  }

  @override
  Future<void> renamePlaylist(MediaItem item) async {
    _maybeFail();
    calls.add('renamePlaylist');
  }

  @override
  Future<void> deletePlaylist(MediaItem item) async {
    _maybeFail();
    calls.add('deletePlaylist');
  }
}
