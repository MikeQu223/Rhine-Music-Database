import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/key_value_store.dart';
import 'package:rhine_music_database/data/settings_store.dart';
import 'package:rhine_music_database/domain/provider.dart';

void main() {
  late InMemoryKeyValueStore kv;
  late SettingsStore store;

  setUp(() {
    kv = InMemoryKeyValueStore();
    store = SettingsStore(kv);
  });

  test('空存储返回与 Qt 一致的默认偏好', () async {
    final settings = await store.load();
    expect(settings.provider, MusicProvider.netease);
    expect(settings.kugouEdition, 'standard');
    expect(settings.quality, AudioQuality.exhigh);
    // Qt 只在 alternate-source == "on" 时开启（MusicPlayer.cpp:187）。
    expect(settings.alternateSource, isFalse);
    expect(settings.localCoverCache, isTrue);
    // Qt 主题未写入时回落 light（NativeHudController.cpp:31-36）。
    expect(settings.theme, 'light');
    expect(settings.motion, isTrue);
    // Qt 只在 startup-animation == "on" 时开启（NativeHudController.cpp:37）。
    expect(settings.startupAnimation, isFalse);
  });

  test('保存后逐键写回并可重新加载', () async {
    const settings = AppSettings(
      provider: MusicProvider.qq,
      kugouEdition: 'lite',
      quality: AudioQuality.lossless,
      alternateSource: false,
      localCoverCache: false,
      theme: 'dark',
      motion: false,
      startupAnimation: false,
    );
    await store.save(settings);
    expect(await kv.read('provider'), 'qq');
    expect(await kv.read('kugou-edition'), 'lite');
    expect(await kv.read('quality'), 'lossless');
    expect(await kv.read('alternate-source'), 'off');
    expect(await kv.read('local-cover-cache-enabled'), 'off');
    expect(await kv.read('theme'), 'dark');
    // 动效沿用 Qt 词表 full/reduced（NativeHudController.cpp:883）。
    expect(await kv.read('motion'), 'reduced');
    expect(await kv.read('startup-animation'), 'off');
    expect(await store.load(), settings);
  });

  test('开启状态写成 Qt 认识的 on/full', () async {
    await store.save(const AppSettings(
      alternateSource: true,
      localCoverCache: true,
      motion: true,
      startupAnimation: true,
    ));
    expect(await kv.read('alternate-source'), 'on');
    expect(await kv.read('local-cover-cache-enabled'), 'on');
    expect(await kv.read('motion'), 'full');
    expect(await kv.read('startup-animation'), 'on');
  });

  test('未写入或非法开关值按 Qt 语义视为关闭', () async {
    await kv.write(SettingsStore.keyAlternate, '');
    await kv.write(SettingsStore.keyStartup, 'true');
    final settings = await store.load();
    expect(settings.alternateSource, isFalse);
    expect(settings.startupAnimation, isFalse);
    expect(settings.theme, 'light');
  });

  test('不覆盖 Qt 的 local-cover-cache 封面映射', () async {
    await kv.write('local-cover-cache', '{"1:1":"cover"}');
    await store.save(const AppSettings(localCoverCache: false));
    expect(await kv.read('local-cover-cache'), '{"1:1":"cover"}');
    expect(await kv.read('local-cover-cache-enabled'), 'off');
  });

  test('部分写入不会覆盖其它偏好', () async {
    await store.save(const AppSettings(theme: 'light', quality: AudioQuality.hires));
    await store.saveTheme('dark');
    await store.saveQuality(AudioQuality.standard);
    final settings = await store.load();
    expect(settings.theme, 'dark');
    expect(settings.quality, AudioQuality.standard);
  });

  test('账号键按 accountKey 隔离', () async {
    await store.saveAccount('qq', uid: 'u1', nickname: '甲');
    await store.saveAccount('netease', uid: 'u2', nickname: '乙');
    expect(await store.accountId('qq'), 'u1');
    expect(await store.accountId('netease'), 'u2');
    await store.clearAccount('qq');
    expect(await store.accountId('qq'), isNull);
    expect(await store.accountId('netease'), 'u2');
  });

  test('搜索历史损坏时回退为空列表', () async {
    await kv.write(SettingsStore.keySearchHistory, 'not-json');
    expect(await store.searchHistory(), isEmpty);
    await store.saveSearchHistory(const ['a', 'b']);
    expect(await store.searchHistory(), const ['a', 'b']);
  });
}
