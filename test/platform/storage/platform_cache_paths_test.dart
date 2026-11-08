import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/platform/storage/platform_cache_paths.dart';

void main() {
  late Directory sandbox;
  late Directory support;
  late Directory cache;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('rhine_cache_paths_');
    support = Directory(_join(sandbox.path, 'support'));
    cache = Directory(_join(sandbox.path, 'cache'));
  });

  tearDown(() async {
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  });

  PlatformCachePaths paths() => PlatformCachePaths(
        supportDirectory: () async => support,
        cacheDirectory: () async => cache,
      );

  test('support 与 cache 按需创建且互不相同', () async {
    final resolver = paths();
    final resolvedSupport = await resolver.support();
    final resolvedCache = await resolver.cache();

    expect(resolvedSupport.path, support.path);
    expect(resolvedCache.path, cache.path);
    expect(await resolvedSupport.exists(), isTrue);
    expect(await resolvedCache.exists(), isTrue);
    expect(resolvedSupport.path, isNot(resolvedCache.path));
  });

  test('cacheSubdirectory 只创建单段安全目录', () async {
    final resolver = paths();
    final directory = await resolver.cacheSubdirectory('covers');

    expect(directory.path, _join(cache.path, 'covers'));
    expect(await directory.exists(), isTrue);
    expect(await resolver.isInsideCache(directory.path), isTrue);
  });

  test('cacheSubdirectory 拒绝路径穿越与空段', () async {
    final resolver = paths();
    const invalid = <String>[
      '',
      '.',
      '..',
      '../escape',
      'a/b',
      r'a\b',
      '/absolute',
      'a\u0000b',
      'x' * 65,
    ];
    for (final name in invalid) {
      await expectLater(
        resolver.cacheSubdirectory(name),
        throwsA(isA<ArgumentError>()),
        reason: '应拒绝 ' + name,
      );
    }
    expect(await Directory(_join(cache.path, '..', 'escape')).exists(), isFalse);
  });

  test('isInsideCache 归一化 . 与 .. 后判断边界', () async {
    final resolver = paths();
    await resolver.cache();

    expect(await resolver.isInsideCache(cache.path), isTrue);
    expect(await resolver.isInsideCache(_join(cache.path, 'a', 'b')), isTrue);
    expect(await resolver.isInsideCache(_join(cache.path, 'a', '..', 'b')), isTrue);
    expect(await resolver.isInsideCache(_join(cache.path, '..', 'outside')), isFalse);
    expect(await resolver.isInsideCache(support.path), isFalse);
  });

  test('clearCache 递归清空 cache 根但保留根目录与 support', () async {
    final resolver = paths();
    final resolvedCache = await resolver.cache();
    final nested = Directory(_join(cache.path, 'nested', 'deep'));
    await nested.create(recursive: true);
    await File(_join(nested.path, 'data.bin')).writeAsString('cache');
    await File(_join(cache.path, 'top.txt')).writeAsString('cache');

    final supportFile = File(_join(support.path, 'preferences.json'));
    await support.create(recursive: true);
    await supportFile.writeAsString('{"theme":"dark"}');

    await resolver.clearCache();

    expect(await resolvedCache.exists(), isTrue);
    expect(await resolvedCache.list().isEmpty, isTrue);
    expect(await supportFile.exists(), isTrue);
    expect(await supportFile.readAsString(), '{"theme":"dark"}');
  });

  test('clearCache 不跟随符号链接', () async {
    if (Platform.isWindows) {
      return;
    }
    final resolver = paths();
    await resolver.cache();
    final outside = Directory(_join(sandbox.path, 'outside'));
    await outside.create();
    final outsideFile = File(_join(outside.path, 'keep.txt'));
    await outsideFile.writeAsString('keep');
    final link = Link(_join(cache.path, 'link'));
    await link.create(outside.path);

    await resolver.clearCache();

    expect(await link.exists(), isFalse);
    expect(await outsideFile.exists(), isTrue);
    expect(await outsideFile.readAsString(), 'keep');
  });

  test('cache 包含 support 时拒绝清理', () async {
    final unsafeSupport = Directory(_join(cache.path, 'support'));
    await unsafeSupport.create(recursive: true);
    final marker = File(_join(unsafeSupport.path, 'keep.txt'));
    await marker.writeAsString('keep');
    final resolver = PlatformCachePaths(
      supportDirectory: () async => unsafeSupport,
      cacheDirectory: () async => cache,
    );

    await expectLater(resolver.clearCache(), throwsA(isA<StateError>()));
    expect(await marker.exists(), isTrue);
  });

  test('注入的 provider 每次调用都会被使用', () async {
    var supportCalls = 0;
    var cacheCalls = 0;
    final resolver = PlatformCachePaths(
      supportDirectory: () async {
        supportCalls++;
        return support;
      },
      cacheDirectory: () async {
        cacheCalls++;
        return cache;
      },
    );

    await resolver.support();
    await resolver.cache();
    await resolver.cacheSubdirectory('one');
    expect(supportCalls, 1);
    expect(cacheCalls, greaterThanOrEqualTo(2));
  });
}

String _join(String base, String name) =>
    base.endsWith(Platform.pathSeparator)
        ? base + name
        : base + Platform.pathSeparator + name;
