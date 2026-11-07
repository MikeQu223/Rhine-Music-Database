/// M5 设置的声明式模型。
///
/// 设置页不硬编码任何行；可见项、默认值、候选值与持久化键全部来自
/// SettingsCatalog，因此可以脱离界面验证 10-01..10-14。
library;

import '../../domain/domain.dart';

/// Host 偏好存储中的开关字面量，与 Qt Host.cpp 保持一致。
const String settingOn = 'on';
const String settingOff = 'off';

/// Qt 的替代音源偏好键是 alternate-source（见 MusicPlayer.cpp 与 Host.cpp），
/// 不是 alternative；alternative 只是 SettingsSchema 中的行 id。
const String alternateSourcePreferenceKey = 'alternate-source';

/// 设置区块，顺序与 Qt/src/SettingsSchema.cpp 的 section 对应。
enum SettingsSectionId { provider, preferences, performance, storage, update, project, footer }

/// 一个设置区块；custom 非空时由界面渲染专用卡片。
class SettingsSection {
  const SettingsSection({
    required this.id,
    required this.order,
    required this.titleEn,
    required this.titleZh,
    this.custom = '',
  });

  final SettingsSectionId id;
  final int order;
  final String titleEn;
  final String titleZh;
  final String custom;
}

/// 设置行的渲染方式。
enum SettingKind { choice, toggle, action, stepper, link, custom }

/// 单个候选值；value 写入偏好，label 是界面文案。
class SettingChoice {
  const SettingChoice(this.value, this.label);

  final String value;
  final String label;
}

/// 设置行描述符；渲染、归一化与恢复默认都只依赖这里的字段。
class SettingDescriptor {
  const SettingDescriptor({
    required this.id,
    required this.section,
    required this.kind,
    required this.order,
    required this.titleZh,
    this.titleEn = '',
    this.defaultValue = '',
    this.preferenceKey = '',
    this.choices = const <SettingChoice>[],
    this.minimum = 0,
    this.maximum = 100,
    this.step = 10,
    this.steps = const <int>[],
    this.actionLabel = '',
    this.description = '',
    this.onlyProviders = const <MusicProvider>{},
    this.providerScopedChoices = false,
    this.requiresOnlineProvider = false,
  });

  final String id;
  final SettingsSectionId section;
  final SettingKind kind;
  final int order;
  final String titleZh;
  final String titleEn;
  final String defaultValue;
  final String preferenceKey;
  final List<SettingChoice> choices;
  final int minimum;
  final int maximum;
  final int step;
  final List<int> steps;
  final String actionLabel;
  final String description;
  final Set<MusicProvider> onlyProviders;

  /// 候选值随 provider 变化（音质）。
  final bool providerScopedChoices;
  final bool requiresOnlineProvider;

  /// 是否写入偏好存储；Action 行只在本次会话内生效。
  bool get persists => preferenceKey.isNotEmpty;

  /// 恢复默认时是否参与重置：只重置真正持久化的终端偏好。
  bool get restorable =>
      persists &&
      (kind == SettingKind.choice || kind == SettingKind.toggle || kind == SettingKind.stepper);

  bool visibleFor(MusicProvider provider) {
    if (requiresOnlineProvider && provider.isLocal) {
      return false;
    }
    return onlyProviders.isEmpty || onlyProviders.contains(provider);
  }
}

/// 项目与开源参考条目；移动端只静态展示，不产生不可点击的死入口。
class SettingsProjectEntry {
  const SettingsProjectEntry({
    required this.id,
    required this.titleZh,
    required this.reference,
  });

  final String id;
  final String titleZh;
  final String reference;
}
