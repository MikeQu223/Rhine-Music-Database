// 设置面板「展开态」的回归：判定点在 BasicSettingsRuntime.apply()。
//
// 对应 Qt 真值 NativeHudController.cpp:1639（同键再点折叠、换键切换）、
// :1652（fsr-quality）与 :1683（aa-mode）写入成功后的 expandedPreference.clear()。
// 竖屏（basic_settings_portrait.dart）与横屏（basic_settings_window.dart）都只发
// `expand:<id>` / `<actionPrefix><value>` 命中串，再经 BasicApp._onSettingsAction
// 汇入同一个 apply()，因此这里守住运行时即守住两条路径。

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_settings_runtime.dart';
import 'package:rhine_music_database/basic/basic_settings_store.dart';
import 'package:rhine_music_database/hud/modals/settings_modal.dart';

/// Android 环境：theme / archive-mask / aa-mode 三行都可见且可用，
/// 音质用单档 provider，避免把无关的 unchanged 拒绝掺进来。
SettingsPreferenceContext _context() => const SettingsPreferenceContext(
      capabilities: PlatformCapabilities.android(),
      operatingSystem: SettingsOperatingSystem.android,
      providerId: 'siren',
      musicEnabled: true,
      providerIsLocal: false,
    );

Future<BasicSettingsRuntime> _load(MemoryBasicSettingsPort port) async {
  final BasicSettingsRuntime runtime =
      BasicSettingsRuntime(store: BasicSettingsStore(port: port));
  await runtime.load();
  return runtime;
}

void main() {
  group('展开态：同键折叠 / 换键切换', () {
    test('点开一行后 expandedId 是该行', () async {
      final BasicSettingsRuntime runtime = await _load(MemoryBasicSettingsPort());
      await runtime.apply('expand:theme', context: _context());
      expect(runtime.expandedId, 'theme');
    });

    test('再点同一行折叠（expandedId 置空）', () async {
      final BasicSettingsRuntime runtime = await _load(MemoryBasicSettingsPort());
      await runtime.apply('expand:theme', context: _context());
      await runtime.apply('expand:theme', context: _context());
      expect(runtime.expandedId, '');
    });

    test('点另一行切换成那一行（始终最多一行展开）', () async {
      final BasicSettingsRuntime runtime = await _load(MemoryBasicSettingsPort());
      await runtime.apply('expand:theme', context: _context());
      await runtime.apply('expand:archive-mask', context: _context());
      expect(runtime.expandedId, 'archive-mask');
    });

    test('展开命令不落盘，也不会产生持久化结果', () async {
      final MemoryBasicSettingsPort port = MemoryBasicSettingsPort();
      final BasicSettingsRuntime runtime = await _load(port);
      await runtime.apply('expand:theme', context: _context());
      expect(runtime.expandedId, 'theme');
      // 展开是纯 UI 状态：偏好表里不该出现 theme 键。
      expect(port.values.containsKey('panel/theme'), isFalse);
    });
  });

  group('选中即收起', () {
    test('写入当前展开行的选项后收起该行', () async {
      final BasicSettingsRuntime runtime = await _load(MemoryBasicSettingsPort());
      await runtime.apply('expand:theme', context: _context());
      final BasicSettingsApplyResult result =
          await runtime.apply('setting:theme:dark', context: _context());
      expect(result.persisted, isTrue);
      expect(result.persistedValue, 'dark');
      expect(runtime.expandedId, '');
      expect(runtime.raw['panel/theme'], 'dark');
      expect(runtime.snapshot.themeMode, 'dark');
    });

    test('写入失败时保留展开态（值没落盘就不收起）', () async {
      final MemoryBasicSettingsPort port = MemoryBasicSettingsPort();
      final BasicSettingsRuntime runtime = await _load(port);
      await runtime.apply('expand:theme', context: _context());
      port.failWrites = true;
      final BasicSettingsApplyResult result =
          await runtime.apply('setting:theme:dark', context: _context());
      expect(result.persisted, isFalse);
      expect(runtime.expandedId, 'theme');
    });

    test('另一行（步进）写入成功不收起当前展开的下拉', () async {
      final BasicSettingsRuntime runtime = await _load(MemoryBasicSettingsPort());
      await runtime.apply('expand:aa-mode', context: _context());
      final BasicSettingsApplyResult result =
          await runtime.apply('archive-mask:10', context: _context());
      expect(result.persisted, isTrue);
      expect(runtime.expandedId, 'aa-mode');
    });
  });
}
