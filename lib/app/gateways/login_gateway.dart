/// 登录端口的生产适配器：六种登录方式都经 [GatewayRuntime] 的独占租约执行。
///
/// 每次二维码/短信操作都先安装目标作用域（酷狗标准版与概念版各占一份凭据），
/// 成功后再把该作用域会话写回运行时；退出登录交给运行时的 suppression/epoch，
/// 不在这里直接清理全局网关，避免误伤另一版本的登录态。
library;

import '../../bridge/music_gateway.dart';
import '../../core/json.dart';
import '../../data/repositories/gateway_account_repository.dart';
import '../../domain/domain.dart';
import '../../features/accounts/domain/account_scope.dart';
import '../../features/accounts/domain/login_gateway.dart';
import '../../features/accounts/domain/login_method.dart';
import 'gateway_runtime.dart';

class BridgeLoginGateway implements LoginGateway {
  BridgeLoginGateway(this._runtime, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final GatewayRuntime _runtime;
  final DateTime Function() _clock;
  GatewayAccountRepository? _repository;
  MusicGateway? _repositoryGateway;

  /// 复用同一个仓储实例：它持有短信 60 秒限流时间戳，按请求重建会重置限流。
  /// 运行时的 FIFO 租约已经串行化对网关的访问，仓储本身无需再按请求新建。
  GatewayAccountRepository _repositoryFor(MusicGateway gateway) {
    final existing = _repository;
    if (existing != null && identical(_repositoryGateway, gateway)) {
      return existing;
    }
    final repository = GatewayAccountRepository(gateway, clock: _clock);
    _repository = repository;
    _repositoryGateway = gateway;
    return repository;
  }

  static final RegExp _qrImage = RegExp(
    '^data:image/(png|jpeg|gif|webp);base64,',
  );

  @override
  Future<Account> fetchAccount(AccountScope scope) =>
      _runtime.fetchAccount(scope);

  @override
  Future<void> logout(AccountScope scope) => _runtime.forget(scope);

  @override
  Future<QrTicket> createQr({
    required LoginMethod method,
    required String timestamp,
  }) {
    if (!method.isQr) {
      throw MusicFailure.unsupported('该登录方式不支持二维码');
    }
    final stamp = int.tryParse(timestamp) ?? _clock().millisecondsSinceEpoch;
    return _runtime.withGateway(method.scope, (gateway) async {
      if (method.provider != MusicProvider.qq) {
        final challenge = await _repositoryFor(gateway).beginQrLogin();
        return QrTicket(key: challenge.key, image: challenge.imageData);
      }
      // 仓储的 beginQrLogin 没有 channel 参数；QQ 的「微信扫码」与「QQ 扫码」
      // 只在 /login/qr/key 的 channel 上区分（Qt/src/MusicAccount.cpp:561-564），
      // 因此在适配器里按仓储同一套解析/校验重放这两步，不能静默退化成 QQ 扫码。
      final body = await gateway.raw(
        '/login/qr/key',
        params: <String, Object?>{
          'timestamp': stamp,
          'channel': method.qqChannel,
        },
        dedupe: false,
      );
      final data = asJsonMap(body['data']);
      final key = asString(data?['unikey']).isNotEmpty
          ? asString(data?['unikey'])
          : asString(body['unikey']);
      if (key.isEmpty) {
        throw const MusicFailure(
          kind: MusicFailureKind.upstreamFormat,
          message: '二维码 key 格式无效',
        );
      }
      final created = await gateway.raw(
        '/login/qr/create',
        params: <String, Object?>{
          'key': key,
          'qrimg': true,
          'timestamp': stamp,
        },
        dedupe: false,
      );
      final image = asString(asJsonMap(created['data'])?['qrimg']);
      if (!_qrImage.hasMatch(image)) {
        throw const MusicFailure(
          kind: MusicFailureKind.upstreamFormat,
          message: '二维码图片格式无效',
        );
      }
      return QrTicket(key: key, image: image);
    });
  }

  @override
  Future<QrPollResult> checkQr({
    required LoginMethod method,
    required String key,
    required String timestamp,
  }) {
    if (!method.isQr) {
      throw MusicFailure.unsupported('该登录方式不支持二维码');
    }
    if (key.isEmpty) {
      throw const MusicFailure(
        kind: MusicFailureKind.provider,
        message: '二维码标识为空，请重新生成',
      );
    }
    return _runtime.withGateway(method.scope, (gateway) async {
      final status = await _repositoryFor(gateway).pollQrLogin(key);
      final account = status.account;
      if (status.isSuccess && account != null) {
        _runtime.rememberAccountScope(method.scope, account);
        await _runtime.saveCredentials(method.scope, account);
      }
      return QrPollResult(code: status.code, message: status.message);
    });
  }

  @override
  Future<void> cancelQr({required LoginMethod method, required String key}) {
    if (!method.isQr || key.isEmpty) {
      return Future<void>.value();
    }
    return _runtime.withGateway(
      method.scope,
      (gateway) => _repositoryFor(gateway).cancelQrLogin(key),
    );
  }

  @override
  Future<void> sendSmsCode({required String phone}) => _runtime.withGateway(
        AccountScope.forProvider(MusicProvider.netease),
        (gateway) => _repositoryFor(gateway).sendCaptcha(phone),
      );

  @override
  Future<Account> loginWithSms({
    required String phone,
    required String captcha,
  }) {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    return _runtime.withGateway(scope, (gateway) async {
      final account = await _repositoryFor(gateway).loginWithCaptcha(
        phone: phone,
        captcha: captcha,
      );
      _runtime.rememberAccountScope(scope, account);
      await _runtime.saveCredentials(scope, account);
      return account;
    });
  }
}
