import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/platform/storage/file_json_cache_store.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('rhine_file_cache_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('写入后可读，命中/未命中与字节统计可观察', () async {
    final store = FileJsonCacheStore(root);

    expect(await store.get('missing'), isNull);
    await store.put('a', <String, Object?>{'v': 1});
    expect(await store.get('a'), <String, Object?>{'v': 1});

    final stats = store.stats;
    expect(stats.hits, 1);
    expect(stats.misses, 1);
    expect(stats.entries, 1);
    expect(stats.bytes, 7);
    expect(store.log, contains('cache.hit a'));
  });

  test('索引持久化，跨实例可恢复', () async {
    final first = FileJsonCacheStore(root);
    await first.put('a', <String, Object?>{'v': 1});

    final second = FileJsonCacheStore(root);
    expect(await second.get('a'), <String, Object?>{'v': 1});
    expect(second.stats.entries, 1);
    expect(second.stats.hits, 1);
  });

  test('TTL 过期返回 null 并计入淘汰', () async {
    var now = DateTime.utc(2026, 1, 1);
    final store = FileJsonCacheStore(root, clock: () => now);
    await store.put('a', 'v', ttl: const Duration(seconds: 30));

    now = now.add(const Duration(seconds: 31));
    expect(await store.get('a'), isNull);
    expect(store.stats.evictions, 1);
    expect(store.stats.entries, 0);
  });

  test('新实例加载时丢弃已过期条目并重写索引', () async {
    var now = DateTime.utc(2026, 1, 1);
    final first = FileJsonCacheStore(root, clock: () => now);
    await first.put('a', 'v', ttl: const Duration(minutes: 1));

    now = now.add(const Duration(minutes: 2));
    final second = FileJsonCacheStore(root, clock: () => now);
    expect(await second.get('a'), isNull);

    final third = FileJsonCacheStore(root, clock: () => now);
    expect(await third.get('a'), isNull);
    expect(third.stats.entries, 0);
  });

  test('超过条目上限时淘汰最久未使用项', () async {
    final store = FileJsonCacheStore(root, maxEntries: 2);
    await store.put('a', 1);
    await store.put('b', 2);
    expect(await store.get('a'), 1);

    await store.put('c', 3);

    expect(await store.get('a'), 1);
    expect(await store.get('b'), isNull);
    expect(await store.get('c'), 3);
    expect(store.stats.evictions, 1);
  });

  test('超过字节上限的新值不写入', () async {
    final store = FileJsonCacheStore(root, maxBytes: 8);
    await store.put('big', 'x' * 100);

    expect(store.stats.entries, 0);
    expect(store.log, contains('cache.too-large big'));

    await store.put('ok', 'v');
    expect(await store.get('ok'), 'v');
  });

  test('加载时丢弃非法 key 并重写索引', () async {
    final index = File(root.path + Platform.pathSeparator + FileJsonCacheStore.indexFileName);
    await index.writeAsString(jsonEncode(<String, Object?>{
      'version': 1,
      'entries': <String, Object?>{
        'x' * 1025: <String, Object?>{
          'value': 'v',
          'expiresAt': DateTime.utc(2030).millisecondsSinceEpoch,
          'usedAt': DateTime.utc(2026).millisecondsSinceEpoch,
          'bytes': 3,
        },
      },
    }));

    final store = FileJsonCacheStore(root);
    expect(await store.get('missing'), isNull);
    expect(store.stats.entries, 0);
    expect(store.log.any((line) => line.startsWith('cache.index-invalid ')), isTrue);

    final reopened = FileJsonCacheStore(root);
    expect(await reopened.get('x' * 1025), isNull);
    expect(reopened.stats.entries, 0);
  });

  test('索引时间戳越界按非法条目丢弃且不影响其余条目', () async {
    final index = File(root.path + Platform.pathSeparator + FileJsonCacheStore.indexFileName);
    await index.writeAsString(jsonEncode(<String, Object?>{
      'version': 1,
      'entries': <String, Object?>{
        'overflow': <String, Object?>{
          'value': 'bad',
          'expiresAt': 8640000000000001,
          'usedAt': 0,
          'bytes': 3,
        },
        'underflow': <String, Object?>{
          'value': 'bad',
          'expiresAt': DateTime.utc(2030).millisecondsSinceEpoch,
          'usedAt': -8640000000000001,
          'bytes': 3,
        },
        'ok': <String, Object?>{
          'value': 'v',
          'expiresAt': DateTime.utc(2030).millisecondsSinceEpoch,
          'usedAt': DateTime.utc(2026).millisecondsSinceEpoch,
          'bytes': 3,
        },
      },
    }));

    final fixedNow = DateTime.utc(2026, 6, 1);
    final store = FileJsonCacheStore(root, clock: () => fixedNow);

    expect(await store.get('ok'), 'v');
    expect(await store.get('overflow'), isNull);
    expect(await store.get('underflow'), isNull);
    expect(store.stats.entries, 1);
    expect(store.log.any((line) => line.startsWith('cache.index-invalid ')), isTrue);
  });

  test('总字节超限时淘汰最久未使用项', () async {
    final store = FileJsonCacheStore(root, maxBytes: 10);
    await store.put('a', '1234567');
    await store.put('b', '1234567');

    expect(await store.get('a'), isNull);
    expect(await store.get('b'), '1234567');
    expect(store.stats.evictions, 1);
    expect(store.stats.bytes, 9);
  });

  test('损坏索引被隔离后仍可继续写入', () async {
    final index = File(root.path + Platform.pathSeparator + FileJsonCacheStore.indexFileName);
    await index.writeAsString('{not-json');

    final store = FileJsonCacheStore(root);
    expect(await store.get('a'), isNull);
    expect(store.log, contains('cache.corrupt'));

    final names = await root
        .list()
        .map((entity) => entity.path.substring(entity.path.lastIndexOf(Platform.pathSeparator) + 1))
        .toList();
    expect(names.any((name) => name.startsWith('cache.json.corrupt-')), isTrue);

    await store.put('a', 'v');
    expect(await store.get('a'), 'v');

    final reopened = FileJsonCacheStore(root);
    expect(await reopened.get('a'), 'v');
  });

  test('clear 只删除自己的索引文件，不碰其他文件', () async {
    final store = FileJsonCacheStore(root);
    await store.put('a', 'v');
    final foreign = File(root.path + Platform.pathSeparator + 'foreign.txt');
    await foreign.writeAsString('keep');
    final sub = Directory(root.path + Platform.pathSeparator + 'sub');
    await sub.create();
    final nested = File(sub.path + Platform.pathSeparator + 'keep.txt');
    await nested.writeAsString('keep');

    await store.clear();

    expect(store.log.last, 'cache.clear');
    expect(store.stats.entries, 0);
    expect(await store.get('a'), isNull);
    expect(await foreign.readAsString(), 'keep');
    expect(await nested.readAsString(), 'keep');
    final reopened = FileJsonCacheStore(root);
    expect(await reopened.get('a'), isNull);
  });

  test('remove 删除单个键并持久化', () async {
    final store = FileJsonCacheStore(root);
    await store.put('a', 'v');
    await store.remove('a');

    expect(await store.get('a'), isNull);
    expect(store.stats.bytes, 0);
    final reopened = FileJsonCacheStore(root);
    expect(await reopened.get('a'), isNull);
    expect(reopened.stats.entries, 0);
  });

  test('空 key 与超长 key 被安全拒绝', () async {
    final store = FileJsonCacheStore(root);
    await store.put('', 'v');
    await store.put('x' * 1025, 'v');
    expect(store.stats.entries, 0);
    expect(store.log.where((line) => line == 'cache.bad-key').length, 2);

    expect(await store.get(''), isNull);
    expect(store.stats.misses, 1);
  });

  test('并发写入被串行化且全部可见', () async {
    final store = FileJsonCacheStore(root);
    await Future.wait(<Future<void>>[
      store.put('a', 1),
      store.put('b', 2),
      store.put('c', 3),
    ]);

    expect(await store.get('a'), 1);
    expect(await store.get('b'), 2);
    expect(await store.get('c'), 3);
    expect(store.stats.entries, 3);

    final reopened = FileJsonCacheStore(root);
    expect(await reopened.get('a'), 1);
    expect(await reopened.get('b'), 2);
    expect(await reopened.get('c'), 3);
  });

  test('日志中的 key 去掉控制字符', () async {
    final store = FileJsonCacheStore(root);
    await store.put('bad' + String.fromCharCode(10) + 'key', 'v');

    expect(store.log.join('\n'), isNot(contains('bad' + String.fromCharCode(10))));
    expect(store.log, contains('cache.put bad?key'));
  });
}
