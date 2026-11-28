// 图形后端的「优先模式」文案（`lib/hud/modals/settings_modal.dart`）。
//
// 语义：vulkan / opengl 两个选项表达的是**优先级**，Qt 侧真正的回退由
// `Qt/src/main.cpp` 的 `applyNamedBackend()` + `selectGraphicsBackend()` 负责——
// vulkan 先过 `vulkanUsable()`，不可用就 `return false` 让调用方继续往下落到默认链。
// Dart 侧因此只需要把选择文案改成「优先 X」，并且**不得**在任意一处文案里出现
// 「回退」字样：回退是静默的。
//
// 另一条不变量：**待生效**（用户选中）显示优先级名，**已生效**（Qt 报回来的
// `applied`）显示真实后端名，两者不混。

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/hud/modals/settings_modal.dart';
import 'package:rhine_music_database/hud/widgets/settings_row.dart' show SettingsChoice, SettingsOperatingSystem;

void main() {
  SettingsPreferenceValue value(String canonical, {String raw = ''}) =>
      SettingsPreferenceValue(canonical: canonical, raw: raw);

  test('桌面选项表把 vulkan/opengl 显示成优先模式', () {
    final List<SettingsChoice> choices =
        settingsGraphicsChoices(const SettingsPreferenceContext());
    final List<String> values = choices.map((SettingsChoice c) => c.value).toList();
    expect(values, <String>['', 'vulkan', 'opengl']);

    final Map<String, String> labels = <String, String>{
      for (final SettingsChoice c in choices) c.value: c.label,
    };
    expect(labels[''], '默认 / 自动探测');
    expect(labels['vulkan'], '优先 Vulkan');
    expect(labels['opengl'], '优先 OpenGL');
  });

  test('标签函数对 vulkan/opengl 输出「优先 …」而不是后端名', () {
    const SettingsPreferenceContext context = SettingsPreferenceContext();
    expect(settingsGraphicsBackendLabel(context, value('vulkan', raw: 'vulkan')), '优先 Vulkan');
    expect(settingsGraphicsBackendLabel(context, value('opengl', raw: 'opengl')), '优先 OpenGL');
    // 未知值仍原样回显（SettingsSchema.cpp:252-274 的 saved 来源）。
    expect(settingsGraphicsBackendLabel(context, value('', raw: 'foo')), 'foo');
  });

  test('已生效一侧显示真实后端名，待生效一侧仍显示优先级', () {
    // 用户选「优先 Vulkan」，但这一轮实际跑的是 OpenGL（回退后的真实值）：
    // 文案只显示「OpenGL（下次启动：优先 Vulkan）」，不出现任何回退提示。
    expect(
        settingsGraphicsBackendLabel(
            const SettingsPreferenceContext(appliedGraphicsBackend: 'opengl'),
            value('vulkan', raw: 'vulkan')),
        'OpenGL（下次启动：优先 Vulkan）');
    // 两者一致时就是真实后端名（不是「优先 Vulkan」）。
    expect(
        settingsGraphicsBackendLabel(
            const SettingsPreferenceContext(appliedGraphicsBackend: 'vulkan'),
            value('vulkan', raw: 'vulkan')),
        'Vulkan');
    // 用户选「默认」、Qt 自动探测到 Vulkan。
    expect(
        settingsGraphicsBackendLabel(
            const SettingsPreferenceContext(appliedGraphicsBackend: 'vulkan'),
            value('')),
        'Vulkan（自动）');
  });

  test('图形后端相关文案不含「回退」字样', () {
    const SettingsPreferenceContext context = SettingsPreferenceContext();
    for (final SettingsChoice c in settingsGraphicsChoices(context)) {
      expect(c.label.contains('回退'), isFalse, reason: c.label);
    }
    for (final String applied in <String>['', 'vulkan', 'opengl', 'd3d12']) {
      for (final String saved in <String>['', 'vulkan', 'opengl', 'd3d12']) {
        final String text = settingsGraphicsBackendLabel(
          SettingsPreferenceContext(appliedGraphicsBackend: applied),
          value(saved, raw: saved),
        );
        expect(text.contains('回退'), isFalse, reason: '$applied/$saved -> $text');
      }
    }
  });

  test('Darwin 仍是 Metal，抗锯齿选项表不动', () {
    const SettingsPreferenceContext mac = SettingsPreferenceContext(
      operatingSystem: SettingsOperatingSystem.macOS,
    );
    expect(settingsGraphicsBackendLabel(mac, value('metal', raw: 'metal')), 'Metal');
    final List<String> aa =
        settingsAaChoices(const SettingsPreferenceContext())
            .where((SettingsChoice c) => <String>['fsr', 'taa'].contains(c.value))
            .map((SettingsChoice c) => c.label)
            .toList();
    expect(aa, <String>['TAA', 'FSR']);
  });
}
