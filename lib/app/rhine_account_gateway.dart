import '../bridge/music_gateway.dart';
import '../domain/domain.dart';
import '../features/accounts/accounts.dart';

/// 账号能力不可用时的明确异常；不返回伪造的登录状态。
class AccountGatewayUnavailable implements Exception {
  const AccountGatewayUnavailable(this.message);

  final String message;

  @override
  String toString() => 'AccountGatewayUnavailable: $message';
}

/// 组合根默认账号网关：Node 桥接未启动前，任何账号操作都明确失败。
class UnavailableAccountGateway implements LoginGateway {
  const UnavailableAccountGateway({
    this.reason = '账号网关未接入（等待 Node 桥接启动与登录路由）',
  });

  final String reason;

  Never _unavailable() => throw AccountGatewayUnavailable(reason);

  @override
  Future<Account> fetchAccount(AccountScope scope) async => _unavailable();

  @override
  Future<void> logout(AccountScope scope) async => _unavailable();

  @override
  Future<QrTicket> createQr({
    required LoginMethod method,
    required String timestamp,
  }) async =>
      _unavailable();

  @override
  Future<QrPollResult> checkQr({
    required LoginMethod method,
    required String key,
    required String timestamp,
  }) async =>
      _unavailable();

  @override
  Future<void> cancelQr({
    required LoginMethod method,
    required String key,
  }) async =>
      _unavailable();

  @override
  Future<void> sendSmsCode({required String phone}) async => _unavailable();

  @override
  Future<Account> loginWithSms({
    required String phone,
    required String captcha,
  }) async =>
      _unavailable();
}

/// 只实现 [AccountGateway] 的桥接适配：读取当前账号或退出登录。
///
/// 二维码/短信登录仍未接线，因此不实现 [LoginGateway]；组合根保持
/// [UnavailableLoginGateway] 作为默认登录入口。
class BridgeAccountGateway implements AccountGateway {
  BridgeAccountGateway({required MusicGateway gateway}) : _gateway = gateway;

  final MusicGateway _gateway;

  @override
  Future<Account> fetchAccount(AccountScope scope) {
    _ensureScope(scope);
    return _gateway.account();
  }

  @override
  Future<void> logout(AccountScope scope) async {
    _ensureScope(scope);
    _gateway.clearSession(reason: '退出登录');
  }

  void _ensureScope(AccountScope scope) {
    if (scope.provider != _gateway.provider) {
      throw const AccountGatewayUnavailable('账号平台与当前 Node 网关不一致');
    }
    if (scope.isKugou && scope.edition.wire != _gateway.edition) {
      throw const AccountGatewayUnavailable('酷狗版本与当前 Node 网关不一致');
    }
  }
}
