/// 缓存目录与文件缓存的装配点：把 [PlatformCachePaths] 的 cache 子目录
/// 交给 [FileJsonCacheStore]。
library;

import '../../data/cache_store.dart';
import 'file_json_cache_store.dart';
import 'platform_cache_paths.dart';

class PlatformCacheStoreFactory {
  PlatformCacheStoreFactory(this.paths);

  final PlatformCachePaths paths;

  /// 在 cache 根下创建（或复用）[namespace] 单段子目录并打开缓存。
  Future<JsonCacheStore> open({
    String namespace = 'json',
    int maxEntries = 256,
    int maxBytes = 8 * 1024 * 1024,
    DateTime Function()? clock,
    void Function(String message)? log,
  }) async {
    final directory = await paths.cacheSubdirectory(namespace);
    return FileJsonCacheStore(
      directory,
      maxEntries: maxEntries,
      maxBytes: maxBytes,
      clock: clock,
      log: log,
    );
  }
}
