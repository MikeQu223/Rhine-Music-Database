/// 登录/账号网关端口。M1 尚未提供 gateway 实现，M3 只依赖这个 feature-local
/// 端口；接入真实 bridge 时由适配层实现，不把网络/桥接代码放进页面。
library;

import '../../../domain/models/account.dart';
import '../../../domain/music_failure.dart';
import 'account_scope.dart';
import 'login_method.dart';

class QrTicket {
  const QrTicket({required this.key, required this.image});

  final String key;

  /// `data:image/png;base64,...`；网易云由本地生成，QQ/酷狗由上游返回。
  final String image;

  bool get isValid => key.isNotEmpty && image.isNotEmpty;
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
