import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/cache_store.dart';
import 'package:rhine_music_database/platform/storage/file_json_cache_store.dart';
import 'package:rhine_music_database/platform/storage/platform_cache_paths.dart';
import 'package:rhine_music_database/platform/storage/platform_cache_store_factory.dart';

void main() {
  late Directory sandbox;
  late Directory support;
  late Directory cache;
  late _CountingPaths paths;
  late PlatformCacheStoreFactory factory;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('rhine_cache_factory_');
    support = Directory(_join(sandbox.path, 'support'));
    cache = Directory(_join(sandbox.path, 'cache'));
    paths = _CountingPaths(
      supportDirectory: () async => support,
      cacheDirectory: () async => cache,
    );
    factory = PlatformCacheStoreFactory(paths);
  });

  tearDown(() async {
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  });

  test('在 cache 根下按 namespace 打开持久缓存', () async {
    final store = await factory.open(namespace: 'covers');
    await store.put('a', <String, Object?>{'v': 1});

    expect(await Directory(_join(cache.path, 'covers')).exists(), isTrue);
    final reopened = await factory.open(namespace: 'covers');
    expect(await reopened.get('a'), <String, Object?>{'v': 1});
    expect(reopened, isA<FileJsonCacheStore>());
  });

  test('同一 namespace 复用同一实例且只采用首次配置', () async {
    final first = await factory.open(namespace: 'shared', maxEntries: 1);
    final second = await factory.open(namespace: 'shared', maxEntries: 100);
    expect(identical(first, second), isTrue);

    await first.put('a', 1);
    await first.put('b', 2);
    expect(await second.get('a'), isNull);
    expect(await second.get('b'), 2);
  });

  test('open 透传 maxBytes 与 log', () async {
    final messages = <String>[];
    final store = await factory.open(
      namespace: 'limits',
      maxBytes: 8,
      log: messages.add,
    );
    await store.put('big', 'x' * 100);

    expect(store.stats.entries, 0);
    expect(messages, contains('cache.too-large big'));
  });

  test('不同 namespace 相互隔离', () async {
    final covers = await factory.open(namespace: 'covers');
    final lyrics = await factory.open(namespace: 'lyrics');
    await covers.put('same', 'cover');
    await lyrics.put('same', 'lyric');

    expect(await covers.get('same'), 'cover');
    expect(await lyrics.get('same'), 'lyric');

    final freshCovers = await factory.open(namespace: 'covers');
    final freshLyrics = await factory.open(namespace: 'lyrics');
    expect(await freshCovers.get('same'), 'cover');
    expect(await freshLyrics.get('same'), 'lyric');
  });

  test('拒绝穿越 namespace 且不创建越界目录', () async {
    await expectLater(
      factory.open(namespace: '../escape'),
      throwsA(isA<ArgumentError>()),
    );
    expect(await Directory(_join(sandbox.path, 'escape')).exists(), isFalse);
  });

  test('open 透传容量参数', () async {
    final store = await factory.open(namespace: 'small', maxEntries: 1);
    await store.put('a', 1);
    await store.put('b', 2);

    expect(await store.get('a'), isNull);
    expect(await store.get('b'), 2);
  });

  test('清理缓存保留 support 数据与已写入的凭据文件', () async {
    final store = await factory.open(namespace: 'covers');
    await store.put('a', 'v');
    await support.create(recursive: true);
    final preferences = File(_join(support.path, 'preferences.json'));
    await preferences.writeAsString('{"theme":"dark"}');
    final fakeCredential = File(_join(support.path, 'credential.placeholder'));
    await fakeCredential.writeAsString('opaque');

    await paths.clearCache();

    expect(await preferences.readAsString(), '{"theme":"dark"}');
    expect(await fakeCredential.readAsString(), 'opaque');
    final reopened = await factory.open(namespace: 'covers');
    expect(await reopened.get('a'), isNull);
  });

  test('清理缓存后存活实例不复活旧条目', () async {
    final store = await factory.open(namespace: 'live');
    await store.put('a', 'v');

    await paths.clearCache();

    expect(await store.get('a'), isNull);
    await store.put('b', 'v2');

    final fresh = await factory.open(namespace: 'live');
    expect(await fresh.get('a'), isNull);
    expect(await fresh.get('b'), 'v2');
  });

  test('清理进行中 open 等待失效完成后再创建实例', () async {
    Future<JsonCacheStore>? pendingOpen;
    final store = await factory.open(
      namespace: 'race',
      log: (message) {
        if (message == 'cache.clear' && pendingOpen == null) {
          pendingOpen = factory.open(namespace: 'race');
        }
      },
    );
    await store.put('a', 'v');
    paths.addClearListener(() async {
      paths.clearFinished = true;
    });

    await paths.clearCache();

    final reopened = await pendingOpen!;
    expect(paths.subdirectoryCalls, 2);
    expect(paths.createdAfterClear, isTrue);
    expect(identical(store, reopened), isFalse);
    expect(await reopened.get('a'), isNull);
  });

  test('dispose 后重新 open 得到新实例', () async {
    final first = await factory.open(namespace: 'disposed');
    await first.put('a', 'v');
    await factory.dispose();

    final second = await factory.open(namespace: 'disposed');
    expect(identical(first, second), isFalse);
    expect(await second.get('a'), isNull);
  });
}

String _join(String base, String name) =>
    base.endsWith(Platform.pathSeparator)
        ? base + name
        : base + Platform.pathSeparator + name;

class _CountingPaths extends PlatformCachePaths {
  _CountingPaths({
    required PlatformDirectoryProvider supportDirectory,
    required PlatformDirectoryProvider cacheDirectory,
  }) : super(
          supportDirectory: supportDirectory,
          cacheDirectory: cacheDirectory,
        );

  int subdirectoryCalls = 0;
  bool clearFinished = false;
  bool createdAfterClear = false;

  @override
  Future<Directory> cacheSubdirectory(String name) {
    subdirectoryCalls++;
    if (name == 'race' && subdirectoryCalls > 1) {
      createdAfterClear = clearFinished;
    }
    return super.cacheSubdirectory(name);
  }
}
