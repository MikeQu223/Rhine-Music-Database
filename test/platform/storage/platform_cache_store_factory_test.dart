import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/platform/storage/file_json_cache_store.dart';
import 'package:rhine_music_database/platform/storage/platform_cache_paths.dart';
import 'package:rhine_music_database/platform/storage/platform_cache_store_factory.dart';

void main() {
  late Directory sandbox;
  late Directory support;
  late Directory cache;
  late PlatformCachePaths paths;
  late PlatformCacheStoreFactory factory;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('rhine_cache_factory_');
    support = Directory(_join(sandbox.path, 'support'));
    cache = Directory(_join(sandbox.path, 'cache'));
    paths = PlatformCachePaths(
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
}

String _join(String base, String name) =>
    base.endsWith(Platform.pathSeparator)
        ? base + name
        : base + Platform.pathSeparator + name;
