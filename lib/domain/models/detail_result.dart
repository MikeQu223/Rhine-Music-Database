/// 详情接口的联合返回：主条目 + 曲目列表 + 上游附加信息。
library;

import 'library_item.dart';

class DetailResult {
  const DetailResult({
    required this.value,
    this.tracks = const <Track>[],
    this.extras = const <Object?>[],
  });

  final MediaItem? value;
  final List<Track> tracks;
  final List<Object?> extras;

  bool get isEmpty => value == null && tracks.isEmpty;
}
