/// 平台标识、可用性与音质枚举；UI 与仓储共用同一份定义。
library;

enum MusicProvider {
  netease('netease', '网易云音乐'),
  qq('qq', 'QQ 音乐'),
  kugou('kugou', '酷狗音乐'),
  siren('siren', '塞壬唱片'),
  local('local', '本地音乐');

  const MusicProvider(this.wire, this.displayName);

  final String wire;
  final String displayName;

  static MusicProvider? tryParse(Object? value) {
    if (value is MusicProvider) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    for (final provider in MusicProvider.values) {
      if (provider.wire == value) {
        return provider;
      }
    }
    return null;
  }

  static MusicProvider parse(Object? value, {MusicProvider fallback = MusicProvider.netease}) =>
      tryParse(value) ?? fallback;

  bool get isLocal => this == MusicProvider.local;

  bool get isOnline => this != MusicProvider.local;

  /// 首版只开放三个在线平台登录；塞壬与本地不走账号体系。
  bool get supportsLogin =>
      this == MusicProvider.netease || this == MusicProvider.qq || this == MusicProvider.kugou;

  /// 非 QQ 平台的写操作走原始路由；QQ 统一走 mutate operation。
  bool get usesRawWriteRoutes => this == MusicProvider.netease || this == MusicProvider.kugou;

  /// 酷狗标准版/概念版是两个相互隔离的凭据槽位。
  bool get hasEditions => this == MusicProvider.kugou;

  /// Qt MusicLibrary 的账号偏好键：酷狗按 edition 分裂槽位。
  String accountKey([String edition = 'standard']) =>
      this == MusicProvider.kugou ? 'kugou-' + edition : wire;
}

/// 首版能力开关；本地音乐保留枚举但不可达（计划 §3.9）。
class PlatformFeatures {
  const PlatformFeatures._();

  static const bool localMusic = false;

  static bool isProviderAvailable(MusicProvider provider) =>
      provider != MusicProvider.local || localMusic;

  /// 提供给设置页/切换器的平台列表，首版不出现本地音乐。
  static const List<MusicProvider> switchableProviders = <MusicProvider>[
    MusicProvider.netease,
    MusicProvider.qq,
    MusicProvider.kugou,
    MusicProvider.siren,
  ];
}

enum AudioQuality {
  standard('standard', '标准'),
  higher('higher', '较高'),
  exhigh('exhigh', '极高'),
  lossless('lossless', '无损'),
  hires('hires', 'Hi-Res'),
  jymaster('jymaster', '母带'),
  best('best', '最佳'),
  ape('ape', 'APE');

  const AudioQuality(this.wire, this.label);

  final String wire;
  final String label;

  static const AudioQuality defaultQuality = AudioQuality.exhigh;

  static AudioQuality? tryParse(Object? value) {
    if (value is AudioQuality) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    for (final quality in AudioQuality.values) {
      if (quality.wire == value) {
        return quality;
      }
    }
    return null;
  }

  static AudioQuality parse(Object? value) => tryParse(value) ?? defaultQuality;
}
