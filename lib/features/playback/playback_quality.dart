/// 音质档位与有效档位映射，逐行对齐 Qt MusicPlayer.cpp 的 qualityOptions。
///
/// M1 的 AudioQuality 没有 jyeffect / sky / original 三个线上档位：
/// - 网易云的 jyeffect/sky 在 M1 无法表达，按 lossless 兜底；
/// - 塞壬需要 "original"，M1 只能传 lossless，已在解析器处标注 TODO(m1)。
library;

import '../../domain/domain.dart';

/// 一个可选档位及其展示文案。
class QualityOption {
  const QualityOption(this.quality, this.label);

  final AudioQuality quality;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is QualityOption && other.quality == quality && other.label == label;

  @override
  int get hashCode => Object.hash(quality, label);

  @override
  String toString() => 'QualityOption(' + quality.wire + ', ' + label + ')';
}

const List<QualityOption> _neteaseOptions = <QualityOption>[
  QualityOption(AudioQuality.standard, '标准'),
  QualityOption(AudioQuality.higher, '较高'),
  QualityOption(AudioQuality.exhigh, '极高'),
  QualityOption(AudioQuality.lossless, 'SQ 无损'),
  QualityOption(AudioQuality.hires, 'Hi-Res 高解析音质'),
  QualityOption(AudioQuality.jymaster, '超清母带'),
];

const List<QualityOption> _qqOptions = <QualityOption>[
  QualityOption(AudioQuality.best, '自动最高可用'),
  QualityOption(AudioQuality.standard, '标准'),
  QualityOption(AudioQuality.exhigh, 'HQ 高品质'),
  QualityOption(AudioQuality.lossless, 'SQ 无损 / FLAC'),
  QualityOption(AudioQuality.ape, 'SQ 无损 / APE'),
];

const List<QualityOption> _kugouOptions = <QualityOption>[
  QualityOption(AudioQuality.standard, '标准'),
  QualityOption(AudioQuality.exhigh, 'HQ 高品音质'),
  QualityOption(AudioQuality.lossless, 'SQ 无损音质'),
  QualityOption(AudioQuality.hires, 'Hi-Res 高解析音质'),
];

const List<QualityOption> _sirenOptions = <QualityOption>[
  QualityOption(AudioQuality.lossless, '官网原始音源'),
];

/// 平台可选音质；与 Qt qualityOptions(provider) 一致（默认回落到网易云表）。
List<QualityOption> qualityOptions(MusicProvider provider) {
  switch (provider) {
    case MusicProvider.qq:
      return _qqOptions;
    case MusicProvider.kugou:
      return _kugouOptions;
    case MusicProvider.siren:
      return _sirenOptions;
    case MusicProvider.netease:
    case MusicProvider.local:
      return _neteaseOptions;
  }
}

/// 平台实际请求的档位：对齐 Qt effectiveQuality。
AudioQuality effectiveQuality(MusicProvider provider, AudioQuality quality) {
  if (provider == MusicProvider.siren) {
    // TODO(m1): Qt 传 "original"，M1 的 AudioQuality 没有该档位。
    return AudioQuality.lossless;
  }
  if (provider != MusicProvider.qq &&
      (quality == AudioQuality.best || quality == AudioQuality.ape)) {
    return AudioQuality.lossless;
  }
  if (provider != MusicProvider.netease) {
    if (quality == AudioQuality.jymaster) {
      return AudioQuality.lossless;
    }
    if (quality == AudioQuality.higher) {
      return AudioQuality.standard;
    }
  }
  return quality;
}
