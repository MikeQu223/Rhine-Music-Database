/// 缓存目录与文件缓存的装配点：把 [PlatformCachePaths] 的 cache 子目录
/// 交给 [FileJsonCacheStore]。
library;

import 'dart:async';

import '../../data/cache_store.dart';
import 'file_json_cache_store.dart';
import 'platform_cache_paths.dart';

/// 每个 namespace 只保留一个 [FileJsonCacheStore] 实例。
///
/// [FileJsonCacheStore] 的索引是整文件读写；多个实例共享同一目录会互相
/// 覆盖内存镜像，并在清理后由存活实例把旧条目重新写回。工厂因此按
/// namespace 复用实例，并向 [PlatformCachePaths] 注册清理监听器：缓存根
/// 被清理后，存活实例会清空自身镜像与索引文件，避免“复活”。
class PlatformCacheStoreFactory {
  PlatformCacheStoreFactory(this.paths);

  final PlatformCachePaths paths;

  final Map<String, Future<JsonCacheStore>> _stores =
      <String, Future<JsonCacheStore>>{};
  bool _listening = false;
  Future<void>? _invalidating;

  /// 在 cache 根下创建（或复用）[namespace] 单段子目录并打开缓存。
  ///
  /// 同一 namespace 只有第一次调用的 [maxEntries]、[maxBytes]、[clock] 与
  /// [log] 生效；后续调用直接返回同一实例，避免多实例覆盖索引。
  Future<JsonCacheStore> open({
    String namespace = 'json',
    int maxEntries = 256,
    int maxBytes = 8 * 1024 * 1024,
    DateTime Function()? clock,
    void Function(String message)? log,
  }) async {
    final pending = _invalidating;
    if (pending != null) {
      await pending;
    }
    final existing = _stores[namespace];
    if (existing != null) {
      return existing;
    }
    final future = _create(
      namespace: namespace,
      maxEntries: maxEntries,
      maxBytes: maxBytes,
      clock: clock,
      log: log,
    );
    _stores[namespace] = future;
    try {
      return await future;
    } catch (_) {
      if (identical(_stores[namespace], future)) {
        _stores.remove(namespace);
      }
      rethrow;
    }
  }

  /// 停止监听并清理所有存活实例；测试或应用退出时使用。
  Future<void> dispose() async {
    final pending = _invalidating;
    if (pending != null) {
      await pending;
    }
    if (_listening) {
      paths.removeClearListener(_invalidate);
      _listening = false;
    }
    final stores = _stores.values.toList();
    _stores.clear();
    for (final future in stores) {
      try {
        final store = await future;
        if (store is FileJsonCacheStore) {
          await store.clear();
        }
      } catch (_) {
        // 已失效的实例不能阻止其余实例清理。
      }
    }
  }

  Future<JsonCacheStore> _create({
    required String namespace,
    required int maxEntries,
    required int maxBytes,
    required DateTime Function()? clock,
    required void Function(String message)? log,
  }) async {
    final directory = await paths.cacheSubdirectory(namespace);
    if (!_listening) {
      paths.addClearListener(_invalidate);
      _listening = true;
    }
    return FileJsonCacheStore(
      directory,
      maxEntries: maxEntries,
      maxBytes: maxBytes,
      clock: clock,
      log: log,
    );
  }

  Future<void> _invalidate() {
    final pending = _invalidating;
    if (pending != null) {
      return pending;
    }
    final stores = _stores.values.toList();
    final future = _clearStores(stores);
    // 先立起屏障再清空映射：失效期间 open 必须等待旧实例 clear 完成，
    // 否则会与旧索引的删除交错，产生同目录的第二个实例。
    _invalidating = future;
    _stores.clear();
    unawaited(future.whenComplete(() {
      if (identical(_invalidating, future)) {
        _invalidating = null;
      }
    }));
    return future;
  }

  Future<void> _clearStores(List<Future<JsonCacheStore>> stores) async {
    for (final future in stores) {
      try {
        final store = await future;
        if (store is FileJsonCacheStore) {
          // clear() 与缓存操作共用串行队列，会等未完成的 put 结束后再删索引。
          await store.clear();
        }
      } catch (_) {
        // 单个实例失效不能阻止其他实例完成失效。
      }
    }
  }
}
