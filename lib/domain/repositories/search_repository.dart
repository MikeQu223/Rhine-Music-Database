/// 搜索仓储。
library;

import '../models/library_item.dart';
import '../models/page_result.dart';

abstract class SearchRepository {
  Future<PageResult<MediaItem>> search(String query, {MediaKind kind = MediaKind.song, int offset = 0});

  /// 搜索建议；平台不提供时返回空列表。
  Future<List<String>> suggest(String query);
}
