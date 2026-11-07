/// 音质档位表与有效档位映射。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/playback.dart';

List<AudioQuality> qualityList(MusicProvider provider) =>
    qualityOptions(provider).map((option) => option.quality).toList(growable: false);

void main() {
  test('网易云档位包含母带与六档，顺序对齐 Qt', () {
    expect(qualityList(MusicProvider.netease), <AudioQuality>[
      AudioQuality.standard,
      AudioQuality.higher,
      AudioQuality.exhigh,
      AudioQuality.lossless,
      AudioQuality.hires,
      AudioQuality.jymaster,
    ]);
    expect(qualityOptions(MusicProvider.netease).first.label, '标准');
  });

  test('QQ 档位从自动最高可用开始并包含 APE', () {
    final qualities = qualityList(MusicProvider.qq);
    expect(qualities.first, AudioQuality.best);
    expect(qualities, contains(AudioQuality.ape));
    expect(qualities, isNot(contains(AudioQuality.jymaster)));
    expect(qualityOptions(MusicProvider.qq).first.label, '自动最高可用');
  });

  test('酷狗档位包含 Hi-Res 但不含 APE/母带', () {
    final qualities = qualityList(MusicProvider.kugou);
    expect(qualities, contains(AudioQuality.hires));
    expect(qualities, isNot(contains(AudioQuality.ape)));
    expect(qualities, isNot(contains(AudioQuality.best)));
  });

  test('塞壬只有一个官网原始音源档', () {
    expect(qualityList(MusicProvider.siren), <AudioQuality>[AudioQuality.lossless]);
    expect(qualityOptions(MusicProvider.siren).single.label, '官网原始音源');
  });

  test('effectiveQuality 对齐 Qt 的降级规则', () {
    expect(effectiveQuality(MusicProvider.netease, AudioQuality.best), AudioQuality.lossless);
    expect(effectiveQuality(MusicProvider.netease, AudioQuality.ape), AudioQuality.lossless);
    expect(effectiveQuality(MusicProvider.netease, AudioQuality.hires), AudioQuality.hires);
    expect(effectiveQuality(MusicProvider.qq, AudioQuality.best), AudioQuality.best);
    expect(effectiveQuality(MusicProvider.qq, AudioQuality.ape), AudioQuality.ape);
    expect(effectiveQuality(MusicProvider.kugou, AudioQuality.higher), AudioQuality.standard);
    expect(effectiveQuality(MusicProvider.kugou, AudioQuality.jymaster), AudioQuality.lossless);
    expect(effectiveQuality(MusicProvider.siren, AudioQuality.exhigh), AudioQuality.lossless);
  });
}
