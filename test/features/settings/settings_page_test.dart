import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/settings/settings_controller.dart';
import 'package:rhine_music_database/features/settings/widgets/settings_page.dart';

import 'settings_test_support.dart';

Future<void> _pumpSettings(WidgetTester tester, SettingsController controller) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: SettingsPage(controller: controller)));
  await tester.pumpAndSettle();
}

Future<void> _tapKey(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('渲染全部区块并隐藏桌面专有入口', (tester) async {
    final controller = buildSettingsController(
      store: MockPreferenceStore(),
      effects: MockSettingsEffects(),
    );
    await _pumpSettings(tester, controller);

    for (final title in <String>[
      '音乐平台',
      '终端偏好',
      '性能与诊断',
      '存储与缓存',
      '软件更新',
      '项目与开源参考',
      '配置管理',
    ]) {
      expect(find.text(title), findsOneWidget, reason: title);
    }
    expect(find.text('官方窗口'), findsNothing);
    expect(find.text('桌面歌词'), findsNothing);
    expect(find.text('性能面板'), findsNothing);
    expect(find.text('窗口控制'), findsNothing);
    expect(find.text('恢复默认设置'), findsOneWidget);
  });

  testWidgets('替换控制器后重新读取且不永久加载', (tester) async {
    final first = buildSettingsController(
      store: MockPreferenceStore(<String, String>{'theme': 'dark'}),
      effects: MockSettingsEffects(),
    );
    await _pumpSettings(tester, first);
    expect(find.text('COLOR THEME · 暗色'), findsOneWidget);

    final second = buildSettingsController(
      store: MockPreferenceStore(<String, String>{'theme': 'system'}),
      effects: MockSettingsEffects(),
    );
    await tester.pumpWidget(MaterialApp(home: SettingsPage(controller: second)));
    await tester.pumpAndSettle();

    expect(second.loaded, isTrue);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('COLOR THEME · 跟随系统'), findsOneWidget);
  });

  testWidgets('选择主题后立即应用并写入偏好', (tester) async {
    final store = MockPreferenceStore();
    final effects = MockSettingsEffects();
    final controller = buildSettingsController(store: store, effects: effects);
    await _pumpSettings(tester, controller);

    await _tapKey(tester, const Key('settings-theme'));
    expect(find.byKey(const Key('settings-choice-theme-dark')), findsOneWidget);
    await _tapKey(tester, const Key('settings-choice-theme-dark'));

    expect(effects.applied, contains('theme:dark'));
    expect(store.values['theme'], 'dark');
    expect(find.text('COLOR THEME · 暗色'), findsOneWidget);
  });

  testWidgets('切换动态效果与单曲播放模式', (tester) async {
    final effects = MockSettingsEffects();
    final store = MockPreferenceStore();
    final controller = buildSettingsController(store: store, effects: effects);
    await _pumpSettings(tester, controller);

    await _tapKey(tester, const Key('settings-motion'));
    await _tapKey(tester, const Key('settings-choice-motion-reduced'));
    expect(effects.applied, contains('motion:reduced'));

    await _tapKey(tester, const Key('settings-single-play-mode'));
    await _tapKey(tester, const Key('settings-choice-single-play-mode-append'));
    expect(effects.applied, contains('single:append'));
    expect(store.values['single-play-mode'], 'append');
  });

  testWidgets('唱片旋转开启前必须确认', (tester) async {
    final effects = MockSettingsEffects();
    final store = MockPreferenceStore();
    final controller = buildSettingsController(store: store, effects: effects);
    await _pumpSettings(tester, controller);

    await _tapKey(tester, const Key('settings-disc-rotation'));
    expect(find.text('开启前请确认资源与功耗风险'), findsOneWidget);
    expect(find.textContaining('唱片旋转需要持续刷新画面'), findsOneWidget);
    expect(find.textContaining('CPU / GPU 占用、耗电和发热'), findsOneWidget);
    expect(find.textContaining('资源库、暂停和后台均不旋转'), findsOneWidget);
    expect(find.textContaining('减少动态效果开启时也不会旋转'), findsOneWidget);

    await tester.tap(find.text('保持关闭'));
    await tester.pumpAndSettle();
    expect(controller.isOn('disc-rotation'), isFalse);
    expect(effects.applied, isNot(contains('disc:on')));

    await _tapKey(tester, const Key('settings-disc-rotation'));
    await _tapKey(tester, const Key('settings-disc-rotation-confirm'));
    expect(controller.isOn('disc-rotation'), isTrue);
    expect(effects.applied, contains('disc:on'));
    expect(store.values['disc-rotation'], 'on');
  });

  testWidgets('右侧遮罩滑杆即时生效', (tester) async {
    final effects = MockSettingsEffects();
    final store = MockPreferenceStore();
    final controller = buildSettingsController(
      store: store,
      effects: effects,
    );
    await _pumpSettings(tester, controller);

    expect(find.text('RIGHT MASK · 50%'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    await tester.drag(find.byType(Slider), const Offset(300, 0));
    await tester.pumpAndSettle();

    final value = controller.intValueOf('archive-mask');
    expect(value, greaterThan(50));
    expect(effects.applied, contains('mask:' + value.toString()));
    expect(store.values['archive-mask-strength'], value.toString());
  });

  testWidgets('清除缓存显示结果并保留偏好', (tester) async {
    final effects = MockSettingsEffects();
    final store = MockPreferenceStore(<String, String>{'theme': 'dark'});
    final controller = buildSettingsController(store: store, effects: effects);
    await _pumpSettings(tester, controller);

    await _tapKey(tester, const Key('settings-clear-cache'));

    expect(effects.cacheClears, 1);
    expect(find.text('已清除'), findsOneWidget);
    expect(find.text('缓存已清除'), findsOneWidget);
    expect(store.values['theme'], 'dark');
  });

  testWidgets('恢复默认只重置终端偏好', (tester) async {
    final store = MockPreferenceStore(<String, String>{
      'theme': 'dark',
      'archive-mask-strength': '90',
    });
    final effects = MockSettingsEffects();
    final controller = buildSettingsController(store: store, effects: effects);
    await _pumpSettings(tester, controller);
    expect(controller.valueOf('theme'), 'dark');

    await _tapKey(tester, const Key('settings-restore-defaults'));

    expect(controller.valueOf('theme'), 'light');
    expect(controller.valueOf('archive-mask'), '50');
    expect(find.byKey(const Key('settings-status')), findsOneWidget);
    expect(find.text('已恢复默认设置'), findsOneWidget);
    expect(find.text('仅重置终端偏好，平台、账号与更新状态保持不变。'), findsOneWidget);

    await _tapKey(tester, const Key('settings-status-dismiss'));
    expect(find.byKey(const Key('settings-status')), findsNothing);
  });

  testWidgets('恢复默认期间禁用按钮', (tester) async {
    final store = MockPreferenceStore(<String, String>{'theme': 'dark'});
    final controller = buildSettingsController(
      store: store,
      effects: MockSettingsEffects(),
    );
    await _pumpSettings(tester, controller);
    store.writeDelay = const Duration(milliseconds: 10);

    await tester.tap(find.byKey(const Key('settings-restore-defaults')));
    await tester.pump();

    expect(find.text('恢复中…'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('settings-restore-defaults')),
    );
    expect(button.onPressed, isNull);

    await tester.pumpAndSettle();
    expect(find.text('恢复默认设置'), findsOneWidget);
    expect(controller.restoring, isFalse);
  });

  testWidgets('减少动效时唱片偏好开启但不下发旋转', (tester) async {
    final effects = MockSettingsEffects();
    final store = MockPreferenceStore();
    final controller = buildSettingsController(store: store, effects: effects);
    await _pumpSettings(tester, controller);

    await _tapKey(tester, const Key('settings-motion'));
    await _tapKey(tester, const Key('settings-choice-motion-reduced'));
    await _tapKey(tester, const Key('settings-disc-rotation'));
    await _tapKey(tester, const Key('settings-disc-rotation-confirm'));

    expect(controller.isOn('disc-rotation'), isTrue);
    expect(effects.applied.last, 'disc:off');
    expect(store.values['disc-rotation'], 'on');
  });

  testWidgets('软件更新只显示一行版本与独立提交标题', (tester) async {
    final controller = buildSettingsController(
      store: MockPreferenceStore(),
      effects: MockSettingsEffects(),
    );
    await _pumpSettings(tester, controller);

    expect(find.text('0.1.0 · 开发版'), findsOneWidget);
    expect(
      find.text('build: 初始化 Flutter 项目结构并配置 Android 平台'),
      findsOneWidget,
    );
  });

  testWidgets('平台卡片透传切换与退出动作', (tester) async {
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
    await _pumpSettings(tester, controller);

    expect(find.text('QQ · QQ 音乐'), findsOneWidget);
    expect(find.text('听众'), findsOneWidget);
    await _tapKey(tester, const Key('settings-account-action'));
    expect(effects.logouts, 1);

    await _tapKey(tester, const Key('settings-provider-switch'));
    expect(effects.switches, 1);
  });

  testWidgets('塞壬不渲染账号动作按钮', (tester) async {
    final controller = buildSettingsController(
      store: MockPreferenceStore(),
      effects: MockSettingsEffects(),
      provider: MusicProvider.siren,
    );
    await _pumpSettings(tester, controller);

    expect(find.text('塞壬唱片'), findsOneWidget);
    expect(find.text('官网曲库 / 无需登录'), findsOneWidget);
    expect(find.byKey(const Key('settings-account-action')), findsNothing);
  });

  testWidgets('手动重播初始化动画', (tester) async {
    final effects = MockSettingsEffects();
    final controller = buildSettingsController(
      store: MockPreferenceStore(),
      effects: effects,
    );
    await _pumpSettings(tester, controller);

    await _tapKey(tester, const Key('settings-replay'));

    expect(effects.replays, 1);
    expect(find.text('Reinitialize'), findsOneWidget);
  });
}
