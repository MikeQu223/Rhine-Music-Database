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

import 'dart:async';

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

  /// 已确认过的「平台+uid → 作用域」映射；酷狗账号本身不带版本信息，
  /// 资料库适配器必须据此定位到标准版或概念版，绝不默认猜一个版本。
  final Map<String, AccountScope> _accountScopes = <String, AccountScope>{};
  final Set<String> _started = <String>{};
  final Map<String, Future<void>> _starts = <String, Future<void>>{};
  final Map<String, Future<void>> _restores = <String, Future<void>>{};

  /// 登出后的作用域；即使安全存储删除失败，也不允许在本次进程内被旧凭据复活。
  final Set<String> _suppressed = <String>{};

  /// 每次登出递增；在途的凭据恢复在应用前会比较它，避免把刚清掉的 cookie 装回。
  final Map<String, int> _epochs = <String, int>{};
  Future<void>? _disposeFuture;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// 已创建网关的作用域键；用于宿主排查是否误用了另一平台/版本。
  List<String> get scopeKeys => List<String>.unmodifiable(_gateways.keys);

  /// 已存在的网关，不会触发创建；退出或释放时可安全查询。
  MusicGateway? existingGateway(AccountScope scope) {
    final normalized = _normalize(scope);
    return _gateways[normalized.key];
  }

  /// 取得（必要时创建）该作用域的网关，不启动通道、不恢复凭据。
  MusicGateway gatewayFor(AccountScope scope) {
    _ensureAlive();
    final normalized = _normalize(scope);
    final existing = _gateways[normalized.key];
    if (existing != null) {
      return existing;
    }
    final channel = _channelFactory(normalized);
    final gateway = MusicGateway(
      channel: channel,
      provider: normalized.provider,
      edition: normalized.edition.wire,
      requestTimeout: _requestTimeout,
      log: _log,
      clock: _clock,
    );
    _channels[normalized.key] = channel;
    _gateways[normalized.key] = gateway;
    return gateway;
  }

  /// 启动通道并恢复凭据后返回网关；成功路径只启动、恢复一次。
  Future<MusicGateway> ready(AccountScope scope) async {
    final normalized = _normalize(scope);
    final gateway = gatewayFor(normalized);
    await _start(normalized, gateway);
    await _restore(normalized);
    return gateway;
  }

  /// 读取当前账号；错误语义完全沿用 [MusicGateway.account]。
  Future<Account> fetchAccount(AccountScope scope) async {
    final normalized = _normalize(scope);
    final gateway = await ready(normalized);
    final account = await gateway.account();
    _accountScopes[_accountKey(account)] = normalized;
    return account;
  }

  /// 返回该账号所属的作用域。
  ///
  /// 非酷狗平台由 provider 唯一确定；酷狗标准版与概念版共用 uid 空间但会话
  /// 完全隔离，只有本运行时亲自读取过该账号（[fetchAccount]）才返回，否则
  /// 返回 null，由调用方报错而不是猜一个版本去写错账号。
  AccountScope? scopeForAccount(Account account) {
    if (!account.provider.hasEditions) {
      return AccountScope.forProvider(account.provider);
    }
    return _accountScopes[_accountKey(account)];
  }

  /// 记录账号与作用域的对应关系；登录适配器在写入凭据前调用。
  void rememberAccountScope(AccountScope scope, Account account) {
    final normalized = _normalize(scope);
    if (normalized.provider != account.provider) {
      throw const MusicFailure(
        kind: MusicFailureKind.provider,
        message: '账号平台与作用域不一致',
      );
    }
    _accountScopes[_accountKey(account)] = normalized;
  }

  /// 登录成功后把会话写入安全存储；未登录或没有可用凭据时跳过。
  ///
  /// 只使用已经创建的网关：调用方必须先 [ready] 过，否则会创建一条永远不启动
  /// 的通道。QQ 的 `qqmusic_session` cookie 由桥接响应（Set-Cookie / body.cookie）
  /// 写入 [MusicGateway.cookies]，因此这里不自行合成凭据。
  Future<void> saveCredentials(AccountScope scope, Account account) async {
    _ensureAlive();
    final normalized = _normalize(scope);
    if (normalized.provider != account.provider) {
      throw const MusicFailure(
        kind: MusicFailureKind.provider,
        message: '账号平台与作用域不一致',
      );
    }
    if (!account.isSignedIn) {
      _log?.call('credential.skip-unsigned ' + normalized.key);
      return;
    }
    final gateway = _gateways[normalized.key];
    if (gateway == null) {
      _log?.call('credential.skip-unready ' + normalized.key);
      return;
    }
    final record = CredentialRecord(
      provider: normalized.provider,
      edition: normalized.edition.wire,
      uid: account.uid,
      cookies: gateway.cookies,
      qqSessions: gateway.qqSessions,
      kugouCredential: gateway.currentKugouCredential,
      updatedAt: _now(),
    );
    if (!record.hasLogin) {
      _log?.call('credential.skip-empty ' + normalized.key);
      return;
    }
    try {
      await _credentials.write(record);
      _suppressed.remove(normalized.key);
      _accountScopes[_accountKey(account)] = normalized;
    } catch (error) {
      _log?.call('credential.write-failed ' + normalized.key + ' ' + error.toString());
    }
  }

  /// 退出登录：清空该作用域的会话与安全存储凭据，其他作用域不受影响。
  ///
  /// 先递增 epoch 再清会话，最后才删除凭据；删除失败会保留抑制标记并抛出，
  /// 避免下一次 [ready] 用残留记录把用户静默登录回去。
  Future<void> forget(AccountScope scope) async {
    _ensureAlive();
    final normalized = _normalize(scope);
    _epochs[normalized.key] = (_epochs[normalized.key] ?? 0) + 1;
    _suppressed.add(normalized.key);
    _restores.remove(normalized.key);
    _gateways[normalized.key]?.clearSession(reason: '退出登录');
    try {
      await _credentials.delete(normalized.provider, edition: normalized.edition.wire);
    } catch (error) {
      _log?.call('credential.delete-failed ' + normalized.key + ' ' + error.toString());
      rethrow;
    }
  }

  /// 释放所有网关并关闭本运行时创建的通道；并发调用共享同一个 Future。
  Future<void> dispose() => _disposeFuture ??= _disposeOnce();

  Future<void> _disposeOnce() async {
    _disposed = true;
    for (final key in _gateways.keys) {
      _epochs[key] = (_epochs[key] ?? 0) + 1;
    }
    final gateways = List<MusicGateway>.of(_gateways.values);
    final channels = List<BridgeChannel>.of(_channels.values);
    _gateways.clear();
    _channels.clear();
    _accountScopes.clear();
    _started.clear();
    _starts.clear();
    _restores.clear();
    for (var i = 0; i < gateways.length; i++) {
      final gateway = gateways[i];
      try {
        // MusicGateway.dispose 内部已经关闭自己的通道，不能重复 close。
        await gateway.dispose();
      } catch (error) {
        _log?.call('gateway.dispose-failed ' + error.toString());
        if (i < channels.length) {
          try {
            await channels[i].close();
          } catch (closeError) {
            _log?.call('channel.close-failed ' + closeError.toString());
          }
        }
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
    final completer = Completer<void>();
    // 先登记 Future 再启动，同步抛错时失败态不会滞留在表里。
    _starts[scope.key] = completer.future;
    Future<void>.sync(gateway.start).then<void>(
      (_) {
        _started.add(scope.key);
        _removeStart(scope.key, completer.future);
        completer.complete();
      },
      onError: (Object error, StackTrace stack) {
        _removeStart(scope.key, completer.future);
        completer.completeError(error, stack);
      },
    );
    return completer.future;
  }

  void _removeStart(String key, Future<void> future) {
    if (identical(_starts[key], future)) {
      _starts.remove(key);
    }
  }

  Future<void> _restore(AccountScope scope) {
    final inflight = _restores[scope.key];
    if (inflight != null) {
      return inflight;
    }
    final completer = Completer<void>();
    _restores[scope.key] = completer.future;
    _restoreOnce(scope).then<void>(
      (_) {
        // 成功路径保留 memo，避免每次 ready 都重复读取安全存储。
        completer.complete();
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_restores[scope.key], completer.future)) {
          _restores.remove(scope.key);
        }
        _log?.call('credential.restore-failed ' + scope.key + ' ' + error.toString());
        completer.complete();
      },
    );
    return completer.future;
  }

  Future<void> _restoreOnce(AccountScope scope) async {
    if (!scope.supportsLogin || _suppressed.contains(scope.key)) {
      return;
    }
    final epoch = _epochs[scope.key] ?? 0;
    final record = await _credentials.read(scope.provider, edition: scope.edition.wire);
    if (record == null || !record.hasLogin) {
      return;
    }
    if (record.edition != scope.edition.wire) {
      _log?.call('credential.edition-mismatch ' + scope.key + ' ' + record.edition);
      return;
    }
    // 读取期间可能已经登出或释放：此时绝不能再把旧 cookie 装回网关。
    if (_disposed ||
        _suppressed.contains(scope.key) ||
        (_epochs[scope.key] ?? 0) != epoch) {
      return;
    }
    final gateway = gatewayFor(scope);
    gateway.restoreCookies(record.cookies, qqSessions: record.qqSessions);
    final kugou = record.kugouCredential;
    if (kugou != null) {
      gateway.restoreKugouCredential(record.edition, kugou);
    }
  }

  AccountScope _normalize(AccountScope scope) => scope.provider.hasEditions
      ? scope
      : AccountScope.forProvider(scope.provider);

  String _accountKey(Account account) => account.provider.wire + ':' + account.uid;

  DateTime _now() => (_clock ?? DateTime.now)();

  void _ensureAlive() {
    if (_disposed) {
      throw StateError('账号运行时已释放');
    }
  }
}
