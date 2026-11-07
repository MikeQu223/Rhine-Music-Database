/// 本地收藏的持久化端口；实现可以是文件、内存或测试替身。
library;

import '../../../domain/domain.dart';
import 'local_collections.dart';

abstract class LocalCollectionsStore {
  /// 读取指定来源的收藏；文件不存在或损坏时返回 null。
  Future<LocalCollections?> load(MusicProvider provider);

  /// 整体覆盖写入；失败时抛 [MusicFailure] 或其它异常。
  Future<void> save(LocalCollections collections);
}
