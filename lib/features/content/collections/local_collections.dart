/// 塞壬本地收藏模型：与 Qt LocalCollections 的文件结构保持兼容。
///
/// 文件格式（version 1）：
/// ```json
/// {
///   "version": 1,
///   "provider": "siren",
///   "liked": ["曲目 id", "按收藏先后追加"],
///   "playlists": [
///     {"id": "...", "name": "...", "createdAt": 1700000000000, "trackIDs": ["..."]}
///   ]
/// }
/// ```
/// liked 在文件里是“先收藏在前”，展示用的 [LocalCollections.likedIds] 反转为“新收藏在前”。
library;

import '../../../core/json.dart';
import '../../../domain/domain.dart';

/// 本地收藏文件版本，与 Qt 端一致。
const int localCollectionsVersion = 1;

/// 本地歌单；createdAt 为毫秒时间戳，trackIDs 保持加入顺序。
class LocalPlaylist {
  LocalPlaylist({
    required this.id,
    required this.name,
    required this.createdAt,
    List<String> trackIds = const <String>[],
  }) : _trackIds = List<String>.unmodifiable(_uniqueIds(trackIds));

  final String id;
  final String name;
  final int createdAt;
  final List<String> _trackIds;

  List<String> get trackIds => List<String>.unmodifiable(_trackIds);

  int get trackCount => _trackIds.length;

  LocalPlaylist copyWith({String? name, List<String>? trackIds}) {
    return LocalPlaylist(
      id: id,
      name: name ?? this.name,
      createdAt: createdAt,
      trackIds: trackIds ?? _trackIds,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'createdAt': createdAt,
        'trackIDs': List<String>.of(_trackIds),
      };

  /// 解析单条歌单；缺少 id/name 的损坏条目返回 null，由调用方丢弃。
  static LocalPlaylist? tryParse(Object? value) {
    final map = asJsonMap(value);
    if (map == null) {
      return null;
    }
    final id = asString(map['id']);
    final name = asString(map['name']).trim();
    if (id.isEmpty || name.isEmpty) {
      return null;
    }
    final tracks = <String>[];
    for (final entry in asJsonList(map['trackIDs'])) {
      final trackId = asString(entry);
      if (trackId.isNotEmpty && !tracks.contains(trackId)) {
        tracks.add(trackId);
      }
    }
    return LocalPlaylist(
      id: id,
      name: name,
      createdAt: asInt(map['createdAt']),
      trackIds: List<String>.unmodifiable(tracks),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LocalPlaylist &&
      other.id == id &&
      other.name == name &&
      other.createdAt == createdAt &&
      _sameTracks(other._trackIds, _trackIds);

  @override
  int get hashCode => Object.hash(id, name, createdAt, Object.hashAll(_trackIds));

  static bool _sameTracks(List<String> a, List<String> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var index = 0; index < a.length; index++) {
      if (a[index] != b[index]) {
        return false;
      }
    }
    return true;
  }

  @override
  String toString() => 'LocalPlaylist($id, $name, $trackCount)';
}

/// 不可变的本地收藏集合；所有写操作返回新实例，便于控制器做乐观更新与回滚。
class LocalCollections {
  LocalCollections({
    required this.provider,
    List<String> liked = const <String>[],
    List<LocalPlaylist> playlists = const <LocalPlaylist>[],
    this.version = localCollectionsVersion,
  })  : _liked = List<String>.unmodifiable(_dedupeIds(liked)),
        _playlists = List<LocalPlaylist>.unmodifiable(_dedupePlaylists(playlists));

  final MusicProvider provider;
  final int version;
  final List<String> _liked;
  final List<LocalPlaylist> _playlists;

  /// 文件内的收藏顺序（先收藏在前）。
  List<String> get likedInOrder => List<String>.unmodifiable(_liked);

  /// 展示顺序：新收藏在前。
  List<String> get likedIds => List<String>.unmodifiable(_liked.reversed);

  int get likedCount => _liked.length;

  /// 歌单按创建时间倒序；同一毫秒内保持插入顺序（对齐 Qt 的 stable_sort）。
  List<LocalPlaylist> get playlists {
    final decorated = <({int index, LocalPlaylist playlist})>[
      for (var index = 0; index < _playlists.length; index += 1)
        (index: index, playlist: _playlists[index]),
    ];
    decorated.sort((a, b) {
      final byTime = b.playlist.createdAt.compareTo(a.playlist.createdAt);
      return byTime != 0 ? byTime : a.index.compareTo(b.index);
    });
    return List<LocalPlaylist>.unmodifiable(
      decorated.map((entry) => entry.playlist),
    );
  }

  int get playlistCount => _playlists.length;

  bool get isEmpty => _liked.isEmpty && _playlists.isEmpty;

  bool get isNotEmpty => !isEmpty;

  bool isLiked(String trackId) => _liked.contains(trackId);

  LocalPlaylist? playlistById(String playlistId) {
    for (final playlist in _playlists) {
      if (playlist.id == playlistId) {
        return playlist;
      }
    }
    return null;
  }

  /// 收藏/取消收藏；状态未变化时返回自身，避免无意义的写盘。
  LocalCollections setLiked(String trackId, bool liked) {
    if (trackId.isEmpty) {
      return this;
    }
    final exists = _liked.contains(trackId);
    if (exists == liked) {
      return this;
    }
    final next = List<String>.of(_liked);
    if (liked) {
      next.add(trackId);
    } else {
      next.removeWhere((id) => id == trackId);
    }
    return LocalCollections(
      provider: provider,
      liked: next,
      playlists: _playlists,
      version: version,
    );
  }

  /// 新增或整体替换同 id 的歌单。
  LocalCollections upsertPlaylist(LocalPlaylist playlist) {
    final next = <LocalPlaylist>[];
    var replaced = false;
    for (final entry in _playlists) {
      if (entry.id == playlist.id) {
        next.add(playlist);
        replaced = true;
      } else {
        next.add(entry);
      }
    }
    if (!replaced) {
      next.add(playlist);
    }
    return LocalCollections(
      provider: provider,
      liked: _liked,
      playlists: next,
      version: version,
    );
  }

  LocalCollections renamePlaylist(String playlistId, String name) {
    final playlist = playlistById(playlistId);
    if (playlist == null || playlist.name == name || name.isEmpty) {
      return this;
    }
    return upsertPlaylist(playlist.copyWith(name: name));
  }

  LocalCollections removePlaylist(String playlistId) {
    if (playlistById(playlistId) == null) {
      return this;
    }
    return LocalCollections(
      provider: provider,
      liked: _liked,
      playlists: _playlists.where((entry) => entry.id != playlistId).toList(),
      version: version,
    );
  }

  /// 把曲目加入/移出歌单；重复加入与移除不存在的曲目都返回自身。
  LocalCollections setTrackInPlaylist(
    String playlistId,
    String trackId, {
    required bool present,
  }) {
    final playlist = playlistById(playlistId);
    if (playlist == null || trackId.isEmpty) {
      return this;
    }
    final exists = playlist.trackIds.contains(trackId);
    if (exists == present) {
      return this;
    }
    final tracks = List<String>.of(playlist.trackIds);
    if (present) {
      tracks.add(trackId);
    } else {
      tracks.removeWhere((id) => id == trackId);
    }
    return upsertPlaylist(playlist.copyWith(trackIds: tracks));
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'version': version,
        'provider': provider.wire,
        'liked': List<String>.of(_liked),
        'playlists': <Object?>[
          for (final playlist in playlists) playlist.toJson(),
        ],
      };

  /// 解析收藏文件；版本或来源不匹配时返回 null，损坏条目被丢弃。
  static LocalCollections? tryParse(
    Object? value, {
    MusicProvider? expectedProvider,
  }) {
    final map = asJsonMap(value);
    if (map == null || asInt(map['version']) != localCollectionsVersion) {
      return null;
    }
    final provider = MusicProvider.tryParse(map['provider']);
    if (provider == null) {
      return null;
    }
    if (expectedProvider != null && provider != expectedProvider) {
      return null;
    }
    final liked = <String>[];
    for (final entry in asJsonList(map['liked'])) {
      final trackId = asString(entry);
      if (trackId.isNotEmpty) {
        liked.add(trackId);
      }
    }
    final playlists = <LocalPlaylist>[];
    for (final entry in asJsonList(map['playlists'])) {
      final playlist = LocalPlaylist.tryParse(entry);
      if (playlist != null) {
        playlists.add(playlist);
      }
    }
    return LocalCollections(provider: provider, liked: liked, playlists: playlists);
  }

  static List<String> _dedupeIds(Iterable<String> ids) => _uniqueIds(ids);

  static List<LocalPlaylist> _dedupePlaylists(Iterable<LocalPlaylist> playlists) {
    final seen = <String>{};
    final result = <LocalPlaylist>[];
    for (final playlist in playlists) {
      if (seen.add(playlist.id)) {
        result.add(playlist);
      }
    }
    return result;
  }

  @override
  String toString() =>
      'LocalCollections(${provider.wire}, liked: $likedCount, playlists: $playlistCount)';
}

List<String> _uniqueIds(Iterable<String> ids) {
  final seen = <String>{};
  final result = <String>[];
  for (final id in ids) {
    if (id.isNotEmpty && seen.add(id)) {
      result.add(id);
    }
  }
  return result;
}
