/// 个人库排序与分组；只在本地对已加载条目排序，不改变分页游标。
library;

import '../../../domain/models/library_item.dart';

enum LibrarySort {
  none('默认排序'),
  title('歌名'),
  album('专辑'),
  artist('歌手');

  const LibrarySort(this.label);

  final String label;
}

enum LibraryGroup {
  none('不分组'),
  artist('按歌手'),
  album('按专辑');

  const LibraryGroup(this.label);

  final String label;
}

String _sortValue(Track track, LibrarySort sort) {
  switch (sort) {
    case LibrarySort.none:
      return '';
    case LibrarySort.title:
      return track.title;
    case LibrarySort.album:
      return track.album;
    case LibrarySort.artist:
      return track.artistsLabel;
  }
}

List<Track> sortTracks(Iterable<Track> tracks, LibrarySort sort) {
  final result = tracks.toList(growable: false);
  if (sort == LibrarySort.none) {
    return result;
  }
  result.sort((left, right) {
    final a = _sortValue(left, sort).toLowerCase();
    final b = _sortValue(right, sort).toLowerCase();
    final compared = a.compareTo(b);
    if (compared != 0) {
      return compared;
    }
    return left.id.compareTo(right.id);
  });
  return result;
}

String groupKey(Track track, LibraryGroup group) {
  switch (group) {
    case LibraryGroup.none:
      return '';
    case LibraryGroup.artist:
      final label = track.artistsLabel;
      return label.isEmpty ? '未知歌手' : label;
    case LibraryGroup.album:
      return track.album.isEmpty ? '未知专辑' : track.album;
  }
}

/// 保持输入顺序的稳定分组；调用方先排序再分组。
Map<String, List<Track>> groupTracks(
  Iterable<Track> tracks,
  LibraryGroup group,
) {
  final result = <String, List<Track>>{};
  if (group == LibraryGroup.none) {
    return result;
  }
  for (final track in tracks) {
    final key = groupKey(track, group);
    result.putIfAbsent(key, () => <Track>[]).add(track);
  }
  return result;
}
