/// 账号作用域运行时：一条物理桥接通道 + 一个 [MusicGateway]，按租约串行访问。
///
/// [MusicGateway] 在构造时订阅通道，并用自增 `id` 匹配响应；两个网关共用一条
/// 通道会互相消费对方的响应（两者都从 id=1 开始）。因此这里只保留**一个**网关，
/// 所有调用都必须经过 [withGateway] 的 FIFO 异步租约：租约持有期间才把网关切换到
/// 目标作用域，并覆盖 action 内的全部 `await`，调用结束前不会切给别的账号。
///
/// 每处理完一个租约，就把该作用域的 cookie / QQ 会话 / 酷狗凭据快照存入内存；
/// 切换到另一个作用域时先清空全局会话，再装入目标快照，保证标准版与概念版、
/// 网易云与 QQ 的登录态互不串用。凭据只经 [CredentialStore] 恢复与写入：
/// 恢复失败只记录日志并允许下次重试，绝不删除仍可能有效的凭据。
library;

import 'dart:async';
import 'dart:convert';

import '../../bridge/bridge_coordinator.dart';
import '../../bridge/bridge_types.dart';
import '../../bridge/music_gateway.dart';
import '../../data/credential_store.dart';
import '../../domain/domain.dart';
import '../../features/accounts/domain/account_scope.dart';

/// 按账号作用域串行复用同一个网关与凭据存储。
class GatewayRuntime {
  GatewayRuntime({
    required BridgeChannel channel,
    required CredentialStore credentials,
    Future<void> Function(KugouEdition edition)? onEditionChanged,
    void Function(BridgeHealth health, String detail)? onHealth,
    Duration requestTimeout = const Duration(seconds: 30),
    void Function(String message)? log,
    DateTime Function()? clock,
  })  : _channel = channel,
        _credentials = credentials,
        _onEditionChanged = onEditionChanged,
        _onHealth = onHealth,
        _requestTimeout = requestTimeout,
        _log = log,
        _clock = clock;

  final BridgeChannel _channel;
  final CredentialStore _credentials;
  final Future<void> Function(KugouEdition edition)? _onEditionChanged;
  final void Function(BridgeHealth health, String detail)? _onHealth;
  final Duration _requestTimeout;
  final void Function(String message)? _log;
  final DateTime Function()? _clock;

  MusicGateway? _gateway;
  BridgeCoordinator? _coordinator;
  Future<void>? _startFuture;
  bool _started = false;

  /// 已确认过的「平台+uid → 作用域」映射；酷狗账号本身不带版本信息，
  /// 资料库适配器必须据此定位到标准版或概念版，绝不默认猜一个版本。
  final Map<String, Map<String, AccountScope>> _accountScopes =
      <String, Map<String, AccountScope>>{};

  /// 作用域最近一次确认的 uid；写回旋转后的 cookie 时 CredentialRecord 需要它。
  final Map<String, String> _scopeUids = <String, String>{};

  /// 已写入安全存储的快照摘要；只有 cookie/QQ/酷狗凭据真正变化才重写。
  final Map<String, String> _persistedDigests = <String, String>{};

  /// 本进程内出现过的全部作用域键（含已登出），用于诊断串台。
  final Set<String> _known = <String>{};

  /// 每个作用域最近一次租约结束时的会话快照；轮换变化时由 [_persistRotated]
  /// 写回安全存储。
  final Map<String, _ScopeSnapshot> _snapshots = <String, _ScopeSnapshot>{};

  /// 已经处理过安全存储的作用域；读失败时故意不加入，下一次租约重试。
  final Set<String> _restoreSettled = <String>{};

  /// 登出后的作用域；即使安全存储删除失败，也不允许在本次进程内被旧凭据复活。
  final Set<String> _suppressed = <String>{};

  /// 每次登出递增；排队中的旧租约在真正执行前会比较它，避免迟到操作复活会话。
  final Map<String, int> _epochs = <String, int>{};

  final List<_QueuedLease> _queue = <_QueuedLease>[];
  _QueuedLease? _active;
  Future<void>? _drainFuture;
  bool _draining = false;
  Future<void>? _disposeFuture;
  bool _disposed = false;

  /// 当前会话实际安装到网关上的作用域键；null 表示尚未安装或刚被登出清空。
  String? _installedKey;

  /// 桥接 worker 当前的酷狗版本；null 表示尚未与通道对齐，首次安装必须通知。
  String? _installedEdition;

  /// 租约内嵌套调用的标记；同一作用域允许直接复用，不同作用域必须报错。
  static final Object _leaseZoneKey = Object();

  bool get isDisposed => _disposed;

  /// 出现过的全部作用域键；用于宿主排查是否误用了另一平台/版本。
  List<String> get scopeKeys => List<String>.unmodifiable(_known);

  /// 当前正在执行租约的作用域；空闲时为 null。
  AccountScope? get activeScope => _active?.scope;

  /// 运行时内建协调器的健康状态；未启动时为 [BridgeHealth.idle]。
  ///
  /// 组合根应把健康回调传给构造函数并使用本 getter 展示状态，不要再构造
  /// 第二个 [BridgeCoordinator]（它会重复订阅生命周期并持有一个网关）。
  BridgeHealth get health => _coordinator?.health ?? BridgeHealth.idle;

  /// 原生 runtime 是否已进入不可恢复状态；与 [BridgeCoordinator] 同义。
  bool get isUnrecoverable => _coordinator?.watchdog.isUnrecoverable ?? false;

  /// 在该作用域的独占租约内执行 [action]；返回的 Future 完成前不会切换账号。
  ///
  /// 同一租约内再次以相同作用域调用会直接复用当前网关（嵌套安全）；以不同
  /// 作用域调用会死锁，因此同步报错而不是排队等待。
  Future<T> withGateway<T>(
    AccountScope scope,
    Future<T> Function(MusicGateway gateway) action,
  ) {
    _ensureAlive();
    final normalized = _normalize(scope);
    final nested = Zone.current[_leaseZoneKey];
    if (nested is _LeaseMarker && nested.active) {
      if (nested.scope.key != normalized.key) {
        return Future<T>.error(
          StateError(
            '同一租约内不能切换账号作用域: '
            + nested.scope.key
            + ' -> '
            + normalized.key,
          ),
        );
      }
      if (nested.epoch != _epochOf(normalized)) {
        // 外层租约在等待期间已被登出/释放：不能再让它把旧账号的会话提交回来。
        return Future<T>.error(
          MusicFailure.cancelled('账号或来源已切换，操作已取消'),
        );
      }
      return action(_ensureGateway());
    }

    final epoch = _epochOf(normalized);
    final completer = Completer<T>();
    _known.add(normalized.key);
    _submit(
      scope: normalized,
      epoch: epoch,
      installSession: true,
      run: (gateway) async {
        try {
          final value = await action(gateway);
          if (!completer.isCompleted) {
            completer.complete(value);
          }
        } catch (error, stack) {
          if (!completer.isCompleted) {
            completer.completeError(error, stack);
          }
        }
      },
      fail: (error, stack) {
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      },
    );
    return completer.future;
  }

  /// 读取当前账号；恢复与请求都在同一租约内完成。
  Future<Account> fetchAccount(AccountScope scope) {
    final normalized = _normalize(scope);
    return withGateway(normalized, (gateway) async {
      final account = await gateway.account();
      _rememberAccountScope(normalized, account);
      return account;
    });
  }

  /// 返回该账号所属的作用域；酷狗同一 uid 可能同时登录标准版与概念版。
  ///
  /// 非酷狗平台由 provider 唯一确定。酷狗只有在以下任一条件成立时才返回：
  /// [preferred] 命中该 uid 已记录的作用域；当前租约正好在该作用域内；或该
  /// uid 只记录过一个作用域。否则返回 null，由调用方明确报错，绝不按最近
  /// 一次 remember 猜版本，避免把标准版页面写进概念版会话。
  AccountScope? scopeForAccount(Account account, {AccountScope? preferred}) {
    if (!account.provider.hasEditions) {
      return AccountScope.forProvider(account.provider);
    }
    final scopes = _accountScopes[_accountKey(account)];
    if (scopes == null || scopes.isEmpty) {
      return null;
    }
    if (preferred != null) {
      final match = scopes[_normalize(preferred).key];
      if (match != null) {
        return match;
      }
    }
    final active = _active?.scope;
    if (active != null) {
      final match = scopes[active.key];
      if (match != null) {
        return match;
      }
    }
    if (scopes.length == 1) {
      return scopes.values.first;
    }
    return null;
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
    final marker = Zone.current[_leaseZoneKey];
    if (marker is _LeaseMarker &&
        marker.active &&
        marker.epoch != _epochOf(normalized)) {
      // 登录途中已被登出：绝不能再把旧账号与作用域的映射写回去。
      throw MusicFailure.cancelled('账号或来源已切换，操作已取消');
    }
    _rememberAccountScope(normalized, account);
  }

  /// 登录成功后把当前租约里的会话写入安全存储。
  ///
  /// 只读取网关实际持有的 cookie / QQ 会话 / 酷狗凭据，不自行合成；未登录、
  /// 快照为空或写盘失败都只记录日志，不打断已经成功的登录。
  ///
  /// 提交权限只由「授予本租约时的 epoch」决定：租约在等待期间被登出后，写盘
  /// 前后的复检都会丢弃这次提交，并把已经落盘的记录删掉；删除失败会如实抛出，
  /// 因为抑制标记只活在进程内，磁盘残留会在下次启动时把已退出的账号恢复。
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
    await withGateway(normalized, (gateway) async {
      // 提交权限只认授予租约时的 epoch；进入本回调时可能已经在登出之后了。
      final marker = Zone.current[_leaseZoneKey];
      final epoch =
          marker is _LeaseMarker ? marker.epoch : _epochOf(normalized);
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
      final snapshot = _ScopeSnapshot(
        cookies: Map<String, String>.from(record.cookies),
        qqSessions: List<Object?>.from(record.qqSessions),
        kugouCredential: record.kugouCredential,
      );
      if (_leaseIsStale(normalized, epoch)) {
        _log?.call(
          'credential.write-discarded ' + normalized.key + ' stale-lease',
        );
        return;
      }
      try {
        await _credentials.write(record);
      } catch (error) {
        _log?.call(
          'credential.write-failed ' + normalized.key + ' ' + error.toString(),
        );
        return;
      }
      // 写盘期间可能已经登出：记录此刻已经在磁盘上，必须删掉再返回。这里仍
      // 持有当前活动租约，单活动 FIFO 保证不会与更新的登录写入交错。
      if (_leaseIsStale(normalized, epoch)) {
        await _discardStaleWrite(normalized, 'stale-after-write');
        return;
      }
      _scopeUids[normalized.key] = account.uid;
      _suppressed.remove(normalized.key);
      _restoreSettled.add(normalized.key);
      _snapshots[normalized.key] = snapshot;
      final digest = _digest(snapshot);
      if (digest != null) {
        _persistedDigests[normalized.key] = digest;
      }
      _installedKey = normalized.key;
      _rememberAccountScope(normalized, account);
    });
  }

  /// 退出登录：清空该作用域会话与安全存储凭据，其他作用域的会话由快照保留。
  ///
  /// 先递增 epoch 再清会话，最后才删除凭据；删除失败会保留抑制标记并抛出，
  /// 避免下一次租约用残留记录把用户静默登录回去。
  Future<void> forget(AccountScope scope) async {
    final marker = Zone.current[_leaseZoneKey];
    if (marker is _LeaseMarker && marker.active) {
      throw StateError('账号运行时不能在租约内退出登录');
    }
    _ensureAlive();
    final normalized = _normalize(scope);
    _known.add(normalized.key);
    _epochs[normalized.key] = _epochOf(normalized) + 1;
    final epoch = _epochs[normalized.key]!;
    _suppressed.add(normalized.key);
    _restoreSettled.remove(normalized.key);
    _snapshots.remove(normalized.key);
    _scopeUids.remove(normalized.key);
    _persistedDigests.remove(normalized.key);
    for (final scopes in _accountScopes.values) {
      scopes.remove(normalized.key);
    }
    _accountScopes.removeWhere((_, scopes) => scopes.isEmpty);

    final completer = Completer<void>();
    _submit(
      scope: normalized,
      epoch: epoch,
      installSession: false,
      run: (gateway) async {
        gateway.clearSession(reason: '退出登录');
        // 网关里现在只剩刚清空的其他作用域内存态；强制下一次租约重新安装。
        _installedKey = null;
        await _credentials.delete(
          normalized.provider,
          edition: normalized.edition.wire,
        );
        // 删盘期间可能还有旧租约在提交内存态；删除完成后按当前 epoch 再兜底
        // 清一次。队列是单活动 FIFO，此刻不可能已有合法的新登录写入，因此这
        // 里既幂等，也不会擦掉后续新登录的凭据。
        if (!_disposed && epoch == _epochOf(normalized)) {
          _suppressed.add(normalized.key);
          _restoreSettled.remove(normalized.key);
          _snapshots.remove(normalized.key);
          _scopeUids.remove(normalized.key);
          _persistedDigests.remove(normalized.key);
        }
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
      fail: (error, stack) {
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      },
    );
    await completer.future;
  }

  /// 释放网关并关闭本运行时持有的唯一通道；并发调用共享同一个 Future。
  Future<void> dispose() => _disposeFuture ??= _disposeOnce();

  Future<void> _disposeOnce() async {
    final marker = Zone.current[_leaseZoneKey];
    if (marker is _LeaseMarker && marker.active) {
      throw StateError('账号运行时不能在租约内释放');
    }
    _disposed = true;
    _failQueued(const MusicFailure(
      kind: MusicFailureKind.cancelled,
      message: '账号运行时已释放',
    ));
    final drain = _drainFuture;
    if (drain != null) {
      try {
        await drain;
      } catch (error) {
        _log?.call('gateway.drain-failed ' + error.toString());
      }
    }
    final coordinator = _coordinator;
    final gateway = coordinator == null ? _gateway : null;
    _coordinator = null;
    _gateway = null;
    _installedKey = null;
    _restoreSettled.clear();
    _snapshots.clear();
    _accountScopes.clear();
    _scopeUids.clear();
    _persistedDigests.clear();
    _queue.clear();
    if (coordinator != null) {
      try {
        // 协调器负责网关与生命周期订阅的释放，内部会关闭唯一通道。
        await coordinator.dispose();
      } catch (error) {
        _log?.call('coordinator.dispose-failed ' + error.toString());
        try {
          await _channel.close();
        } catch (closeError) {
          _log?.call('channel.close-failed ' + closeError.toString());
        }
      }
    } else if (gateway != null) {
      try {
        // MusicGateway.dispose 内部已经关闭通道，不能重复 close。
        await gateway.dispose();
      } catch (error) {
        _log?.call('gateway.dispose-failed ' + error.toString());
        try {
          await _channel.close();
        } catch (closeError) {
          _log?.call('channel.close-failed ' + closeError.toString());
        }
      }
    } else {
      try {
        await _channel.close();
      } catch (error) {
        _log?.call('channel.close-failed ' + error.toString());
      }
    }
  }

  MusicGateway _ensureGateway() {
    final existing = _gateway;
    if (existing != null) {
      return existing;
    }
    final gateway = MusicGateway(
      channel: _channel,
      provider: MusicProvider.netease,
      edition: KugouEdition.standard.wire,
      requestTimeout: _requestTimeout,
      log: _log,
      clock: _clock,
    );
    _gateway = gateway;
    return gateway;
  }

  BridgeCoordinator _ensureCoordinator() {
    return _coordinator ??= BridgeCoordinator(
      channel: _channel,
      gateway: _ensureGateway(),
      onHealth: _onHealth,
    );
  }

  Future<void> _ensureStarted() {
    if (_started) {
      return Future<void>.value();
    }
    final inflight = _startFuture;
    if (inflight != null) {
      return inflight;
    }
    final completer = Completer<void>();
    final future = completer.future;
    _startFuture = future;
    // 协调器统一处理生命周期与看门狗；它把首次握手失败交给看门狗重试，
    // 因此这里不再重复调用 channel.start，也不重复订阅 lifecycle。
    Future<void>.sync(_ensureCoordinator().start).then<void>(
      (_) {
        _started = true;
        if (identical(_startFuture, future)) {
          _startFuture = null;
        }
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_startFuture, future)) {
          _startFuture = null;
        }
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      },
    );
    return future;
  }

  void _submit({
    required AccountScope scope,
    required int epoch,
    required bool installSession,
    required Future<void> Function(MusicGateway gateway) run,
    required void Function(Object error, StackTrace stack) fail,
  }) {
    _queue.add(_QueuedLease(
      scope: scope,
      epoch: epoch,
      installSession: installSession,
      run: run,
      fail: fail,
    ));
    _pump();
  }

  void _pump() {
    if (_draining) {
      return;
    }
    _draining = true;
    _drainFuture = _drain();
  }

  Future<void> _drain() async {
    try {
      while (true) {
        if (_disposed) {
          _failQueued(const MusicFailure(
            kind: MusicFailureKind.cancelled,
            message: '账号运行时已释放',
          ));
          return;
        }
        if (_queue.isEmpty) {
          return;
        }
        final lease = _queue.removeAt(0);
        _active = lease;
        try {
          await _execute(lease);
        } finally {
          _active = null;
        }
      }
    } finally {
      _draining = false;
      _drainFuture = null;
      if (!_disposed && _queue.isNotEmpty && _active == null) {
        _pump();
      }
    }
  }

  Future<void> _execute(_QueuedLease lease) async {
    final scope = lease.scope;
    final marker = _LeaseMarker(scope, lease.epoch);
    try {
      if (_disposed) {
        throw StateError('账号运行时已释放');
      }
      if (lease.epoch != _epochOf(scope)) {
        throw MusicFailure.cancelled('账号或来源已切换，操作已取消');
      }
      final gateway = _ensureGateway();
      if (lease.installSession) {
        await _ensureStarted();
        if (_disposed || lease.epoch != _epochOf(scope)) {
          throw MusicFailure.cancelled('账号或来源已切换，操作已取消');
        }
        await runZoned(
          () => _install(scope, lease.epoch),
          zoneValues: <Object, Object>{_leaseZoneKey: marker},
        );
        if (_disposed || lease.epoch != _epochOf(scope)) {
          throw MusicFailure.cancelled('账号或来源已切换，操作已取消');
        }
      }
      await runZoned(
        () => lease.run(gateway),
        zoneValues: <Object, Object>{_leaseZoneKey: marker},
      );
    } catch (error, stack) {
      lease.fail(error, stack);
    } finally {
      // 租约结束后，迟到回调（Timer/Stream）里的 forget 不应再被误判为租约内。
      marker.active = false;
      // 只有真正完成过恢复/写入、且租约仍是当前代的作用域才能拍快照。登出会
      // 递增 epoch 并清空 settled，旧租约的 finally 绝不能再把会话写回磁盘。
      if (!_leaseIsStale(scope, lease.epoch) &&
          _installedKey == scope.key &&
          _restoreSettled.contains(scope.key)) {
        final captured = _capture(scope);
        if (captured != null) {
          await _persistRotated(scope, captured, lease.epoch);
        }
      }
    }
  }

  /// 在租约内把全局网关切换到 [scope]，并装入该作用域的会话。
  Future<void> _install(AccountScope scope, int epoch) async {
    final gateway = _ensureGateway();
    final key = scope.key;
    final edition = scope.edition.wire;

    if (_installedEdition != edition) {
      final callback = _onEditionChanged;
      if (callback != null) {
        await callback(scope.edition);
        if (_disposed || epoch != _epochOf(scope)) {
          throw MusicFailure.cancelled('账号或来源已切换，操作已取消');
        }
      }
      _installedEdition = edition;
    }

    if (gateway.provider != scope.provider || gateway.edition != edition) {
      gateway.setProvider(scope.provider, edition: edition);
    }

    if (_installedKey == key && _restoreSettled.contains(key)) {
      return;
    }

    final switching = _installedKey != null && _installedKey != key;
    if (switching) {
      // 单网关无法按作用域局部清会话：先整体清空，再从快照装回目标作用域。
      // 必须在清空之前丢掉 installedKey：若随后读凭据失败，旧作用域下次
      // 租约不能因为「仍标记为已安装」而跳过快照恢复。
      _installedKey = null;
      gateway.clearSession(reason: '切换账号作用域');
    }

    if (_suppressed.contains(key)) {
      _installedKey = key;
      _restoreSettled.add(key);
      return;
    }

    final snapshot = _snapshots[key];
    if (snapshot != null) {
      _restoreSnapshot(gateway, scope, snapshot);
      _installedKey = key;
      _restoreSettled.add(key);
      return;
    }

    if (!scope.supportsLogin) {
      _installedKey = key;
      _restoreSettled.add(key);
      return;
    }

    CredentialRecord? record;
    try {
      record = await _credentials.read(
        scope.provider,
        edition: edition,
      );
    } catch (error) {
      // 读失败不等于没有登录态：保留存储记录，也不标记 settled，下次租约重试。
      _log?.call('credential.restore-failed ' + key + ' ' + error.toString());
      return;
    }
    if (_disposed || epoch != _epochOf(scope)) {
      throw MusicFailure.cancelled('账号或来源已切换，操作已取消');
    }
    if (record != null && record.hasLogin && record.edition == edition) {
      gateway.restoreCookies(record.cookies, qqSessions: record.qqSessions);
      final kugou = record.kugouCredential;
      if (kugou != null) {
        gateway.restoreKugouCredential(edition, kugou);
      }
      final snapshot = _ScopeSnapshot(
        cookies: Map<String, String>.from(record.cookies),
        qqSessions: List<Object?>.from(record.qqSessions),
        kugouCredential: kugou,
      );
      _snapshots[key] = snapshot;
      _scopeUids[key] = record.uid;
      final digest = _digest(snapshot);
      if (digest != null) {
        _persistedDigests[key] = digest;
      }
      _installedKey = key;
      _restoreSettled.add(key);
      return;
    }
    if (record != null && record.edition != edition) {
      _log?.call('credential.edition-mismatch ' + key + ' ' + record.edition);
    }
    _installedKey = key;
    _restoreSettled.add(key);
  }

  void _restoreSnapshot(
    MusicGateway gateway,
    AccountScope scope,
    _ScopeSnapshot snapshot,
  ) {
    gateway.restoreCookies(snapshot.cookies, qqSessions: snapshot.qqSessions);
    final kugou = snapshot.kugouCredential;
    if (kugou != null) {
      gateway.restoreKugouCredential(scope.edition.wire, kugou);
    }
  }

  _ScopeSnapshot? _capture(AccountScope scope) {
    final gateway = _gateway;
    if (gateway == null) {
      return null;
    }
    final snapshot = _ScopeSnapshot(
      cookies: Map<String, String>.unmodifiable(gateway.cookies),
      qqSessions: List<Object?>.unmodifiable(gateway.qqSessions),
      kugouCredential: gateway.currentKugouCredential,
    );
    _snapshots[scope.key] = snapshot;
    return snapshot;
  }

  /// 把租约期间轮换过的 cookie / QQ / 酷狗凭据写回该作用域的记录。
  ///
  /// 只在摘要变化时写，避免每个只读租约都落盘；写失败只记录日志，下一次
  /// 租约捕获到相同内存态时会再次尝试，不会阻塞已经成功的业务请求。
  Future<void> _persistRotated(
    AccountScope scope,
    _ScopeSnapshot snapshot,
    int epoch,
  ) async {
    final key = scope.key;
    if (_leaseIsStale(scope, epoch)) {
      _log?.call('credential.persist-skipped ' + key + ' stale-lease');
      return;
    }
    final uid = _scopeUids[key];
    if (uid == null || uid.isEmpty) {
      return;
    }
    final record = CredentialRecord(
      provider: scope.provider,
      edition: scope.edition.wire,
      uid: uid,
      cookies: snapshot.cookies,
      qqSessions: snapshot.qqSessions,
      kugouCredential: snapshot.kugouCredential,
      updatedAt: _now(),
    );
    if (!record.hasLogin) {
      return;
    }
    final digest = _digest(snapshot);
    if (digest == null) {
      _log?.call('credential.persist-skipped ' + key);
      return;
    }
    if (_persistedDigests[key] == digest) {
      return;
    }
    try {
      await _credentials.write(record);
    } catch (error) {
      _log?.call(
        'credential.persist-failed ' + key + ' ' + error.toString(),
      );
      return;
    }
    // 写盘期间可能已经登出：回滚这次轮换，避免磁盘记录在下次启动复活旧账号。
    if (_leaseIsStale(scope, epoch)) {
      try {
        await _discardStaleWrite(scope, 'stale-after-write');
      } catch (_) {
        // finally 链路不能抛出：会覆盖租约本身的结果，失败已由日志显式记录。
      }
      return;
    }
    _persistedDigests[key] = digest;
    _snapshots[key] = snapshot;
    _log?.call('credential.rotated-persisted ' + key);
  }

  String? _digest(_ScopeSnapshot snapshot) {
    final keys = snapshot.cookies.keys.toList()..sort();
    final cookies = <String, String>{
      for (final key in keys) key: snapshot.cookies[key]!,
    };
    final kugou = snapshot.kugouCredential;
    try {
      return jsonEncode(<String, Object?>{
        'cookies': cookies,
        'qq': snapshot.qqSessions,
        'kugou': kugou == null ? null : Map<String, Object?>.from(kugou),
      });
    } catch (error) {
      _log?.call('credential.digest-failed ' + error.toString());
      return null;
    }
  }

  void _rememberAccountScope(AccountScope scope, Account account) {
    final key = _accountKey(account);
    final scopes = _accountScopes.putIfAbsent(
      key,
      () => <String, AccountScope>{},
    );
    scopes[scope.key] = scope;
  }

  void _failQueued(MusicFailure failure) {
    if (_queue.isEmpty) {
      return;
    }
    final queued = List<_QueuedLease>.of(_queue);
    _queue.clear();
    for (final lease in queued) {
      lease.fail(failure, StackTrace.current);
    }
  }

  /// 租约是否已因登出/释放作废。
  ///
  /// 提交权限只看授予租约时的 epoch，不看抑制标记：抑制期间新登录仍要能写回
  /// 并解除抑制，只有租约代次落后才必须丢弃。
  bool _leaseIsStale(AccountScope scope, int epoch) =>
      _disposed || epoch != _epochOf(scope);

  /// 删掉过期租约刚写下的记录。调用点必须仍持有当前活动租约：队列单活动
  /// FIFO，不会与更新的登录写入交错，也不会误删后续新凭据。
  Future<void> _discardStaleWrite(AccountScope scope, String reason) async {
    try {
      await _credentials.delete(
        scope.provider,
        edition: scope.edition.wire,
      );
      _log?.call(
        'credential.write-discarded ' + scope.key + ' ' + reason,
      );
    } catch (error) {
      // 抑制标记只活在进程内，磁盘残留会在下次启动恢复旧账号；必须如实上报。
      _log?.call(
        'credential.discard-failed ' + scope.key + ' ' + error.toString(),
      );
      rethrow;
    }
  }

  int _epochOf(AccountScope scope) => _epochs[scope.key] ?? 0;

  AccountScope _normalize(AccountScope scope) => scope.provider.hasEditions
      ? scope
      : AccountScope.forProvider(scope.provider);

  String _accountKey(Account account) =>
      account.provider.wire + ':' + account.uid;

  DateTime _now() => (_clock ?? DateTime.now)();

  void _ensureAlive() {
    if (_disposed) {
      throw StateError('账号运行时已释放');
    }
  }
}

class _LeaseMarker {
  _LeaseMarker(this.scope, this.epoch);

  final AccountScope scope;

  /// 授予租约时的登出代数；嵌套快路与 await 之后的提交都用它比对。
  final int epoch;
  bool active = true;
}

class _QueuedLease {
  _QueuedLease({
    required this.scope,
    required this.epoch,
    required this.installSession,
    required this.run,
    required this.fail,
  });

  final AccountScope scope;
  final int epoch;
  final bool installSession;
  final Future<void> Function(MusicGateway gateway) run;
  final void Function(Object error, StackTrace stack) fail;
}

class _ScopeSnapshot {
  const _ScopeSnapshot({
    required this.cookies,
    required this.qqSessions,
    this.kugouCredential,
  });

  final Map<String, String> cookies;
  final List<Object?> qqSessions;
  final Map<String, Object?>? kugouCredential;
}
