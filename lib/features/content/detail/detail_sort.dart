import 'package:rhine_music_database/domain/domain.dart';

/// 详情曲目排序；与 Qt detail-sort 的四个选项一致。
enum DetailSortField { none, title, album, artist }

extension DetailSortFieldLabel on DetailSortField {
  String get label => switch (this) {
        DetailSortField.none => '默认排序',
        DetailSortField.title => '按歌曲名排序',
        DetailSortField.album => '按专辑名排序',
        DetailSortField.artist => '按歌手名排序',
      };
}

/// 稳定排序：字段相同的曲目保持原顺序。
List<Track> sortTracks(List<Track> tracks, DetailSortField field) {
  if (field == DetailSortField.none || tracks.length < 2) {
    return List<Track>.unmodifiable(tracks);
  }
  final decorated = <({int index, Track track})>[
    for (var index = 0; index < tracks.length; index += 1)
      (index: index, track: tracks[index]),
  ];
  decorated.sort((left, right) {
    final primary = _compare(left.track, right.track, field);
    if (primary != 0) {
      return primary;
    }
    return left.index.compareTo(right.index);
  });
  return List<Track>.unmodifiable(decorated.map((entry) => entry.track));
}

/// 按 UTF-16 code unit 比较；中文按码位而非拼音，与 Qt 的 localeAwareCompare 不同。
int _compare(Track left, Track right, DetailSortField field) {
  final leftValue = switch (field) {
    DetailSortField.title => left.title,
    DetailSortField.album => left.album.isNotEmpty ? left.album : left.albumId,
    DetailSortField.artist => left.artistsLabel,
    DetailSortField.none => '',
  };
  final rightValue = switch (field) {
    DetailSortField.title => right.title,
    DetailSortField.album => right.album.isNotEmpty ? right.album : right.albumId,
    DetailSortField.artist => right.artistsLabel,
    DetailSortField.none => '',
  };
  return leftValue.toLowerCase().compareTo(rightValue.toLowerCase());
}