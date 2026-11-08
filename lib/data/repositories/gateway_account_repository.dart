/// 账号仓储实现：二维码/短信登录、安全存储恢复与退出。
library;

import 'dart:async';

import '../../bridge/music_gateway.dart';
import '../../core/json.dart';
import '../../domain/models/account.dart';
import '../../domain/music_failure.dart';
import '../../domain/provider.dart';
import '../../domain/repositories/account_repository.dart';
import '../credential_store.dart';

/// 一次账号操作绑定的来源与酷狗版本。
///
/// 恢复、持久化与退出都必须以**发起时**的作用域为准：`await` 期间用户可以切换
/// 来源或版本，迟到的结果不得写进新作用域，更不得删除另一个账号的凭据。
class _AccountScope {
  const _AccountScope(this.provider, this.edition);

  final MusicProvider provider;
  final String edition;

  /// 仅用于脱敏日志；不含 uid/cookie/token。
  String get label => provider.wire + '/' + edition;

  @override
  bool operator ==(Object other) =>
      other is _AccountScope && other.provider == provider && other.edition == edition;

  @override
  int get hashCode => Object.hash(provider, edition);
}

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

  /// 账号操作代际：restore/login/logout 每次发起都递增。
  ///
  /// 只有代际与作用域都未变化的异步结果才允许写 cookie 或删除凭据；后发起的
  /// 操作取代更早的在途操作，避免「启动恢复」覆盖切换后的账号或误删其凭据。
  int _epoch = 0;

  /// 安全存储写/删的串行队列：登录写盘与退出删除必须按发起顺序落盘，
  /// 否则「删除先完成、在途写入后完成」会把刚退出的记录又写回去。
  Future<void> _storeTail = Future<void>.value();

  MusicProvider get _provider => _gateway.provider;

  _AccountScope get _scope => _AccountScope(_gateway.provider, _gateway.edition);

  bool _isCurrent(int epoch, _AccountScope scope) => epoch == _epoch && scope == _scope;

  /// 把一次存储变更排到队尾；前序操作失败也继续执行，错误由调用方捕获。
  Future<void> _serializeStore(Future<void> Function() action) async {
    final previous = _storeTail;
    final gate = Completer<void>();
    _storeTail = gate.future;
    await previous;
    try {
      await action();
    } finally {
      gate.complete();
    }
  }

  /// 从安全存储恢复登录态。
  ///
  /// 读取期间作用域或代际变化时返回 `null` 且不写任何状态；只有上游明确
  /// `auth-expired`/`login-expired` 才清除**本请求作用域**的会话与凭据，
  /// 网络超时、断网、取消、上游格式错误一律保留仍然有效的安全凭据。
  @override
  Future<Account?> restore() async {
    final store = _credentials;
    if (store == null) {
      return null;
    }
    final epoch = ++_epoch;
    final scope = _scope;
    CredentialRecord? record;
    try {
      record = await store.read(scope.provider, edition: scope.edition);
    } catch (error) {
      // 安全存储读取失败不等于「没有登录态」：保留已有记录，让上层提示可重试，
      // 绝不因为一次读失败就清掉仍然有效的凭据。
      if (_isCurrent(epoch, scope)) {
        _log?.call('credential.restore.read-failed ' + scope.label + ' ' + _describe(error));
      } else {
        _log?.call('credential.restore.superseded ' + scope.label);
      }
      return null;
    }
    if (!_isCurrent(epoch, scope)) {
      _log?.call('credential.restore.superseded ' + scope.label);
      return null;
    }
    if (record == null) {
      return null;
    }
    if (record.provider != scope.provider || record.edition != scope.edition) {
      // 存储按 provider+edition 取记录；来源键不一致说明槽位串台，宁可不恢复也不跨账号/跨版本吸收。
      _log?.call('credential.restore.mismatch ' + scope.label);
      return null;
    }
    if (!record.hasLogin) {
      _log?.call('credential.restore.empty ' + scope.label);
      return null;
    }
    _gateway.restoreCookies(record.cookies, qqSessions: record.qqSessions);
    final kugou = record.kugouCredential;
    if (kugou != null) {
      // 写入发起时的 edition 桶，避免把凭据塞进切换后的版本桶。
      _gateway.restoreKugouCredential(scope.edition, kugou);
    }
    try {
      final account = await _gateway.account();
      if (!_isCurrent(epoch, scope)) {
        _log?.call('credential.restore.superseded ' + scope.label);
        return null;
      }
      return account;
    } on MusicFailure catch (failure) {
      return _handleRestoreFailure(epoch, scope, failure);
    } catch (error) {
      // 非分类异常（解析、实现缺陷等）不是凭据失效的证据：保留安全存储记录。
      _log?.call('credential.restore.kept ' + scope.label + ' ' + _describe(error));
      return null;
    }
  }

  Future<Account?> _handleRestoreFailure(
    int epoch,
    _AccountScope scope,
    MusicFailure failure,
  ) async {
    final detail = scope.label + ' ' + _describe(failure);
    if (!_isCurrent(epoch, scope)) {
      // 切换/退出之后才回来的失败：不得清会话，也不得删除新账号的凭据。
      _log?.call('credential.restore.superseded ' + detail);
      return null;
    }
    if (!failure.isAuthExpired) {
      // 网络超时/断网/取消/worker 或 runtime 退出/上游格式/风控/限流都不是凭据失效。
      _log?.call('credential.restore.kept ' + detail);
      return null;
    }
    // 只有明确未登录/凭据过期才清理本请求作用域：作废在途请求并删除该槽位。
    _log?.call('credential.restore.invalid ' + detail);
    _gateway.clearSession(reason: '登录凭据已失效');
    await _deleteScoped(scope);
    return null;
  }

  /// 只删除指定作用域的凭据；失败只记录分类，避免恢复流程抛异常。
  Future<void> _deleteScoped(_AccountScope scope) async {
    final store = _credentials;
    if (store == null) {
      return;
    }
    try {
      await _serializeStore(
        () => store.delete(scope.provider, edition: scope.edition),
      );
    } catch (error) {
      _log?.call('credential.delete-failed ' + scope.label + ' ' + _describe(error));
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
      if (!RegExp('^data:image/(png|jpeg|gif|webp);base64,').hasMatch(image)) {
        throw const MusicFailure(
          kind: MusicFailureKind.upstreamFormat,
          message: '二维码图片格式无效',
        );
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
      // 授权成功即开始建立新登录态：作废更早的在途恢复，避免其迟到失败清掉本次会话。
      final epoch = ++_epoch;
      final scope = _scope;
      // 清掉所有旧 pending；迟到响应因 pending 已移除而不会再吸收其 Set-Cookie。
      _gateway.cancelAll('新的登录已发起');
      final account = await _gateway.account();
      await _persist(account, epoch: epoch, scope: scope);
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
    // 用户已发起登录：旧的在途恢复立即过期，迟到结果不得清掉新会话。
    final epoch = ++_epoch;
    final scope = _scope;
    // 清掉所有旧 pending；迟到响应因 pending 已移除而不会再吸收其 Set-Cookie。
    _gateway.cancelAll('新的登录已发起');
    await _gateway.raw(
      '/login/cellphone',
      params: <String, Object?>{'phone': phone, 'captcha': captcha, 'countrycode': '86'},
      dedupe: false,
    );
    final account = await _gateway.account();
    await _persist(account, epoch: epoch, scope: scope);
    return account;
  }

  /// 退出登录：作废在途请求，并只删除**发起时**作用域的凭据。
  ///
  /// 先删安全存储、成功后再清内存会话：删除失败时保留内存会话并向调用方
  /// 抛错，避免出现「本机已登出、磁盘记录仍在 → 下次启动静默复活」的半登出
  /// 状态（无跨存储事务，进程在两步之间死亡时仍由进程退出清掉内存态）。
  @override
  Future<void> logout() async {
    final scope = _scope;
    // 退出是账号操作的终点：递增代际，任何在途 restore/login 的迟到结果都作废。
    ++_epoch;
    final store = _credentials;
    if (store != null) {
      try {
        // 排在进行中的登录写盘之后：删除完成时磁盘上不会再有本次登录的旧记录。
        await _serializeStore(
          () => store.delete(scope.provider, edition: scope.edition),
        );
      } catch (error) {
        _log?.call('credential.delete-failed ' + scope.label + ' ' + _describe(error));
        rethrow;
      }
    }
    _gateway.clearSession();
  }

  Future<void> _persist(
    Account account, {
    required int epoch,
    required _AccountScope scope,
  }) async {
    final store = _credentials;
    if (store == null) {
      return;
    }
    if (!_isCurrent(epoch, scope)) {
      // 登录期间又发生了切换/恢复/退出：按「最后发起的操作生效」，放弃这次写入。
      _log?.call('credential.write-skipped ' + scope.label + ' reason=superseded');
      return;
    }
    if (account.provider != scope.provider) {
      _log?.call('credential.write-skipped ' + scope.label + ' reason=scope-mismatch');
      return;
    }
    if (account.uid.isEmpty) {
      _log?.call('credential.write-skipped ' + scope.label + ' reason=empty-uid');
      return;
    }
    // 快照必须在 await 之前同步取得，避免写入期间会话变化导致跨作用域混合。
    final record = CredentialRecord(
      provider: scope.provider,
      edition: scope.edition,
      uid: account.uid,
      cookies: _gateway.cookies,
      qqSessions: _gateway.qqSessions,
      kugouCredential: _gateway.currentKugouCredential,
      updatedAt: _clock(),
    );
    try {
      await _serializeStore(() => store.write(record));
    } catch (error) {
      // 安全存储不可用时保持本次登录可用，但明确记录未持久化（不输出异常正文）。
      _log?.call('credential.write-failed ' + scope.label + ' ' + _describe(error));
    }
  }

  /// 日志只允许出现分类与编号：异常正文可能包含 cookie/令牌，绝不外泄。
  static String _describe(Object error) {
    if (error is MusicFailure) {
      final code = error.code;
      return code == null ? error.kind.wire : error.kind.wire + '/' + code.toString();
    }
    return error.runtimeType.toString();
  }
}
