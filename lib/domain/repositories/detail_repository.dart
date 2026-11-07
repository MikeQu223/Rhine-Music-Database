/// 详情仓储：歌曲/专辑/歌单/歌手详情、歌手专辑与百科。
library;

import '../models/detail_result.dart';
import '../models/library_item.dart';
import '../models/page_result.dart';

abstract class DetailRepository {
  Future<DetailResult> detail(MediaItem item);

  Future<PageResult<MediaItem>> artistAlbums(String artistId, {int offset = 0});

  Future<String> wiki(String id);
}
