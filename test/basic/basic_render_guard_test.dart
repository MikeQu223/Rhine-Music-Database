// 图形后端 / 抗锯齿的启动护栏（`lib/basic/basic_render_guard.dart`）。
//
// 被测的是「跨进程标记 → 下次启动静默回退」这条唯一能兜住「TAA 起不来」的链路：
// 偏好本身是下一次进程启动才被 Qt 读到的（Qt/src/main.cpp 的 applyAntialiasingSetting
// 只在 RHINE_AA_MODE 为空时读 panel/aa-mode），Dart 侧没有同步反馈，所以只能用
// `render/launch-pending` 与 `render/last-clean` 两个非 `panel/` 前缀的键反推。
//
// 关键不变量：
//   * 用户刚选中的值（origin=select）第一次启动只开始计数，不立刻回退；
//   * 某一轮启动自己记的标记（origin=boot）没等到 clean ⇒ 下一轮才回退；
//   * 首帧清了标记 / clean 覆盖了标记 / 偏好已被改过 ⇒ 都不回退；
//   * 同一套设置连续失败到 maxAttempts ⇒ 落默认 + 闩锁，不再回退；
//   * 回退只写偏好，不写任何用户可见反馈。
//
// 这些断言只跑内存里的 shared_preferences 替身（SharedPreferences.setMockInitialValues）
// 与内存版偏好端口，不碰真机、不读真实文件。

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_render_guard.dart';
import 'package:rhine_music_database/basic/basic_settings_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 可控时钟：判定窗口要能被推进，不能依赖真实时间。
  DateTime at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

  const int t0 = 0x1D000000000;

  BasicSettingsStore storeOf(MemoryBasicSettingsPort port) => BasicSettingsStore(port: port);

  /// 直接在替身里放一个「上一轮留下」的启动标记（origin=boot）。
  Future<void> seedPending({
    required SharedPreferences prefs,
    required String aa,
    required String backend,
    required int atMs,
    int attempts = 0,
  }) async {
    await prefs.setString(
      BasicRenderGuard.pendingKey,
      '{"backend":"$backend","aa":"$aa","at":$atMs,"attempts":$attempts}',
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('同值的标记连续失败两次后落默认并闩锁，之后不再强制回退', () async {
    final MemoryBasicSettingsPort port = MemoryBasicSettingsPort(
      values: <String, String>{
        'panel/aa-mode': 'taa',
        'panel/graphics-backend': 'vulkan',
      },
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();

    // 第一轮：没有标记 ⇒ 不回退；带 taa/vulkan 启动，本轮回写 origin=boot 的标记。
    final BasicRenderGuard first = BasicRenderGuard(store: storeOf(port), now: () => at(t0));
    final BasicRenderGuardOutcome boot1 = await first.resolveFallbackOnStartup();
    expect(boot1.degraded, isEmpty);
    expect(boot1.hardReset, isFalse);
    expect(port.values['panel/aa-mode'], 'taa');
    final String pending1 = prefs.getString(BasicRenderGuard.pendingKey) ?? '';
    expect(pending1.contains('"aa":"taa"'), isTrue);
    expect(pending1.contains('"backend":"vulkan"'), isTrue);
    expect(pending1.contains('"attempts":0'), isTrue);
    expect(pending1.contains('"origin":"boot"'), isTrue);

    // 第二轮：标记没等到 clean ⇒ 上一轮没走完 ⇒ 失败计 1，回退一次。
    final BasicRenderGuard second = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 1000));
    final BasicRenderGuardOutcome boot2 = await second.resolveFallbackOnStartup();
    expect(boot2.degraded, containsAll(<String>['aa-mode', 'graphics-backend']));
    expect(boot2.hardReset, isFalse);
    expect(boot2.attempts, 1);
    expect(port.values['panel/aa-mode'], 'off');
    expect(port.values['panel/graphics-backend'], 'opengl'); // 优先 Vulkan 失败 → 另一优先项
    // 回退后本轮按新值（off/opengl）重新记账，失败计数带过来。
    expect((prefs.getString(BasicRenderGuard.pendingKey) ?? '').contains('"attempts":1'), isTrue);

    // 第三轮：仍是同值且没跑起来 ⇒ 到上限 ⇒ 硬复位 + 闩锁。
    final BasicRenderGuard third = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 2000));
    final BasicRenderGuardOutcome boot3 = await third.resolveFallbackOnStartup();
    expect(boot3.hardReset, isTrue);
    expect(boot3.attempts, BasicRenderGuard.maxAttempts);
    expect(port.values['panel/aa-mode'], 'off');
    expect(port.values['panel/graphics-backend'], '');
    expect(await prefs.getBool(BasicRenderGuard.disabledKey), isTrue);
    expect(prefs.getString(BasicRenderGuard.pendingKey), isNull);

    // 闩锁之后的第四轮：不再强制回退，也不留新标记。
    final BasicRenderGuard fourth = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 3000));
    final BasicRenderGuardOutcome boot4 = await fourth.resolveFallbackOnStartup();
    expect(boot4.latched, isTrue);
    expect(boot4.degraded, isEmpty);
    expect(port.values['panel/graphics-backend'], '');
    expect(prefs.getString(BasicRenderGuard.pendingKey), isNull);
  });

  test('首帧成功后落 clean，下次启动不再回退', () async {
    final MemoryBasicSettingsPort port = MemoryBasicSettingsPort(
      values: <String, String>{'panel/aa-mode': 'taa'},
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final BasicRenderGuard guard = BasicRenderGuard(store: storeOf(port), now: () => at(t0));

    // 用户这次选了 taa：宿主写标记。
    await guard.markLaunchPending(graphicsBackend: '', aaMode: 'taa');
    expect(prefs.getString(BasicRenderGuard.pendingKey), isNotNull);

    // 首帧出来：落 clean + 清标记，证明这套设置这一轮跑得起来。
    await guard.commitLaunchClean();
    expect(await guard.lastCleanMs(), t0);
    expect(prefs.getString(BasicRenderGuard.pendingKey), isNull);

    // 下一次启动：clean 覆盖了标记 ⇒ 不回退，aa-mode 仍是用户选的 taa。
    final BasicRenderGuard next = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 5000));
    final BasicRenderGuardOutcome boot = await next.resolveFallbackOnStartup();
    expect(boot.degraded, isEmpty);
    expect(port.values['panel/aa-mode'], 'taa');
    // 本轮仍带 taa ⇒ 为新的一轮记账。
    expect(prefs.getString(BasicRenderGuard.pendingKey), contains('"aa":"taa"'));
  });

  test('aa-mode 换成 taa 会写标记，成功启动会落 clean 不再回退', () async {
    final MemoryBasicSettingsPort port = MemoryBasicSettingsPort();
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final BasicRenderGuard guard = BasicRenderGuard(store: storeOf(port), now: () => at(t0));

    // 默认值不记账：没有「起不来」的风险需要保护。
    await guard.markLaunchPending(graphicsBackend: '', aaMode: 'off');
    expect(prefs.getString(BasicRenderGuard.pendingKey), isNull);

    // 选 taa：写标记，值就是下次启动 Qt 会读到的那一份。
    await guard.markLaunchPending(graphicsBackend: '', aaMode: 'taa');
    final String pending = prefs.getString(BasicRenderGuard.pendingKey) ?? '';
    expect(pending.contains('"aa":"taa"'), isTrue);
    expect(pending.contains('"at":$t0'), isTrue);

    // 成功启动 ⇒ clean 落盘，用户的选择保留。
    await guard.commitLaunchClean();
    expect(await guard.lastCleanMs(), t0);

    // 下一轮带着同一份 taa 启动：clean 覆盖标记 ⇒ 不回退。
    final BasicRenderGuard next = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 1000));
    final BasicRenderGuardOutcome boot = await next.resolveFallbackOnStartup();
    expect(boot.degraded, isEmpty);
    expect(boot.hardReset, isFalse);
  });

  test('用户新选中的值第一次启动只开始计数，不立刻回退', () async {
    final MemoryBasicSettingsPort port = MemoryBasicSettingsPort(
      values: <String, String>{'panel/aa-mode': 'taa'},
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    // 上一轮刚在设置页选中 taa（origin=select）：这一轮才是它第一次真正生效。
    await prefs.setString(
      BasicRenderGuard.pendingKey,
      '{"backend":"","aa":"taa","at":$t0,"attempts":0,"origin":"select"}',
    );

    final BasicRenderGuard guard = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 500));
    final BasicRenderGuardOutcome boot = await guard.resolveFallbackOnStartup();
    expect(boot.degraded, isEmpty);
    expect(port.values['panel/aa-mode'], 'taa');
    // 消费成「本轮记账」：下一轮若还没 clean 才回退。
    final String pending = prefs.getString(BasicRenderGuard.pendingKey) ?? '';
    expect(pending.contains('"origin":"boot"'), isTrue);
    expect(pending.contains('"attempts":0'), isTrue);
  });

  test('残留标记超出判定窗口视为「那次其实跑起来了」，只丢弃不回退', () async {
    final MemoryBasicSettingsPort port = MemoryBasicSettingsPort(
      values: <String, String>{'panel/aa-mode': 'taa'},
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await seedPending(prefs: prefs, aa: 'taa', backend: '', atMs: t0);

    final BasicRenderGuard stale = BasicRenderGuard(
      store: storeOf(port),
      now: () => at(t0 + BasicRenderGuard.confirmationWindow.inMilliseconds + 1),
    );
    final BasicRenderGuardOutcome boot = await stale.resolveFallbackOnStartup();
    expect(boot.degraded, isEmpty);
    expect(port.values['panel/aa-mode'], 'taa');
    // 旧标记被丢弃，但本轮仍带 taa ⇒ 重新记账。
    expect(prefs.getString(BasicRenderGuard.pendingKey), contains('"aa":"taa"'));
  });

  test('已被 clear（clean 晚于 pending）的标记不回退', () async {
    final MemoryBasicSettingsPort port = MemoryBasicSettingsPort(
      values: <String, String>{'panel/aa-mode': 'taa'},
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await seedPending(prefs: prefs, aa: 'taa', backend: '', atMs: t0);
    await prefs.setInt(BasicRenderGuard.cleanKey, t0 + 10);

    final BasicRenderGuard next = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 100));
    final BasicRenderGuardOutcome boot = await next.resolveFallbackOnStartup();
    expect(boot.degraded, isEmpty);
    expect(port.values['panel/aa-mode'], 'taa');
  });

  test('偏好已经与标记不一致（用户改过）时不回退', () async {
    final MemoryBasicSettingsPort port = MemoryBasicSettingsPort(
      values: <String, String>{'panel/aa-mode': 'fxaa'},
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await seedPending(prefs: prefs, aa: 'taa', backend: '', atMs: t0);

    final BasicRenderGuard next = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 100));
    final BasicRenderGuardOutcome boot = await next.resolveFallbackOnStartup();
    expect(boot.degraded, isEmpty);
    expect(port.values['panel/aa-mode'], 'fxaa');
  });

  test('回退只写偏好，不产生任何用户可见反馈', () async {
    final MemoryBasicSettingsPort port = MemoryBasicSettingsPort(
      values: <String, String>{'panel/aa-mode': 'taa'},
    );
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await seedPending(prefs: prefs, aa: 'taa', backend: '', atMs: t0);

    final BasicRenderGuard guard = BasicRenderGuard(store: storeOf(port), now: () => at(t0 + 100));
    final BasicRenderGuardOutcome boot = await guard.resolveFallbackOnStartup();
    expect(boot.changed, isTrue);
    expect(port.values['panel/aa-mode'], 'off');
    // 护栏自己只碰 render/ 命名空间：没有任何 notice/toast/message 之类的可见反馈键。
    expect(prefs.getKeys().where((String k) => !k.startsWith('render/')), isEmpty);
  });
}
