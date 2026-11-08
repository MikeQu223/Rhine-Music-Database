/// 账号仓储实现：二维码/短信登录、安全存储恢复与退出。
library;

import '../../bridge/music_gateway.dart';
import '../../core/json.dart';
import '../../domain/models/account.dart';
import '../../domain/music_failure.dart';
import '../../domain/provider.dart';
import '../../domain/repositories/account_repository.dart';
import '../credential_store.dart';

class GatewayAccountRepository implements AccountRepository {
  GatewayAccountRepository(
    this._gateway, {
    CredentialStore? credentials,
    void Function(String message)? log,
    DateTime Function()? clock,
  })  : _credentials = credentials,
        _log = log,
        _clock = clock ?? DateTime.now;

  final MusicGateway _gateway;
  final CredentialStore? _credentials;
  final void Function(String message)? _log;
  final DateTime Function() _clock;

  DateTime? _lastCaptchaAt;

  MusicProvider get _provider => _gateway.provider;

  @override
  Future<Account?> restore() async {
    final store = _credentials;
    if (store == null) {
      return null;
    }
    final record = await store.read(_provider, edition: _gateway.edition);
    if (record == null || !record.hasLogin) {
      return null;
    }
    _gateway.restoreCookies(record.cookies, qqSessions: record.qqSessions);
    final kugou = record.kugouCredential;
    if (kugou != null) {
      _gateway.restoreKugouCredential(record.edition, kugou);
    }
    try {
      return await _gateway.account();
    } on MusicFailure catch (error) {
      // 仅确定失效才删凭据；离线/超时保留，等待下次启动重试。
      if (error.isAuthExpired) {
        _log?.call('credential.invalid ' + error.toString());
        await logout();
      } else {
        _log?.call('credential.restore-failed ' + error.toString());
      }
      return null;
    } catch (error) {
      _log?.call('credential.restore-failed ' + error.toString());
      return null;
    }
  }

  @override
  Future<Account> load() => _gateway.account();

  @override
  Future<QrLoginChallenge> beginQrLogin() async {
    final timestamp = _clock().millisecondsSinceEpoch;
    final body = await _gateway.raw(
      '/login/qr/key',
      params: <String, Object?>{'timestamp': timestamp},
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
    var image = '';
    if (_provider != MusicProvider.netease) {
      final created = await _gateway.raw(
        '/login/qr/create',
        params: <String, Object?>{'key': key, 'qrimg': true, 'timestamp': timestamp},
        dedupe: false,
      );
      final createData = asJsonMap(created['data']);
      image = asString(createData?['qrimg']);
      // 酷狗适配器返回裸 base64，QQ 返回完整 data URL；两种都接受。
      if (!RegExp('^data:image/(png|jpeg|gif|webp);base64,').hasMatch(image) &&
          !RegExp(r'^[A-Za-z0-9+/=\s]+$').hasMatch(image)) {
        throw const MusicFailure(
          kind: MusicFailureKind.upstreamFormat,
          message: '二维码图片格式无效',
        );
      }
      if (image.isNotEmpty && !image.startsWith('data:')) {
        image = 'data:image/png;base64,' + image;
      }
    }
    return QrLoginChallenge(provider: _provider, key: key, imageData: image);
  }

  @override
  Future<QrLoginStatus> pollQrLogin(String key) async {
    final timestamp = _clock().millisecondsSinceEpoch;
    final body = await _gateway.raw(
      '/login/qr/check',
      params: <String, Object?>{'key': key, 'timestamp': timestamp},
      allowedCodes: const <int>{800, 801, 802, 803},
      dedupe: false,
    );
    final code = asInt(body['code'], 800);
    final message = asString(body['message']).isNotEmpty
        ? asString(body['message'])
        : asString(body['msg'], '二维码状态未知');
    if (code == 803) {
      final account = await _gateway.account();
      await _persist(account);
      return QrLoginStatus(code: code, message: message, account: account);
    }
    return QrLoginStatus(code: code, message: message);
  }

  @override
  Future<void> cancelQrLogin(String key) async {
    try {
      await _gateway.raw(
        '/login/qr/cancel',
        params: <String, Object?>{'key': key, 'timestamp': _clock().millisecondsSinceEpoch},
        dedupe: false,
      );
    } on MusicFailure {
      // 取消失败不阻塞返回；本地轮询由上层停止。
    }
  }

  @override
  Future<void> sendCaptcha(String phone) async {
    if (!RegExp(r'^1[0-9]{10}$').hasMatch(phone)) {
      throw const MusicFailure(
        kind: MusicFailureKind.provider,
        message: '手机号格式不正确',
      );
    }
    final now = _clock();
    final last = _lastCaptchaAt;
    if (last != null && now.difference(last).inSeconds < 60) {
      throw const MusicFailure(
        kind: MusicFailureKind.rateLimited,
        message: '验证码发送过于频繁，请稍后再试',
        retryable: true,
      );
    }
    await _gateway.raw(
      '/captcha/sent',
      params: <String, Object?>{'phone': phone, 'ctcode': '86'},
      dedupe: false,
    );
    _lastCaptchaAt = now;
  }

  @override
  Future<Account> loginWithCaptcha({required String phone, required String captcha}) async {
    if (!RegExp(r'^1[0-9]{10}$').hasMatch(phone)) {
      throw const MusicFailure(kind: MusicFailureKind.provider, message: '手机号格式不正确');
    }
    if (!RegExp(r'^[0-9]{4,8}$').hasMatch(captcha)) {
      throw const MusicFailure(kind: MusicFailureKind.provider, message: '验证码格式不正确');
    }
    await _gateway.raw(
      '/login/cellphone',
      params: <String, Object?>{'phone': phone, 'captcha': captcha, 'countrycode': '86'},
      dedupe: false,
    );
    final account = await _gateway.account();
    await _persist(account);
    return account;
  }

  @override
  Future<void> logout() async {
    _gateway.clearSession();
    await _credentials?.delete(_provider, edition: _gateway.edition);
  }

  Future<void> _persist(Account account) async {
    final store = _credentials;
    if (store == null) {
      return;
    }
    try {
      await store.write(CredentialRecord(
        provider: _provider,
        edition: _gateway.edition,
        uid: account.uid,
        cookies: _gateway.cookies,
        qqSessions: _gateway.qqSessions,
        kugouCredential: _gateway.currentKugouCredential,
        updatedAt: _clock(),
      ));
    } catch (error) {
      // 安全存储不可用时保持本次登录可用，但明确记录未持久化。
      _log?.call('credential.write-failed ' + error.toString());
    }
  }
}
