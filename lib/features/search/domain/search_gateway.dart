/// M3 检索端口；实际桥接由 M1/M2 集成层实现，本 feature 不实现网络。
library;

import '../../../domain/models/library_item.dart';
import '../../../domain/models/page_result.dart';
import '../../../domain/provider.dart';

abstract class SearchGateway {
  Future<PageResult<MediaItem>> search({
    required MusicProvider provider,
    required MediaKind kind,
    required String query,
    int offset = 0,
  });
}
