import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/key_value_store.dart';
import 'package:rhine_music_database/platform/shared_preferences_key_value_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<SharedPreferencesKeyValueStore> openStore() async =>
      SharedPreferencesKeyValueStore(await SharedPreferences.getInstance());

  test('缺失键返回 null，空字符串是合法值', () async {
    final store = await openStore();
    expect(await store.read('theme'), isNull);
    await store.write('theme', '');
    expect(await store.read('theme'), '');
  });

  test('写入落盘：reload 后新实例仍能读到', () async {
    final store = await openStore();
    await store.write('theme', 'dark');
    await store.write('quality', 'hires');

    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();

    final reopened = await openStore();
    expect(await reopened.read('theme'), 'dark');
    expect(await reopened.read('quality'), 'hires');
    expect(await reopened.read('missing'), isNull);
  });

  test('覆盖写入只保留最新值', () async {
    final store = await openStore();
    await store.write('theme', 'light');
    await store.write('theme', 'dark');
    expect(await store.read('theme'), 'dark');
  });

  test('删除后 reload 不再存在，删除缺失键是空操作', () async {
    final store = await openStore();
    await store.write('theme', 'dark');
    await store.write('quality', 'hires');
    await store.remove('theme');
    await store.remove('absent');

    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();

    expect(preferences.getString('theme'), isNull);
    expect(preferences.getString('quality'), 'hires');
    expect(await store.read('theme'), isNull);
  });

  test('连续写入按调用顺序收敛', () async {
    final store = await openStore();
    await Future.wait(<Future<void>>[
      store.write('search-history', '["a"]'),
      store.write('search-history', '["a","b"]'),
      store.write('search-history', '["a","b","c"]'),
    ]);
    expect(await store.read('search-history'), '["a","b","c"]');
  });

  test('open() 读取既有平台值', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'theme': 'dark'});
    final store = await SharedPreferencesKeyValueStore.open();
    expect(await store.read('theme'), 'dark');
  });

  test('实现 KeyValueStore 契约，可注入偏好读写', () async {
    final KeyValueStore store = await openStore();
    await store.write('account-id-netease', '42');
    expect(await store.read('account-id-netease'), '42');
    await store.remove('account-id-netease');
    expect(await store.read('account-id-netease'), isNull);
  });
}
