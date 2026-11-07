/// 不可变资料库条目模型；解析只接受桥接层输出的规范化 JSON。
library;

import '../../core/json.dart';

enum MediaKind {
  song('song'),
  album('album'),
  playlist('playlist'),
  artist('artist');

  const MediaKind(this.wire);

  final String wire;

  static MediaKind? tryParse(Object? value) {
    if (value is MediaKind) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    for (final kind in MediaKind.values) {
      if (kind.wire == value) {
        return kind;
      }
    }
    return null;
  }

  /// 未知类别按歌曲处理，避免旧缓存直接丢失整页数据。
  static MediaKind parse(Object? value) => tryParse(value) ?? MediaKind.song;
}

/// 歌手值对象；资料库条目统一用 artists 保存多歌手。
class Artist {
  const Artist({required this.id, required this.name});

  final String id;
  final String name;

  factory Artist.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    return Artist(id: asString(map['id']), name: asString(map['name']));
  }

  Map<String, Object?> toJson() => <String, Object?>{'id': id, 'name': name};

  @override
  bool operator ==(Object other) =>
      other is Artist && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);

  @override
  String toString() => 'Artist($id, $name)';
}

const Set<String> _coreKeys = <String>{
  'provider',
  'kind',
  'id',
  'key',
  'title',
  'name',
  'artist',
  'artists',
  'creatorID',
  'albumID',
  'album',
  'cover',
  'description',
  'wiki',
  'date',
  'duration',
  'trackCount',
};

/// 资料库条目基类：歌曲/专辑/歌单/歌手共享字段，平台私有字段留在 extra。
class MediaItem {
  const MediaItem({
    required this.provider,
    required this.kind,
    required this.id,
    required this.title,
    this.artist = '',
    this.artists = const <Artist>[],
    this.creatorId = '',
    this.albumId = '',
    this.album = '',
    this.cover = '',
    this.description = '',
    this.wiki = '',
    this.date = '',
    this.duration = Duration.zero,
    this.trackCount = 0,
    this.extra = const <String, Object?>{},
  });

  final String provider;
  final MediaKind kind;
  final String id;
  final String title;
  final String artist;
  final List<Artist> artists;
  final String creatorId;
  final String albumId;
  final String album;
  final String cover;
  final String description;
  final String wiki;
  final String date;
  final Duration duration;
  final int trackCount;
  final Map<String, Object?> extra;

  /// 与 Qt/MusicData 的 key 完全一致：provider:kind:id。
  String get key => '$provider:${kind.wire}:$id';

  bool get isSong => kind == MediaKind.song;

  String get artistsLabel =>
      artist.isNotEmpty ? artist : artists.map((entry) => entry.name).join(' / ');

  Map<String, Object?> toJson() {
    final json = <String, Object?>{};
    extra.forEach((key, value) => json[key] = deepCopyJson(value));
    json['provider'] = provider;
    json['kind'] = kind.wire;
    json['id'] = id;
    json['key'] = key;
    json['title'] = title;
    json['artist'] = artist;
    json['artists'] = artists.map((entry) => entry.toJson()).toList(growable: false);
    json['creatorID'] = creatorId;
    json['albumID'] = albumId;
    json['album'] = album;
    json['cover'] = cover;
    json['description'] = description;
    json['wiki'] = wiki;
    json['date'] = date;
    json['duration'] = duration.inMilliseconds;
    json['trackCount'] = trackCount;
    return json;
  }

  /// 播放接口原样接收条目 JSON，平台私有字段必须一起回传。
  Map<String, Object?> playbackPayload() => toJson();

  MediaItem copyWith({
    String? title,
    String? artist,
    List<Artist>? artists,
    String? creatorId,
    String? albumId,
    String? album,
    String? cover,
    String? description,
    String? wiki,
    String? date,
    Duration? duration,
    int? trackCount,
    Map<String, Object?>? extra,
  }) =>
      _copy(
        title: title,
        artist: artist,
        artists: artists,
        creatorId: creatorId,
        albumId: albumId,
        album: album,
        cover: cover,
        description: description,
        wiki: wiki,
        date: date,
        duration: duration,
        trackCount: trackCount,
        extra: extra,
      );

  MediaItem _copy({
    String? title,
    String? artist,
    List<Artist>? artists,
    String? creatorId,
    String? albumId,
    String? album,
    String? cover,
    String? description,
    String? wiki,
    String? date,
    Duration? duration,
    int? trackCount,
    Map<String, Object?>? extra,
  }) =>
      MediaItem(
        provider: provider,
        kind: kind,
        id: id,
        title: title ?? this.title,
        artist: artist ?? this.artist,
        artists: artists ?? this.artists,
        creatorId: creatorId ?? this.creatorId,
        albumId: albumId ?? this.albumId,
        album: album ?? this.album,
        cover: cover ?? this.cover,
        description: description ?? this.description,
        wiki: wiki ?? this.wiki,
        date: date ?? this.date,
        duration: duration ?? this.duration,
        trackCount: trackCount ?? this.trackCount,
        extra: extra ?? this.extra,
      );

  @override
  bool operator ==(Object other) =>
      other is MediaItem &&
      other.provider == provider &&
      other.kind == kind &&
      other.id == id &&
      other.title == title &&
      other.artist == artist &&
      deepEquals(other.artists, artists) &&
      other.creatorId == creatorId &&
      other.albumId == albumId &&
      other.album == album &&
      other.cover == cover &&
      other.description == description &&
      other.wiki == wiki &&
      other.date == date &&
      other.duration == duration &&
      other.trackCount == trackCount &&
      deepEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(
        provider,
        kind,
        id,
        title,
        artist,
        deepHash(artists),
        creatorId,
        albumId,
        album,
        cover,
        description,
        wiki,
        date,
        duration,
        trackCount,
        deepHash(extra),
      );

  @override
  String toString() => '${kind.wire}:$id($title)';
}

class Track extends MediaItem {
  const Track({
    required super.provider,
    required super.id,
    required super.title,
    super.artist,
    super.artists,
    super.creatorId,
    super.albumId,
    super.album,
    super.cover,
    super.description,
    super.wiki,
    super.date,
    super.duration,
    super.trackCount,
    super.extra,
  }) : super(kind: MediaKind.song);

  factory Track.fromItem(MediaItem item) => Track(
        provider: item.provider,
        id: item.id,
        title: item.title,
        artist: item.artist,
        artists: item.artists,
        creatorId: item.creatorId,
        albumId: item.albumId,
        album: item.album,
        cover: item.cover,
        description: item.description,
        wiki: item.wiki,
        date: item.date,
        duration: item.duration,
        trackCount: item.trackCount,
        extra: item.extra,
      );

  /// QQ 播放需要的媒体文件标识。
  String get mediaId => asString(extra['mediaId']);

  /// 酷狗播放需要的专辑音频标识。
  String get albumAudioId => asString(extra['albumAudioID']);

  @override
  Track copyWith({
    String? title,
    String? artist,
    List<Artist>? artists,
    String? creatorId,
    String? albumId,
    String? album,
    String? cover,
    String? description,
    String? wiki,
    String? date,
    Duration? duration,
    int? trackCount,
    Map<String, Object?>? extra,
  }) =>
      Track(
        provider: provider,
        id: id,
        title: title ?? this.title,
        artist: artist ?? this.artist,
        artists: artists ?? this.artists,
        creatorId: creatorId ?? this.creatorId,
        albumId: albumId ?? this.albumId,
        album: album ?? this.album,
        cover: cover ?? this.cover,
        description: description ?? this.description,
        wiki: wiki ?? this.wiki,
        date: date ?? this.date,
        duration: duration ?? this.duration,
        trackCount: trackCount ?? this.trackCount,
        extra: extra ?? this.extra,
      );
}

class Album extends MediaItem {
  const Album({
    required super.provider,
    required super.id,
    required super.title,
    super.artist,
    super.artists,
    super.creatorId,
    super.albumId,
    super.album,
    super.cover,
    super.description,
    super.wiki,
    super.date,
    super.duration,
    super.trackCount,
    super.extra,
  }) : super(kind: MediaKind.album);

  factory Album.fromItem(MediaItem item) => Album(
        provider: item.provider,
        id: item.id,
        title: item.title,
        artist: item.artist,
        artists: item.artists,
        creatorId: item.creatorId,
        albumId: item.albumId,
        album: item.album,
        cover: item.cover,
        description: item.description,
        wiki: item.wiki,
        date: item.date,
        duration: item.duration,
        trackCount: item.trackCount,
        extra: item.extra,
      );
}

class Playlist extends MediaItem {
  const Playlist({
    required super.provider,
    required super.id,
    required super.title,
    super.artist,
    super.artists,
    super.creatorId,
    super.albumId,
    super.album,
    super.cover,
    super.description,
    super.wiki,
    super.date,
    super.duration,
    super.trackCount,
    super.extra,
  }) : super(kind: MediaKind.playlist);

  factory Playlist.fromItem(MediaItem item) => Playlist(
        provider: item.provider,
        id: item.id,
        title: item.title,
        artist: item.artist,
        artists: item.artists,
        creatorId: item.creatorId,
        albumId: item.albumId,
        album: item.album,
        cover: item.cover,
        description: item.description,
        wiki: item.wiki,
        date: item.date,
        duration: item.duration,
        trackCount: item.trackCount,
        extra: item.extra,
      );

  /// 自建歌单（QQ/酷狗）与网易云 specialType=5 的歌单都不可改名或删除。
  bool get owned => asBool(extra['owned']);

  bool get special => asBool(extra['special']);

  bool get isFavorite => asBool(extra['isFavorite']);

  String get listId => asString(extra['listid']);

  int get listType => asInt(extra['listType']);

  bool get chart => asBool(extra['chart']);
}

class ArtistItem extends MediaItem {
  const ArtistItem({
    required super.provider,
    required super.id,
    required super.title,
    super.artist,
    super.artists,
    super.creatorId,
    super.albumId,
    super.album,
    super.cover,
    super.description,
    super.wiki,
    super.date,
    super.duration,
    super.trackCount,
    super.extra,
  }) : super(kind: MediaKind.artist);

  factory ArtistItem.fromItem(MediaItem item) => ArtistItem(
        provider: item.provider,
        id: item.id,
        title: item.title,
        artist: item.artist,
        artists: item.artists,
        creatorId: item.creatorId,
        albumId: item.albumId,
        album: item.album,
        cover: item.cover,
        description: item.description,
        wiki: item.wiki,
        date: item.date,
        duration: item.duration,
        trackCount: item.trackCount,
        extra: item.extra,
      );
}

/// 规范化条目解析；无效标识或缺失标题返回 null，不抛异常。
class MediaItemCodec {
  const MediaItemCodec._();

  static MediaItem? parse(Object? value, MediaKind kind) {
    final map = asJsonMap(value);
    if (map == null) {
      return null;
    }
    final rawId = map['id'];
    final id = rawId is String && rawId.isNotEmpty ? rawId : null;
    final rawTitle = map['title'] ?? map['name'];
    final title = rawTitle is String ? rawTitle : null;
    if (id == null || title == null) {
      return null;
    }
    final provider = asString(map['provider'], 'netease');
    final artists = _artists(map['artists']);
    final extra = <String, Object?>{};
    map.forEach((key, item) {
      if (!_coreKeys.contains(key)) {
        extra[key] = deepCopyJson(item);
      }
    });
    final item = MediaItem(
      provider: provider,
      kind: kind,
      id: id,
      title: title,
      artist: asString(map['artist']),
      artists: artists,
      creatorId: asString(map['creatorID']),
      albumId: asString(map['albumID']),
      album: asString(map['album']),
      cover: asString(map['cover']),
      description: asString(map['description']),
      wiki: asString(map['wiki']),
      date: asString(map['date']),
      duration: _duration(map['duration']),
      trackCount: asInt(map['trackCount']),
      extra: Map<String, Object?>.unmodifiable(extra),
    );
    return item;
  }

  static Track? track(Object? value) {
    final item = parse(value, MediaKind.song);
    return item == null ? null : Track.fromItem(item);
  }

  static Album? album(Object? value) {
    final item = parse(value, MediaKind.album);
    return item == null ? null : Album.fromItem(item);
  }

  static Playlist? playlist(Object? value) {
    final item = parse(value, MediaKind.playlist);
    return item == null ? null : Playlist.fromItem(item);
  }

  static ArtistItem? artist(Object? value) {
    final item = parse(value, MediaKind.artist);
    return item == null ? null : ArtistItem.fromItem(item);
  }

  static List<MediaItem> list(Object? value, MediaKind kind) {
    final result = <MediaItem>[];
    for (final entry in asJsonList(value)) {
      final item = parse(entry, kind);
      if (item != null) {
        result.add(item);
      }
    }
    return result;
  }

  static List<Track> tracks(Object? value) {
    final result = <Track>[];
    for (final entry in asJsonList(value)) {
      final track = MediaItemCodec.track(entry);
      if (track != null) {
        result.add(track);
      }
    }
    return result;
  }

  /// 从条目 JSON 还原具体子类，供会话快照恢复使用。
  static MediaItem? fromJson(Object? value) {
    final map = asJsonMap(value);
    if (map == null) {
      return null;
    }
    final kind = MediaKind.parse(map['kind']);
    final item = parse(map, kind);
    if (item == null) {
      return null;
    }
    switch (kind) {
      case MediaKind.song:
        return Track.fromItem(item);
      case MediaKind.album:
        return Album.fromItem(item);
      case MediaKind.playlist:
        return Playlist.fromItem(item);
      case MediaKind.artist:
        return ArtistItem.fromItem(item);
    }
  }

  static List<Artist> _artists(Object? value) {
    final result = <Artist>[];
    for (final entry in asJsonList(value)) {
      final artist = Artist.fromJson(entry);
      if (artist.name.isNotEmpty) {
        result.add(artist);
      }
    }
    return List<Artist>.unmodifiable(result);
  }

  static Duration _duration(Object? value) {
    if (value is String) {
      final parsed = int.tryParse(value);
      return Duration(milliseconds: parsed ?? 0);
    }
    return Duration(milliseconds: asInt(value));
  }
}
