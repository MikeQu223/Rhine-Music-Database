/// 账号作用域运行时：每个 [AccountScope] 独占一个 [MusicGateway] 与一条桥接通道。
///
/// [MusicGateway] 在构造时订阅通道，并用自增 `id` 匹配响应；两个网关共用一条
/// 通道会互相消费对方的响应（两者都从 id=1 开始）。因此 [ScopeChannelFactory]
/// 必须为每个作用域返回一条新通道，本运行时按 [AccountScope.key] 缓存网关，
/// 保证酷狗标准版与概念版的会话、凭据和缓存互不串用。
///
/// 凭据只经 [CredentialStore]（平台安全存储）恢复与写入：恢复失败只记录日志，
/// 绝不删除仍可能有效的凭据，也不会回退到内存实现。
library;

import '../../bridge/bridge_types.dart';
import '../../bridge/music_gateway.dart';
import '../../data/credential_store.dart';
import '../../domain/domain.dart';
import '../../features/accounts/domain/account_scope.dart';

/// 为单个账号作用域创建一条独立通道；实现必须每次返回新实例。
typedef ScopeChannelFactory = BridgeChannel Function(AccountScope scope);

/// 按作用域隔离的网关与凭据运行时。
class GatewayRuntime {
  GatewayRuntime({
    required ScopeChannelFactory channelFactory,
    required CredentialStore credentials,
    Duration requestTimeout = const Duration(seconds: 30),
    void Function(String message)? log,
    DateTime Function()? clock,
  })  : _channelFactory = channelFactory,
        _credentials = credentials,
        _requestTimeout = requestTimeout,
        _log = log,
        _clock = clock;

  final ScopeChannelFactory _channelFactory;
  final CredentialStore _credentials;
  final Duration _requestTimeout;
  final void Function(String message)? _log;
  final DateTime Function()? _clock;

  final Map<String, MusicGateway> _gateways = <String, MusicGateway>{};
  final Map<String, BridgeChannel> _channels = <String, BridgeChannel>{};
  final Set<String> _started = <String>{};
  final Map<String, Future<void>> _starts = <String, Future<void>>{};
  final Map<String, Future<void>> _restores = <String, Future<void>>{};
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// 已创建网关的作用域键；用于宿主排查是否误用了另一平台/版本。
  List<String> get scopeKeys => List<String>.unmodifiable(_gateways.keys);

  /// 已存在的网关，不会触发创建；退出或释放时可安全查询。
  MusicGateway? existingGateway(AccountScope scope) => _gateways[scope.key];

  /// 取得（必要时创建）该作用域的网关，不启动通道、不恢复凭据。
  MusicGateway gatewayFor(AccountScope scope) {
    _ensureAlive();
    final existing = _gateways[scope.key];
    if (existing != null) {
      return existing;
    }
    final channel = _channelFactory(scope);
    final gateway = MusicGateway(
      channel: channel,
      provider: scope.provider,
      edition: scope.edition.wire,
      requestTimeout: _requestTimeout,
      log: _log,
      clock: _clock,
    );
    _channels[scope.key] = channel;
    _gateways[scope.key] = gateway;
    return gateway;
  }

  /// 启动通道并恢复凭据后返回网关；同一作用域只启动、恢复一次。
  Future<MusicGateway> ready(AccountScope scope) async {
    final gateway = gatewayFor(scope);
    await _start(scope, gateway);
    await _restore(scope);
    return gateway;
  }

  /// 读取当前账号；错误语义完全沿用 [MusicGateway.account]。
  Future<Account> fetchAccount(AccountScope scope) async {
    final gateway = await ready(scope);
    return gateway.account();
  }

  /// 登录成功后把会话写入安全存储；未登录或没有可用凭据时跳过。
  Future<void> saveCredentials(AccountScope scope, Account account) async {
    _ensureAlive();
    if (!account.isSignedIn) {
      _log?.call('credential.skip-unsigned ' + scope.key);
      return;
    }
    final gateway = gatewayFor(scope);
    final record = CredentialRecord(
      provider: scope.provider,
      edition: scope.edition.wire,
      uid: account.uid,
      cookies: gateway.cookies,
      qqSessions: gateway.qqSessions,
      kugouCredential: gateway.currentKugouCredential,
      updatedAt: _now(),
    );
    if (!record.hasLogin) {
      _log?.call('credential.skip-empty ' + scope.key);
      return;
    }
    try {
      await _credentials.write(record);
    } catch (error) {
      _log?.call('credential.write-failed ' + scope.key + ' ' + error.toString());
    }
  }

  /// 退出登录：清空该作用域的会话与安全存储凭据，其他作用域不受影响。
  Future<void> forget(AccountScope scope) async {
    _ensureAlive();
    _gateways[scope.key]?.clearSession(reason: '退出登录');
    _restores.remove(scope.key);
    try {
      await _credentials.delete(scope.provider, edition: scope.edition.wire);
    } catch (error) {
      _log?.call('credential.delete-failed ' + scope.key + ' ' + error.toString());
      rethrow;
    }
  }

  /// 释放所有网关并关闭本运行时创建的通道。
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    final gateways = List<MusicGateway>.of(_gateways.values);
    final channels = List<BridgeChannel>.of(_channels.values);
    _gateways.clear();
    _channels.clear();
    _started.clear();
    _starts.clear();
    _restores.clear();
    for (final gateway in gateways) {
      try {
        await gateway.dispose();
      } catch (error) {
        _log?.call('gateway.dispose-failed ' + error.toString());
      }
    }
    for (final channel in channels) {
      try {
        await channel.close();
      } catch (error) {
        _log?.call('channel.close-failed ' + error.toString());
      }
    }
  }

  Future<void> _start(AccountScope scope, MusicGateway gateway) {
    if (_started.contains(scope.key)) {
      return Future<void>.value();
    }
    final inflight = _starts[scope.key];
    if (inflight != null) {
      return inflight;
    }
    final future = _startOnce(scope, gateway);
    _starts[scope.key] = future;
    return future;
  }

  Future<void> _startOnce(AccountScope scope, MusicGateway gateway) async {
    try {
      await gateway.start();
      _started.add(scope.key);
    } finally {
      // 成功时也移除：已启动状态由 _started 表达，失败则允许下次重试。
      _starts.remove(scope.key);
    }
  }

  Future<void> _restore(AccountScope scope) {
    final inflight = _restores[scope.key];
    if (inflight != null) {
      return inflight;
    }
    final future = _restoreOnce(scope);
    _restores[scope.key] = future;
    return future;
  }

  Future<void> _restoreOnce(AccountScope scope) async {
    if (!scope.supportsLogin) {
      return;
    }
    try {
      final record = await _credentials.read(scope.provider, edition: scope.edition.wire);
      if (record == null || !record.hasLogin) {
        return;
      }
      if (record.edition != scope.edition.wire) {
        _log?.call('credential.edition-mismatch ' + scope.key + ' ' + record.edition);
        return;
      }
      final gateway = gatewayFor(scope);
      gateway.restoreCookies(record.cookies, qqSessions: record.qqSessions);
      final kugou = record.kugouCredential;
      if (kugou != null) {
        gateway.restoreKugouCredential(record.edition, kugou);
      }
    } catch (error) {
      _log?.call('credential.restore-failed ' + scope.key + ' ' + error.toString());
      // 安全存储临时不可用不应导致后续永远不再尝试。
      _restores.remove(scope.key);
    }
  }

  DateTime _now() => (_clock ?? DateTime.now)();

  void _ensureAlive() {
    if (_disposed) {
      throw StateError('账号运行时已释放');
    }
  }
}
