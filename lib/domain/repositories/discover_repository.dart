/// 发现页仓储。
library;

import '../models/library_item.dart';
import '../models/page_result.dart';

abstract class DiscoverRepository {
  Future<PageResult<MediaItem>> discover(
    String tab, {
    int offset = 0,
    String category = '',
    String newSongArea = '5',
  });

  Future<List<MediaCategory>> categories();
}
