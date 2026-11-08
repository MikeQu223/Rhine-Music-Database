/// 登录/账号网关端口。M1 尚未提供 gateway 实现，M3 只依赖这个 feature-local
/// 端口；接入真实 bridge 时由适配层实现，不把网络/桥接代码放进页面。
library;

import '../../../domain/models/account.dart';
import '../../../domain/music_failure.dart';
import 'account_scope.dart';
import 'login_method.dart';

class QrTicket {
  const QrTicket({required this.key, required this.image});

  /// 上游返回的 unikey；网易云用它拼出本地二维码载荷。
  final String key;

  /// QQ/酷狗为上游返回的 `data:image/...;base64,...`；网易云为空字符串，
  /// 由 [QrLocalPayload] 在本地生成二维码内容。
  final String image;

  /// 只表示 key 可用；图片是否合法由 LoginController 按平台校验
  /// （网易云本地渲染，QQ/酷狗必须为 `data:image/...;base64,...`）。
  bool get isValid => key.isNotEmpty;
}

/// 二维码的本地载荷：把 key 变成可被本地渲染器编码的完整内容，
/// 不经过上游图片、外部图片服务或 base64 图片。
///
/// 网易云与 Qt 宿主保持一致：
/// `https://music.163.com/login?codekey=<unikey>`（Qt/src/Host.cpp:848）。
class QrLocalPayload {
  const QrLocalPayload(this.value);

  /// 网易云扫码：上游只返回 unikey，二维码内容在本地按固定前缀拼出。
  factory QrLocalPayload.neteaseLogin(String key) =>
      QrLocalPayload('$neteaseLoginPrefix$key');

  /// Qt/src/Host.cpp:848 的固定前缀。
  static const String neteaseLoginPrefix =
      'https://music.163.com/login?codekey=';

  final String value;

  bool get isValid =>
      value.startsWith(neteaseLoginPrefix) &&
      value.length > neteaseLoginPrefix.length;
}

class QrPollResult {
  const QrPollResult({
    required this.code,
    this.message = '',
    this.failure,
  });

  /// 800 过期、801 待扫描、802 已扫描待确认、803 成功。
  final int code;
  final String message;
  final MusicFailure? failure;

  bool get isExpired => code == 800;

  bool get isWaiting => code == 801;

  bool get isScanned => code == 802;

  bool get isSuccess => code == 803;
}

/// SessionController 只需要读取账号与退出；LoginGateway 继承它。
abstract class AccountGateway {
  Future<Account> fetchAccount(AccountScope scope);

  Future<void> logout(AccountScope scope);
}

abstract class LoginGateway implements AccountGateway {
  Future<QrTicket> createQr({
    required LoginMethod method,
    required String timestamp,
  });

  Future<QrPollResult> checkQr({
    required LoginMethod method,
    required String key,
    required String timestamp,
  });

  Future<void> cancelQr({
    required LoginMethod method,
    required String key,
  });

  Future<void> sendSmsCode({required String phone});

  Future<Account> loginWithSms({
    required String phone,
    required String captcha,
  });
}
