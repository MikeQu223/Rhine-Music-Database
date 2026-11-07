/// 账号仓储：二维码/短信登录、恢复与退出；不直接接触持久化实现。
library;

import '../models/account.dart';
import '../provider.dart';

class QrLoginChallenge {
  const QrLoginChallenge({
    required this.provider,
    required this.key,
    this.imageData = '',
  });

  final MusicProvider provider;
  final String key;

  /// QQ/酷狗返回 data:image/...;base64,...；网易云为空，由宿主本地渲染二维码。
  final String imageData;
}

class QrLoginStatus {
  const QrLoginStatus({
    required this.code,
    required this.message,
    this.account,
  });

  /// 800 过期、801 等待扫码、802 已扫描待确认、803 成功。
  final int code;
  final String message;
  final Account? account;

  bool get isSuccess => code == 803 && account != null;

  bool get isExpired => code == 800;
}

abstract class AccountRepository {
  /// 从安全存储恢复登录态；无凭据或凭据失效返回 null。
  Future<Account?> restore();

  Future<Account> load();

  Future<QrLoginChallenge> beginQrLogin();

  Future<QrLoginStatus> pollQrLogin(String key);

  Future<void> cancelQrLogin(String key);

  Future<void> sendCaptcha(String phone);

  Future<Account> loginWithCaptcha({required String phone, required String captcha});

  Future<void> logout();
}
