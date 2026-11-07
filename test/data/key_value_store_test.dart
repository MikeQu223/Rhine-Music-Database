import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/key_value_store.dart';

void main() {
  late Directory directory;
  late File file;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('rhine-kv-');
    file = File(directory.path + '/preferences.json');
  });

  tearDown(() {
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });

  test('文件存储跨实例读取同一份偏好', () async {
    final first = JsonFileKeyValueStore(file);
    await first.write('theme', 'dark');
    await first.write('quality', 'hires');

    final second = JsonFileKeyValueStore(file);
    expect(await second.read('theme'), 'dark');
    expect(await second.read('quality'), 'hires');
    expect(await second.read('missing'), isNull);

    await second.remove('theme');
    final third = JsonFileKeyValueStore(file);
    expect(await third.read('theme'), isNull);
    expect(await third.read('quality'), 'hires');
  });

  test('损坏文件备份为 .corrupt 并回退为空', () async {
    await file.writeAsString('{not json');
    final logs = <String>[];
    final store = JsonFileKeyValueStore(file, log: logs.add);
    expect(await store.read('theme'), isNull);
    expect(logs.single, startsWith('settings.corrupt'));
    expect(File(file.path + '.corrupt').existsSync(), isTrue);
    await store.write('theme', 'light');
    expect(await JsonFileKeyValueStore(file).read('theme'), 'light');
  });
}
