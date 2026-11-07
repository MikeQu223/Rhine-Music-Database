/// 账号元数据缓存；凭据由网关/平台安全存储负责，绝不写入这个 store。
library;

import '../../../domain/models/account.dart';
import 'account_scope.dart';

abstract class AccountStore {
  Future<Account?> read(AccountScope scope);

  Future<void> write(AccountScope scope, Account account);

  Future<void> clear(AccountScope scope);
}

/// 串行化缓存变更：写入与清理按调用顺序执行。
///
/// 真实持久化是异步的，若写入在途时用户退出登录，未排序的实现会让迟到的
/// 写入落在清理之后，把已退出的账号又写回缓存。读操作也会等待队列排空，
/// 避免读到半完成状态。
class SerializedAccountStore implements AccountStore {
  SerializedAccountStore(this._inner);

  final AccountStore _inner;
  Future<void> _tail = Future<void>.value();

  Future<void> _enqueue(Future<void> Function() action) {
    final run = _tail.then((_) => action());
    // 队列自身吞掉错误，避免一次失败卡死后续写入；错误仍抛给调用方。
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  @override
  Future<Account?> read(AccountScope scope) async {
    await _tail;
    return _inner.read(scope);
  }

  @override
  Future<void> write(AccountScope scope, Account account) =>
      _enqueue(() => _inner.write(scope, account));

  @override
  Future<void> clear(AccountScope scope) => _enqueue(() => _inner.clear(scope));
}

/// 轻量内存实现：用于预览、测试与尚未接入持久化时的回退。
class MemoryAccountStore implements AccountStore {
  final Map<String, Account> _accounts = <String, Account>{};

  @override
  Future<Account?> read(AccountScope scope) async => _accounts[scope.accountStorageKey];

  @override
  Future<void> write(AccountScope scope, Account account) async {
    _accounts[scope.accountStorageKey] = account;
  }

  @override
  Future<void> clear(AccountScope scope) async {
    _accounts.remove(scope.accountStorageKey);
  }
}
