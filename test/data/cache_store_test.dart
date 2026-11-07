import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/cache_store.dart';

void main() {
  test('命中与未命中统计可观察', () async {
    final store = MemoryJsonCacheStore();
    expect(await store.get('missing'), isNull);
    await store.put('a', <String, Object?>{'v': 1});
    expect(await store.get('a'), <String, Object?>{'v': 1});
    final stats = store.stats;
    expect(stats.hits, 1);
    expect(stats.misses, 1);
    expect(stats.entries, 1);
    expect(store.log, isNotEmpty);
  });

  test('TTL 过期后失效', () async {
    var now = DateTime(2026, 1, 1);
    final store = MemoryJsonCacheStore(clock: () => now);
    await store.put('a', 'v', ttl: const Duration(seconds: 30));
    now = now.add(const Duration(seconds: 31));
    expect(await store.get('a'), isNull);
    expect(store.stats.evictions, 1);
  });

  test('超过条目上限时淘汰最久未使用项', () async {
    final store = MemoryJsonCacheStore(maxEntries: 2);
    await store.put('a', 1);
    await store.put('b', 2);
    await store.get('a');
    await store.put('c', 3);
    expect(await store.get('a'), 1);
    expect(await store.get('b'), isNull);
    expect(await store.get('c'), 3);
  });

  test('清空缓存不影响外部状态', () async {
    final store = MemoryJsonCacheStore();
    await store.put('a', 1);
    await store.clear();
    expect(await store.get('a'), isNull);
    expect(store.stats.entries, 0);
    expect(store.log, contains('cache.clear'));
  });
}
