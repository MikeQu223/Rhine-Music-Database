/// `data:` URL 的落盘：插件把二维码这种小图内联在响应里，登录面板要能把它画出来。
///
/// 与其它入口同语义：命中缓存、失败返回 null、超限放弃；解码出来的字节就是
/// 原始图片，不做任何再编码。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_art_cache.dart';

/// 1×1 透明 PNG：够小，又能逐字节断言。
const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

void main() {
  late Directory tempDir;
  late BasicArtCache cache;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('basic_art_cache_data_url');
    cache = BasicArtCache(directory: () async => tempDir.path);
  });

  tearDown(() async {
    await cache.close();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('data: URL 解出字节并落成缓存文件，第二次直接命中', () async {
    final String url = 'data:image/png;base64,$_pngBase64';

    final String? path = await cache.localPath(url);
    expect(path, isNotNull);
    final File file = File(path!);
    expect(file.existsSync(), isTrue);
    expect(await file.readAsBytes(), base64Decode(_pngBase64));

    // 命中缓存：路径不变，也不会再解一遍。
    expect(await cache.localPath(url), path);
  });

  test('非 base64 或解码失败的 data: URL 一律返回 null', () async {
    expect(await cache.localPath('data:text/plain,hello'), isNull);
    expect(await cache.localPath('data:image/png;base64,@@@'), isNull);
  });

  test('仍然只放行 http(s)，其它 scheme 不变', () async {
    expect(await cache.localPath('ftp://example.com/a.png'), isNull);
  });
}
