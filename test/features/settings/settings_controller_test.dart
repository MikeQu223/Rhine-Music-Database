import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/settings/settings_catalog.dart';
import 'package:rhine_music_database/features/settings/settings_controller.dart';
import 'package:rhine_music_database/features/settings/settings_models.dart';

import 'settings_test_support.dart';

void main() {
  group('读取偏好', () {
    test('load 归一化存量值且不触发效果', () async {
      final store = MockPreferenceStore(<String, String>{
        'theme': 'dark',
        'archive-mask-strength': '80',
        'single-play-mode': 'queue',
        'disc-rotation': 'on',
      });
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(
        store: store,
        effects: effects,
        provider: MusicProvider.qq,
      );

      await controller.load();

      expect(controller.loaded, isTrue);
      expect(controller.loading, isFalse);
      expect(controller.valueOf('theme'), 'dark');
      expect(controller.labelOf('theme'), '暗色');
      expect(controller.intValueOf('archive-mask'), 80);
      expect(controller.labelOf('archive-mask'), '80%');
      expect(controller.valueOf('single-play-mode'), 'replace');
      expect(controller.valueOf('quality'), 'exhigh');
      expect(controller.isOn('disc-rotation'), isTrue);
      expect(effects.applied, isEmpty);
      expect(store.reads, greaterThanOrEqualTo(9));
    });

    test('偏好读取失败时回落到默认值', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      store.readError = StateError('io');
      await controller.load();
      expect(controller.valueOf('theme'), 'light');
      expect(controller.valueOf('archive-mask'), '50');
      expect(controller.valueOf('quality'), 'exhigh');
    });
  });

  group('即时生效与持久化', () {
    test('setValue 先应用效果再写入偏好', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();

      await controller.setValue('theme', 'system');
      expect(effects.applied.last, 'theme:system');
      expect(store.values['theme'], 'system');

      await controller.setValue('quality', 'lossless');
      expect(effects.applied.last, 'quality:lossless');

      await controller.setStepper('archive-mask', 70);
      expect(controller.labelOf('archive-mask'), '70%');
      expect(effects.applied.last, 'mask:70');
      expect(store.values['archive-mask-strength'], '70');

      await controller.setValue('disc-rotation', settingOn);
      expect(effects.applied.last, 'disc:on');
      expect(store.values['disc-rotation'], 'on');
    });

    test('非法值在写入前归一化', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();

      await controller.setValue('theme', 'neon');
      expect(controller.valueOf('theme'), 'light');
      expect(store.values['theme'], 'light');
    });

    test('写入失败时保留界面值并提示', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      store.writeError = StateError('disk full');

      await controller.setValue('theme', 'dark');

      expect(controller.valueOf('theme'), 'dark');
      expect(controller.status, SettingsController.saveFailureStatus);
    });

    test('没有偏好键的动作不写存储', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      final writesBefore = store.writes;

      await controller.replayStartup();

      expect(effects.replays, 1);
      expect(store.writes, writesBefore);
    });
  });

  group('清除缓存', () {
    test('成功时移除缓存并提示结果', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();

      await controller.clearCache();

      expect(effects.cacheClears, 1);
      expect(controller.cacheMessage, '已清除');
      expect(controller.status, '缓存已清除');
      expect(controller.clearingCache, isFalse);
      expect(store.values.containsKey('theme'), isFalse);
    });

    test('失败时提示失败且不清空缓存标记', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      effects.cacheError = StateError('io');

      await controller.clearCache();

      expect(controller.cacheMessage, '');
      expect(controller.status, '清除缓存失败');
      expect(controller.clearingCache, isFalse);
    });
  });

  group('恢复默认', () {
    test('只重置终端偏好并保留平台与账号', () async {
      final store = MockPreferenceStore(<String, String>{
        'theme': 'dark',
        'archive-mask-strength': '90',
        'disc-rotation': 'on',
        'quality': 'best',
        'startup-animation': 'on',
      });
      final effects = MockSettingsEffects();
      final account = Account(
        provider: MusicProvider.qq,
        uid: '7',
        nickname: '听众',
        authenticated: true,
      );
      final controller = buildSettingsController(
        store: store,
        effects: effects,
        provider: MusicProvider.qq,
        account: account,
      );
      await controller.load();
      effects.applied.clear();

      await controller.restoreDefaults();

      expect(controller.valueOf('theme'), 'light');
      expect(controller.valueOf('archive-mask'), '50');
      expect(controller.valueOf('disc-rotation'), 'off');
      expect(controller.valueOf('quality'), 'exhigh');
      expect(controller.valueOf('startup-animation'), 'off');
      expect(controller.status, '已恢复默认设置');
      expect(controller.provider, MusicProvider.qq);
      expect(controller.account, account);
      expect(store.values['theme'], 'light');
      expect(store.values['disc-rotation'], 'off');
      expect(effects.applied, contains('theme:light'));
      expect(effects.applied, contains('disc:off'));
      expect(effects.applied, contains('startup:off'));
    });

    test('不重置非持久化动作与桌面设置', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();

      await controller.restoreDefaults();

      expect(controller.status, '已恢复默认设置');
      expect(store.values.containsKey('replay'), isFalse);
      for (final descriptor in SettingsCatalog.restorableDescriptors(controller.provider)) {
        expect(descriptor.kind, isNot(SettingKind.action));
      }
    });
  });

  group('平台卡片', () {
    test('塞壬不显示账号动作', () async {
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: MockSettingsEffects(),
        provider: MusicProvider.siren,
      );
      await controller.load();

      expect(controller.accountLabel, '塞壬唱片');
      expect(controller.canToggleAccount, isFalse);
      expect(controller.providerNote, '官网曲库 / 无需登录');
      expect(controller.providerTitle, 'SIREN · 塞壬唱片');
    });

    test('登录后显示昵称与退出动作', () async {
      final account = Account(
        provider: MusicProvider.qq,
        uid: '7',
        nickname: '听众',
        authenticated: true,
      );
      final controller = buildSettingsController(
        store: MockPreferenceStore(<String, String>{'quality': 'best'}),
        effects: MockSettingsEffects(),
        provider: MusicProvider.qq,
        account: account,
      );
      await controller.load();

      expect(controller.accountLabel, '听众');
      expect(controller.signedIn, isTrue);
      expect(controller.canToggleAccount, isTrue);
      expect(controller.providerNote, '会员状态未知');
      expect(controller.valueOf('quality'), 'best');
    });

    test('未登录显示未登录', () async {
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: MockSettingsEffects(),
        provider: MusicProvider.qq,
      );
      await controller.load();
      expect(controller.accountLabel, '未登录');
      expect(controller.signedIn, isFalse);
    });

    test('切换平台后按新 provider 归一化音质', () async {
      final store = MockPreferenceStore(<String, String>{'quality': 'best'});
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(
        store: store,
        effects: effects,
        provider: MusicProvider.qq,
      );
      await controller.load();
      expect(controller.valueOf('quality'), 'best');

      controller.updateProvider(MusicProvider.siren);

      expect(controller.provider, MusicProvider.siren);
      expect(controller.valueOf('quality'), 'lossless');
      expect(controller.rowsOf(SettingsSectionId.preferences).any((row) => row.id == 'alternative'), isFalse);
    });
  });

  group('动作透传', () {
    test('切换平台、登录与退出透传给效果端口', () async {
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: effects,
      );
      await controller.load();

      await controller.switchProvider();
      await controller.login();
      await controller.logout();

      expect(effects.switches, 1);
      expect(effects.logins, 1);
      expect(effects.logouts, 1);
    });
  });
}
