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

    test('并发 load 只读取一轮', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      final expected = SettingsCatalog.descriptors.where((row) => row.persists).length;

      final first = controller.load();
      final second = controller.load();
      await Future.wait(<Future<void>>[first, second]);

      expect(store.reads, expected);
      expect(controller.loaded, isTrue);
      expect(controller.loading, isFalse);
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
      expect(controller.status, contains('部分设置读取失败'));
    });
  });

  group('即时生效与持久化', () {
    test('setValue 先应用效果再写入偏好', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      String? storedDuringApply;
      effects.onApply = (entry) {
        if (entry == 'theme:system') {
          storedDuringApply = store.values['theme'];
        }
      };

      await controller.setValue('theme', 'system');
      expect(storedDuringApply, isNull);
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

      await controller.setValue('theme', 'dark');
      expect(store.values['theme'], 'dark');

      await controller.setValue('theme', 'neon');
      expect(controller.valueOf('theme'), 'light');
      expect(store.values['theme'], 'light');
    });

    test('与当前值相同的设置不再应用或写盘', () async {
      final store = MockPreferenceStore(<String, String>{'theme': 'light'});
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      final writesBefore = store.writes;

      await controller.setValue('theme', 'light');

      expect(store.writes, writesBefore);
      expect(effects.applied, isEmpty);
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

    test('替代音源写入 Qt 偏好键 alternate-source', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();

      await controller.setValue('alternative', settingOn);

      expect(store.values[alternateSourcePreferenceKey], 'on');
      expect(store.values.containsKey('alternative'), isFalse);
      expect(effects.applied.last, 'alternative:on');
    });

    test('宿主效果异常时仍完成持久化并提示', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      effects.applyError = StateError('engine');

      await controller.setValue('theme', 'dark');

      expect(controller.status, SettingsController.effectFailureStatus);
      expect(store.values['theme'], 'dark');
    });

    test('同一偏好连续写入按顺序落盘', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      store.writeDelay = const Duration(milliseconds: 5);
      await controller.load();

      final first = controller.setValue('theme', 'dark');
      final second = controller.setValue('theme', 'system');
      await Future.wait(<Future<void>>[first, second]);

      expect(controller.valueOf('theme'), 'system');
      expect(store.values['theme'], 'system');
    });

    test('减少动效时唱片偏好保持开启但不下发旋转', () async {
      final store = MockPreferenceStore(<String, String>{
        'motion': 'reduced',
        'disc-rotation': 'on',
      });
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();

      expect(controller.isOn('disc-rotation'), isTrue);

      await controller.setValue('motion', 'full');
      expect(effects.applied.last, 'disc:on');

      await controller.setValue('motion', 'reduced');
      expect(effects.applied.last, 'disc:off');
      expect(controller.isOn('disc-rotation'), isTrue);
      expect(store.values['disc-rotation'], 'on');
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
      final store = MockPreferenceStore(<String, String>{'theme': 'dark'});
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();

      await controller.clearCache();

      expect(effects.cacheClears, 1);
      expect(controller.cacheMessage, '已清除');
      expect(controller.status, '缓存已清除');
      expect(controller.clearingCache, isFalse);
      expect(store.values['theme'], 'dark');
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

    test('再次清除失败时移除上次成功消息', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();

      await controller.clearCache();
      expect(controller.cacheMessage, '已清除');

      effects.cacheError = StateError('io');
      await controller.clearCache();

      expect(controller.cacheMessage, '');
      expect(controller.status, '清除缓存失败');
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

    test('写入失败时报告部分未能保存', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      store.writeError = StateError('disk full');

      await controller.restoreDefaults();

      expect(controller.status, SettingsController.restoreFailureStatus);
      expect(controller.valueOf('archive-mask'), '50');
    });

    test('重复点击恢复默认时只执行一轮', () async {
      final store = MockPreferenceStore(<String, String>{
        'theme': 'dark',
        'archive-mask-strength': '90',
      });
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      final writesBefore = store.writes;

      final first = controller.restoreDefaults();
      final second = controller.restoreDefaults();
      await Future.wait(<Future<void>>[first, second]);

      final expected = SettingsCatalog.restorableDescriptors(controller.provider).length;
      expect(store.writes - writesBefore, expected);
      expect(controller.restoring, isFalse);
      expect(controller.status, '已恢复默认设置');
    });

    test('效果异常时恢复默认提示通用失败', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      effects.applyError = StateError('engine');

      await controller.restoreDefaults();

      expect(controller.status, SettingsController.effectFailureStatus);
      expect(store.values['theme'], 'light');
    });

    test('效果与写入同时失败时报告组合状态', () async {
      final store = MockPreferenceStore();
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      effects.applyError = StateError('engine');
      store.writeError = StateError('disk full');

      await controller.restoreDefaults();

      expect(controller.status, SettingsController.restoreEffectFailureStatus);
      expect(controller.restoring, isFalse);
      expect(controller.valueOf('theme'), 'light');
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
      expect(controller.providerNote, '各平台账号独立保存');
    });

    test('账号与当前平台不一致时不串台', () async {
      final account = Account(
        provider: MusicProvider.qq,
        uid: '7',
        nickname: '听众',
        authenticated: true,
      );
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: MockSettingsEffects(),
        provider: MusicProvider.siren,
        account: account,
      );
      await controller.load();

      expect(controller.account, isNull);
      expect(controller.signedIn, isFalse);
    });

    test('切换平台时没有新账号会清空旧账号', () async {
      final account = Account(
        provider: MusicProvider.qq,
        uid: '7',
        nickname: '听众',
        authenticated: true,
      );
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: MockSettingsEffects(),
        provider: MusicProvider.qq,
        account: account,
      );
      await controller.load();

      await controller.updateProvider(MusicProvider.siren);

      expect(controller.account, isNull);
      expect(controller.signedIn, isFalse);
    });

    test('切换平台时替换为匹配平台的新账号', () async {
      final oldAccount = Account(
        provider: MusicProvider.netease,
        uid: '1',
        nickname: '旧账号',
        authenticated: true,
      );
      final newAccount = Account(
        provider: MusicProvider.qq,
        uid: '7',
        nickname: '听众',
        authenticated: true,
      );
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: MockSettingsEffects(),
        provider: MusicProvider.netease,
        account: oldAccount,
      );
      await controller.load();

      await controller.updateProvider(MusicProvider.qq, account: newAccount);

      expect(controller.account, newAccount);
      expect(controller.signedIn, isTrue);
    });

    test('同一平台传入不匹配账号时忽略', () async {
      final current = Account(
        provider: MusicProvider.qq,
        uid: '7',
        nickname: '听众',
        authenticated: true,
      );
      final other = Account(
        provider: MusicProvider.netease,
        uid: '1',
        nickname: '网易云用户',
        authenticated: true,
      );
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: MockSettingsEffects(),
        provider: MusicProvider.qq,
        account: current,
      );
      await controller.load();

      await controller.updateProvider(MusicProvider.qq, account: other);

      expect(controller.account, current);
    });

    test('切换平台后归一化音质、应用并落盘', () async {
      final store = MockPreferenceStore(<String, String>{'quality': 'best'});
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
      expect(controller.valueOf('quality'), 'best');

      await controller.updateProvider(MusicProvider.siren);

      expect(controller.provider, MusicProvider.siren);
      expect(controller.account, isNull);
      expect(controller.valueOf('quality'), 'lossless');
      expect(effects.applied, contains('quality:lossless'));
      expect(store.values['quality'], 'lossless');
      expect(controller.rowsOf(SettingsSectionId.preferences).any((row) => row.id == 'alternative'), isFalse);
    });

    test('切到无音质候选的本地来源时保留原值', () async {
      final store = MockPreferenceStore(<String, String>{'quality': 'best'});
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(store: store, effects: effects);
      await controller.load();
      expect(controller.valueOf('quality'), 'best');

      await controller.updateProvider(MusicProvider.local);

      expect(controller.provider, MusicProvider.local);
      expect(controller.valueOf('quality'), 'best');
      expect(store.values['quality'], 'best');
      expect(effects.applied.any((entry) => entry.startsWith('quality:')), isFalse);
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

    test('退出成功后清空账号并回到未登录', () async {
      final effects = MockSettingsEffects();
      final account = Account(
        provider: MusicProvider.qq,
        uid: '7',
        nickname: '听众',
        authenticated: true,
      );
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: effects,
        provider: MusicProvider.qq,
        account: account,
      );
      await controller.load();

      await controller.logout();

      expect(effects.logouts, 1);
      expect(controller.account, isNull);
      expect(controller.signedIn, isFalse);
      expect(controller.accountLabel, '未登录');
    });

    test('动作效果异常时给出通用提示', () async {
      final effects = MockSettingsEffects();
      final controller = buildSettingsController(
        store: MockPreferenceStore(),
        effects: effects,
      );
      await controller.load();
      effects.actionError = StateError('bridge');

      await controller.switchProvider();

      expect(controller.status, SettingsController.effectFailureStatus);
      expect(effects.switches, 0);
    });
  });
}
