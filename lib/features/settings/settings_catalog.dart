/// 设置目录：区块、行、候选值、默认值与归一化规则。
library;

import '../../domain/domain.dart';
import '../playback/playback_quality.dart';
import 'settings_models.dart';

/// 音质候选；label 与 Qt MusicPlayer::qualityOptions 一致。
/// 类型复用播放层的唯一定义，避免两套同名 QualityOption 在共同 barrel 下撞名。
export '../playback/playback_quality.dart' show QualityOption;

class SettingsCatalog {
  const SettingsCatalog._();

  static const List<SettingsSection> sections = <SettingsSection>[
    SettingsSection(
      id: SettingsSectionId.provider,
      order: 10,
      titleEn: 'PROVIDER ACCESS',
      titleZh: '音乐平台',
      custom: 'provider-card',
    ),
    SettingsSection(
      id: SettingsSectionId.preferences,
      order: 20,
      titleEn: 'TERMINAL PREFERENCES',
      titleZh: '终端偏好',
    ),
    SettingsSection(
      id: SettingsSectionId.performance,
      order: 30,
      titleEn: 'PERFORMANCE',
      titleZh: '性能与诊断',
    ),
    SettingsSection(
      id: SettingsSectionId.storage,
      order: 40,
      titleEn: 'STORAGE',
      titleZh: '存储与缓存',
      custom: 'storage',
    ),
    SettingsSection(
      id: SettingsSectionId.update,
      order: 50,
      titleEn: 'SOFTWARE UPDATE',
      titleZh: '软件更新',
      custom: 'update',
    ),
    SettingsSection(
      id: SettingsSectionId.project,
      order: 60,
      titleEn: 'PROJECT',
      titleZh: '项目与开源参考',
      custom: 'project',
    ),
    SettingsSection(
      id: SettingsSectionId.footer,
      order: 70,
      titleEn: 'CONFIG',
      titleZh: '配置管理',
      custom: 'defaults',
    ),
  ];

  static const List<SettingChoice> onOffChoices = <SettingChoice>[
    SettingChoice(settingOff, '关闭'),
    SettingChoice(settingOn, '开启'),
  ];

  static const List<SettingChoice> themeChoices = <SettingChoice>[
    SettingChoice('light', '亮色'),
    SettingChoice('dark', '暗色'),
    SettingChoice('system', '跟随系统'),
  ];

  static const List<SettingChoice> motionChoices = <SettingChoice>[
    SettingChoice('full', '完整动效'),
    SettingChoice('reduced', '减少动效'),
  ];

  static const List<SettingChoice> playModeChoices = <SettingChoice>[
    SettingChoice('replace', '替换为所在列表'),
    SettingChoice('append', '仅添加当前单曲'),
  ];

  static const List<SettingChoice> alternativeChoices = <SettingChoice>[
    SettingChoice(settingOff, '关闭（使用平台默认音质）'),
    SettingChoice(settingOn, '开启（音质由来源决定）'),
  ];

  static const List<QualityOption> neteaseQuality = <QualityOption>[
    QualityOption(AudioQuality.standard, '标准'),
    QualityOption(AudioQuality.higher, '较高'),
    QualityOption(AudioQuality.exhigh, '极高'),
    QualityOption(AudioQuality.lossless, 'SQ 无损'),
    QualityOption(AudioQuality.hires, 'Hi-Res 高解析音质'),
    QualityOption(AudioQuality.jymaster, '超清母带'),
  ];

  static const List<QualityOption> qqQuality = <QualityOption>[
    QualityOption(AudioQuality.best, '自动最高可用'),
    QualityOption(AudioQuality.standard, '标准'),
    QualityOption(AudioQuality.exhigh, 'HQ 高品质'),
    QualityOption(AudioQuality.lossless, 'SQ 无损 / FLAC'),
    QualityOption(AudioQuality.ape, 'SQ 无损 / APE'),
  ];

  static const List<QualityOption> kugouQuality = <QualityOption>[
    QualityOption(AudioQuality.standard, '标准'),
    QualityOption(AudioQuality.exhigh, 'HQ 高品音质'),
    QualityOption(AudioQuality.lossless, 'SQ 无损音质'),
    QualityOption(AudioQuality.hires, 'Hi-Res 高解析音质'),
  ];

  static const List<QualityOption> sirenQuality = <QualityOption>[
    QualityOption(AudioQuality.lossless, '官网原始音源'),
  ];

  static const List<SettingDescriptor> descriptors = <SettingDescriptor>[
    SettingDescriptor(
      id: 'theme',
      section: SettingsSectionId.preferences,
      kind: SettingKind.choice,
      order: 120,
      titleZh: '界面配色',
      titleEn: 'COLOR THEME',
      defaultValue: 'light',
      preferenceKey: 'theme',
      choices: themeChoices,
    ),
    SettingDescriptor(
      id: 'motion',
      section: SettingsSectionId.preferences,
      kind: SettingKind.choice,
      order: 130,
      titleZh: '动态效果',
      titleEn: 'REDUCED MOTION',
      defaultValue: 'full',
      preferenceKey: 'motion',
      choices: motionChoices,
    ),
    SettingDescriptor(
      id: 'startup-animation',
      section: SettingsSectionId.preferences,
      kind: SettingKind.toggle,
      order: 140,
      titleZh: '初始化动画',
      titleEn: 'STARTUP ANIMATION',
      defaultValue: settingOff,
      preferenceKey: 'startup-animation',
    ),
    SettingDescriptor(
      id: 'replay',
      section: SettingsSectionId.preferences,
      kind: SettingKind.action,
      order: 150,
      titleZh: '手动显示初始化页面',
      titleEn: 'INITIALIZATION',
      actionLabel: 'Reinitialize',
    ),
    SettingDescriptor(
      id: 'quality',
      section: SettingsSectionId.preferences,
      kind: SettingKind.choice,
      order: 160,
      titleZh: '音质',
      titleEn: 'AUDIO QUALITY',
      defaultValue: 'exhigh',
      preferenceKey: 'quality',
      providerScopedChoices: true,
      requiresOnlineProvider: true,
    ),
    SettingDescriptor(
      id: 'alternative',
      section: SettingsSectionId.preferences,
      kind: SettingKind.choice,
      order: 170,
      titleZh: '替代音源',
      titleEn: 'ALTERNATE SOURCE',
      defaultValue: settingOff,
      preferenceKey: alternateSourcePreferenceKey,
      choices: alternativeChoices,
      onlyProviders: <MusicProvider>{MusicProvider.netease},
    ),
    SettingDescriptor(
      id: 'detail-autoplay',
      section: SettingsSectionId.preferences,
      kind: SettingKind.toggle,
      order: 190,
      titleZh: '进入详情自动播放',
      titleEn: 'ENTER AUTOPLAY',
      defaultValue: settingOff,
      preferenceKey: 'detail-autoplay',
    ),
    SettingDescriptor(
      id: 'single-play-mode',
      section: SettingsSectionId.preferences,
      kind: SettingKind.choice,
      order: 200,
      titleZh: '点击播放单曲',
      titleEn: 'PLAYLIST ON PLAY',
      defaultValue: 'replace',
      preferenceKey: 'single-play-mode',
      choices: playModeChoices,
    ),
    SettingDescriptor(
      id: 'archive-mask',
      section: SettingsSectionId.preferences,
      kind: SettingKind.stepper,
      order: 210,
      titleZh: '右侧画面遮罩',
      titleEn: 'RIGHT MASK',
      defaultValue: '50',
      preferenceKey: 'archive-mask-strength',
      minimum: 0,
      maximum: 100,
      step: 10,
    ),
    SettingDescriptor(
      id: 'disc-rotation',
      section: SettingsSectionId.performance,
      kind: SettingKind.toggle,
      order: 220,
      titleZh: '唱片旋转',
      titleEn: 'DISC ROTATION',
      defaultValue: settingOff,
      preferenceKey: 'disc-rotation',
      description: '默认关闭；开启会增加持续渲染、耗电和发热。',
    ),
  ];

  /// 桌面专有设置 id：移动端首版不出现，避免无法生效的死入口。
  static const Set<String> mobileHiddenIds = <String>{
    'window',
    'close-behavior',
    'official-player',
    'desktop-lyrics',
    'graphics-backend',
    'gpu-index',
    'vsync',
    'render-scale',
    'aa-mode',
    'aa-scale',
    'msaa',
    'fsr-quality',
    'fsr-sharpness',
    'fg',
  };

  static const List<SettingsProjectEntry> projects = <SettingsProjectEntry>[
    SettingsProjectEntry(id: 'project-home', titleZh: '本项目', reference: 'Rhine Music Database'),
    SettingsProjectEntry(id: 'project-author', titleZh: '网易云音乐 API', reference: 'api-enhanced'),
    SettingsProjectEntry(id: 'project-player', titleZh: 'QQ 音乐 API', reference: 'qq-music-api'),
    SettingsProjectEntry(id: 'project-kugou', titleZh: '酷狗音乐 API', reference: 'KuGouMusicApi'),
    SettingsProjectEntry(id: 'project-rhine', titleZh: '界面原项目', reference: 'RhineLabUI'),
    SettingsProjectEntry(id: 'project-lyricsx', titleZh: '歌词参考', reference: 'LyricsX'),
    SettingsProjectEntry(id: 'project-lyricskit', titleZh: '格式移植', reference: 'LyricsKit'),
    SettingsProjectEntry(id: 'project-lyrimuse', titleZh: '同步与匹配参考', reference: 'Lyrimuse'),
  ];

  static List<QualityOption> qualityOptionsFor(MusicProvider provider) {
    switch (provider) {
      case MusicProvider.qq:
        return qqQuality;
      case MusicProvider.kugou:
        return kugouQuality;
      case MusicProvider.siren:
        return sirenQuality;
      case MusicProvider.local:
        return const <QualityOption>[];
      case MusicProvider.netease:
        return neteaseQuality;
    }
  }

  /// Qt MusicPlayer::prepare 中 documented effectiveQuality 的移植：
  /// 当前 provider 不支持存量音质时，播放前回落到该平台可用的档位。
  /// 塞壬在 Qt 中回落到 original，这里对应唯一的官网原始音源 lossless。
  static String effectiveQuality(MusicProvider provider, String raw) {
    final value = raw.trim();
    if (value.isEmpty) {
      return value;
    }
    final options = qualityOptionsFor(provider);
    if (options.isEmpty) {
      return value;
    }
    for (final option in options) {
      if (option.quality.wire == value) {
        return value;
      }
    }
    var effective = value;
    final qqQuality =
        value == AudioQuality.best.wire || value == AudioQuality.ape.wire;
    if (qqQuality && provider != MusicProvider.qq) {
      effective = AudioQuality.lossless.wire;
    }
    if (provider != MusicProvider.netease) {
      if (effective == 'jymaster' ||
          effective == 'jyeffect' ||
          effective == 'sky') {
        effective = AudioQuality.lossless.wire;
      } else if (effective == AudioQuality.higher.wire) {
        effective = AudioQuality.standard.wire;
      }
    }
    if (provider == MusicProvider.kugou && value == AudioQuality.ape.wire) {
      effective = AudioQuality.lossless.wire;
    }
    if (provider == MusicProvider.siren) {
      effective = AudioQuality.lossless.wire;
    }
    return effective;
  }

  static List<SettingDescriptor> descriptorsFor(
    SettingsSectionId section,
    MusicProvider provider,
  ) {
    final rows = <SettingDescriptor>[];
    for (final descriptor in descriptors) {
      if (descriptor.section != section) {
        continue;
      }
      if (!descriptor.visibleFor(provider)) {
        continue;
      }
      rows.add(descriptor);
    }
    rows.sort((left, right) => left.order.compareTo(right.order));
    return rows;
  }

  static List<SettingDescriptor> restorableDescriptors([
    MusicProvider provider = MusicProvider.netease,
  ]) {
    final rows = <SettingDescriptor>[];
    for (final descriptor in descriptors) {
      if (!descriptor.restorable || !descriptor.visibleFor(provider)) {
        continue;
      }
      if (descriptor.section != SettingsSectionId.preferences &&
          descriptor.section != SettingsSectionId.performance) {
        continue;
      }
      rows.add(descriptor);
    }
    return rows;
  }

  static List<SettingChoice> choicesFor(
    SettingDescriptor descriptor,
    MusicProvider provider,
  ) {
    if (descriptor.providerScopedChoices) {
      return <SettingChoice>[
        for (final option in qualityOptionsFor(provider))
          SettingChoice(option.quality.wire, option.label),
      ];
    }
    return descriptor.choices;
  }

  /// 归一化：非法值依次回落到默认值、首个候选值或边界值。
  static String normalizeValue(
    SettingDescriptor descriptor,
    MusicProvider provider,
    String raw,
  ) {
    switch (descriptor.kind) {
      case SettingKind.action:
      case SettingKind.link:
      case SettingKind.custom:
        return raw.trim();
      case SettingKind.toggle:
        final value = raw.trim().toLowerCase();
        if (value == settingOn || value == settingOff) {
          return value;
        }
        final fallback = descriptor.defaultValue;
        return fallback == settingOn || fallback == settingOff ? fallback : settingOff;
      case SettingKind.choice:
        final options = choicesFor(descriptor, provider);
        final value = descriptor.providerScopedChoices
            ? effectiveQuality(provider, raw)
            : raw.trim();
        if (options.isEmpty) {
          return value;
        }
        for (final option in options) {
          if (option.value == value) {
            return value;
          }
        }
        for (final option in options) {
          if (option.value == descriptor.defaultValue) {
            return option.value;
          }
        }
        return options.first.value;
      case SettingKind.stepper:
        final parsed = int.tryParse(raw.trim());
        final fallback = int.tryParse(descriptor.defaultValue);
        final value = parsed ?? fallback ?? descriptor.minimum;
        if (descriptor.steps.isNotEmpty) {
          return nearestStep(descriptor.steps, value).toString();
        }
        final clamped = value < descriptor.minimum
            ? descriptor.minimum
            : (value > descriptor.maximum ? descriptor.maximum : value);
        if (descriptor.step > 1) {
          final offset = (clamped - descriptor.minimum) / descriptor.step;
          final snapped = descriptor.minimum + offset.round() * descriptor.step;
          return snapped.clamp(descriptor.minimum, descriptor.maximum).toString();
        }
        return clamped.toString();
    }
  }

  static int nearestStep(List<int> steps, int value) {
    var best = steps.first;
    for (final step in steps.skip(1)) {
      if ((step - value).abs() < (best - value).abs()) {
        best = step;
      }
    }
    return best;
  }

  static String defaultValueFor(SettingDescriptor descriptor, MusicProvider provider) =>
      normalizeValue(descriptor, provider, descriptor.defaultValue);

  static String labelForValue(
    SettingDescriptor descriptor,
    MusicProvider provider,
    String raw,
  ) {
    final value = normalizeValue(descriptor, provider, raw);
    switch (descriptor.kind) {
      case SettingKind.choice:
        for (final option in choicesFor(descriptor, provider)) {
          if (option.value == value) {
            return option.label;
          }
        }
        return value;
      case SettingKind.toggle:
        return value == settingOn ? '开启' : '关闭';
      case SettingKind.stepper:
        final number = int.tryParse(value) ?? descriptor.minimum;
        if (descriptor.id == 'archive-mask') {
          return archiveMaskLabel(number);
        }
        return number.toString();
      case SettingKind.action:
      case SettingKind.link:
      case SettingKind.custom:
        return value;
    }
  }

  /// Qt SettingsSchema.cpp：0 表示关闭，其余按百分比显示。
  static String archiveMaskLabel(int value) => value == 0 ? '0 · 关闭' : value.toString() + '%';
}
