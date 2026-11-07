/// 账号元数据缓存；凭据由网关/平台安全存储负责，绝不写入这个 store。
library;

import '../../../domain/models/account.dart';
import 'account_scope.dart';

abstract class AccountStore {
  Future<Account?> read(AccountScope scope);

  Future<void> write(AccountScope scope, Account account);

  Future<void> clear(AccountScope scope);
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
