/// 六种登录方式：网易云扫码/短信、QQ 扫码/微信、酷狗标准版/概念版扫码。
library;

import '../../../domain/provider.dart';
import 'account_scope.dart';

enum LoginMethod {
  neteaseQr(
    provider: MusicProvider.netease,
    channel: 'qr',
    label: '二维码登录',
  ),
  neteaseSms(
    provider: MusicProvider.netease,
    channel: 'sms',
    label: '短信登录',
  ),
  qqQr(
    provider: MusicProvider.qq,
    channel: 'qq',
    label: 'QQ 扫码',
  ),
  qqWechat(
    provider: MusicProvider.qq,
    channel: 'wechat',
    label: '微信扫码',
  ),
  kugouStandardQr(
    provider: MusicProvider.kugou,
    channel: 'qr',
    label: '标准版扫码',
    edition: KugouEdition.standard,
  ),
  kugouConceptQr(
    provider: MusicProvider.kugou,
    channel: 'qr',
    label: '概念版扫码',
    edition: KugouEdition.concept,
  );

  const LoginMethod({
    required this.provider,
    required this.channel,
    required this.label,
    this.edition = KugouEdition.standard,
  });

  final MusicProvider provider;

  /// 上游 `/login/qr/create` 的 channel；网易云/酷狗为 `qr`。
  final String channel;

  final String label;
  final KugouEdition edition;

  bool get isQr => channel != 'sms';

  bool get isSms => channel == 'sms';

  bool get isKugou => provider == MusicProvider.kugou;

  AccountScope get scope => AccountScope.forProvider(provider, edition: edition);

  String get scanHint {
    switch (this) {
      case LoginMethod.qqQr:
        return '请用手机 QQ 扫描并确认登录';
      case LoginMethod.qqWechat:
        return '请用微信扫描并确认登录';
      case LoginMethod.kugouStandardQr:
        return '请用酷狗音乐扫描并确认登录';
      case LoginMethod.kugouConceptQr:
        return '请用酷狗音乐概念版扫描并确认登录';
      case LoginMethod.neteaseSms:
        return '请输入手机号获取验证码';
      case LoginMethod.neteaseQr:
        return '请用网易云音乐扫描并确认登录';
    }
  }

  /// QQ 登录统一携带的渠道参数；非 QQ 返回空串。
  String get qqChannel {
    if (provider != MusicProvider.qq) {
      return '';
    }
    return this == LoginMethod.qqWechat ? 'wechat' : 'qq';
  }

  static List<LoginMethod> forProvider(MusicProvider provider) {
    switch (provider) {
      case MusicProvider.netease:
        return const <LoginMethod>[LoginMethod.neteaseQr, LoginMethod.neteaseSms];
      case MusicProvider.qq:
        return const <LoginMethod>[LoginMethod.qqQr, LoginMethod.qqWechat];
      case MusicProvider.kugou:
        return const <LoginMethod>[
          LoginMethod.kugouStandardQr,
          LoginMethod.kugouConceptQr,
        ];
      case MusicProvider.siren:
      case MusicProvider.local:
        return const <LoginMethod>[];
    }
  }
}
