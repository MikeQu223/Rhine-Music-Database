import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/provider.dart';

void main() {
  test('本地音乐不在可切换列表且不可用', () {
    expect(PlatformFeatures.localMusic, isFalse);
    expect(PlatformFeatures.switchableProviders, isNot(contains(MusicProvider.local)));
    expect(PlatformFeatures.isProviderAvailable(MusicProvider.local), isFalse);
    expect(PlatformFeatures.switchableProviders, hasLength(4));
  });

  test('provider wire 与展示名对齐 Qt', () {
    expect(MusicProvider.qq.displayName, 'QQ 音乐');
    expect(MusicProvider.kugou.displayName, '酷狗音乐');
    expect(MusicProvider.siren.displayName, '塞壬唱片');
    expect(MusicProvider.netease.displayName, '网易云音乐');
    expect(MusicProvider.local.displayName, '本地音乐');
    expect(MusicProvider.tryParse('netease'), MusicProvider.netease);
    expect(MusicProvider.tryParse('unknown'), isNull);
  });

  test('酷狗账号键带版本后缀', () {
    expect(MusicProvider.kugou.accountKey('standard'), 'kugou-standard');
    expect(MusicProvider.kugou.accountKey('lite'), 'kugou-lite');
    expect(MusicProvider.netease.accountKey(), 'netease');
    expect(MusicProvider.kugou.hasEditions, isTrue);
  });

  test('AudioQuality 解析与默认值', () {
    expect(AudioQuality.defaultQuality, AudioQuality.exhigh);
    expect(AudioQuality.parse('lossless'), AudioQuality.lossless);
    expect(AudioQuality.tryParse('nope'), isNull);
    expect(AudioQuality.parse('nope'), AudioQuality.exhigh);
  });
}
