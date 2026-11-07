import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/settings/settings_catalog.dart';
import 'package:rhine_music_database/features/settings/settings_models.dart';

SettingDescriptor descriptorOf(String id) =>
    SettingsCatalog.descriptors.firstWhere((descriptor) => descriptor.id == id);

void main() {
  group('设置目录', () {
    test('区块顺序与自定义标识对齐 Qt 设置面板', () {
      expect(
        SettingsCatalog.sections.map((section) => section.order).toList(),
        <int>[10, 20, 30, 40, 50, 60, 70],
      );
      expect(
        SettingsCatalog.sections.map((section) => section.id).toList(),
        <SettingsSectionId>[
          SettingsSectionId.provider,
          SettingsSectionId.preferences,
          SettingsSectionId.performance,
          SettingsSectionId.storage,
          SettingsSectionId.update,
          SettingsSectionId.project,
          SettingsSectionId.footer,
        ],
      );
      expect(SettingsCatalog.sections.first.custom, 'provider-card');
      expect(SettingsCatalog.sections[3].custom, 'storage');
      expect(SettingsCatalog.sections.last.custom, 'defaults');
    });

    test('桌面专有设置不在移动端描述表中', () {
      final ids = SettingsCatalog.descriptors.map((descriptor) => descriptor.id).toSet();
      for (final hidden in SettingsCatalog.mobileHiddenIds) {
        expect(ids.contains(hidden), isFalse, reason: hidden);
      }
      expect(SettingsCatalog.mobileHiddenIds, contains('official-player'));
      expect(SettingsCatalog.mobileHiddenIds, contains('desktop-lyrics'));
      expect(SettingsCatalog.mobileHiddenIds, contains('render-scale'));
    });

    test('替代音源使用 Qt 偏好键 alternate-source', () {
      final alternative = descriptorOf('alternative');
      expect(alternative.preferenceKey, alternateSourcePreferenceKey);
      expect(alternative.preferenceKey, 'alternate-source');
    });

    test('音质行只对在线平台可见，替代音源只对网易云可见', () {
      final quality = descriptorOf('quality');
      expect(quality.visibleFor(MusicProvider.netease), isTrue);
      expect(quality.visibleFor(MusicProvider.siren), isTrue);
      expect(quality.visibleFor(MusicProvider.local), isFalse);
      final alternative = descriptorOf('alternative');
      expect(alternative.visibleFor(MusicProvider.netease), isTrue);
      expect(alternative.visibleFor(MusicProvider.qq), isFalse);
    });

    test('偏好行按 order 升序', () {
      final rows = SettingsCatalog.descriptorsFor(
        SettingsSectionId.preferences,
        MusicProvider.netease,
      );
      final orders = rows.map((row) => row.order).toList();
      final sorted = List<int>.from(orders)..sort();
      expect(orders, sorted);
      expect(orders.first, 120);
      expect(rows.any((row) => row.id == 'replay'), isTrue);
      expect(rows.any((row) => row.kind == SettingKind.action), isTrue);
    });
  });

  group('归一化', () {
    test('主题、动态效果、单曲播放模式的非法值回落默认值', () {
      expect(
        SettingsCatalog.normalizeValue(descriptorOf('theme'), MusicProvider.netease, 'neon'),
        'light',
      );
      expect(
        SettingsCatalog.normalizeValue(descriptorOf('theme'), MusicProvider.netease, 'dark'),
        'dark',
      );
      expect(
        SettingsCatalog.normalizeValue(descriptorOf('motion'), MusicProvider.netease, 'fast'),
        'full',
      );
      expect(
        SettingsCatalog.normalizeValue(
          descriptorOf('single-play-mode'),
          MusicProvider.qq,
          'queue',
        ),
        'replace',
      );
      expect(
        SettingsCatalog.normalizeValue(
          descriptorOf('single-play-mode'),
          MusicProvider.qq,
          'append',
        ),
        'append',
      );
    });

    test('开关只接受 on/off，忽略大小写', () {
      final animation = descriptorOf('startup-animation');
      expect(
        SettingsCatalog.normalizeValue(animation, MusicProvider.netease, 'ON'),
        'on',
      );
      expect(
        SettingsCatalog.normalizeValue(animation, MusicProvider.netease, 'yes'),
        'off',
      );
      expect(
        SettingsCatalog.normalizeValue(animation, MusicProvider.netease, ''),
        'off',
      );
    });

    test('遮罩按 10 步进并夹取边界', () {
      final mask = descriptorOf('archive-mask');
      expect(SettingsCatalog.normalizeValue(mask, MusicProvider.netease, '0'), '0');
      expect(SettingsCatalog.normalizeValue(mask, MusicProvider.netease, '53'), '50');
      expect(SettingsCatalog.normalizeValue(mask, MusicProvider.netease, '56'), '60');
      expect(SettingsCatalog.normalizeValue(mask, MusicProvider.netease, '700'), '100');
      expect(SettingsCatalog.normalizeValue(mask, MusicProvider.netease, ''), '50');
    });

    test('音质按 provider 校验并按 Qt effectiveQuality 回落', () {
      final quality = descriptorOf('quality');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.qq, 'best'), 'best');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.qq, 'hires'), 'exhigh');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.siren, 'best'), 'lossless');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.siren, ''), 'lossless');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.kugou, 'ape'), 'lossless');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.kugou, 'best'), 'lossless');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.qq, 'jymaster'), 'lossless');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.qq, 'higher'), 'standard');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.netease, 'ape'), 'lossless');
      expect(SettingsCatalog.normalizeValue(quality, MusicProvider.local, 'best'), 'best');
    });
  });

  group('文案', () {
    test('遮罩标签：0 表示关闭，其余按百分比', () {
      expect(SettingsCatalog.archiveMaskLabel(0), '0 · 关闭');
      expect(SettingsCatalog.archiveMaskLabel(50), '50%');
      expect(SettingsCatalog.archiveMaskLabel(100), '100%');
    });

    test('音质候选文案随 provider 变化', () {
      expect(SettingsCatalog.qualityOptionsFor(MusicProvider.qq).first.label, '自动最高可用');
      expect(
        SettingsCatalog.qualityOptionsFor(MusicProvider.qq)
            .firstWhere((option) => option.quality == AudioQuality.lossless)
            .label,
        'SQ 无损 / FLAC',
      );
      expect(SettingsCatalog.qualityOptionsFor(MusicProvider.siren).length, 1);
      expect(
        SettingsCatalog.qualityOptionsFor(MusicProvider.siren).single.label,
        '官网原始音源',
      );
      expect(SettingsCatalog.qualityOptionsFor(MusicProvider.kugou).length, 4);
      expect(SettingsCatalog.qualityOptionsFor(MusicProvider.netease).length, 6);
      expect(SettingsCatalog.qualityOptionsFor(MusicProvider.local), isEmpty);
    });

    test('恢复默认只覆盖终端偏好', () {
      final descriptors = SettingsCatalog.restorableDescriptors(MusicProvider.netease);
      final ids = descriptors.map((descriptor) => descriptor.id).toList();
      expect(ids, contains('theme'));
      expect(ids, contains('archive-mask'));
      expect(ids, contains('disc-rotation'));
      expect(ids, contains('quality'));
      expect(ids, isNot(contains('replay')));
      for (final descriptor in descriptors) {
        expect(
          descriptor.section == SettingsSectionId.preferences ||
              descriptor.section == SettingsSectionId.performance,
          isTrue,
        );
      }
    });
  });
}
