/// 账号缓存与会话偏好的键值实现；两者都只经 [KeyValueStore] 持久化。
///
/// 账号对象只含展示信息；cookie/令牌仍由 [CredentialStore] 保存在安全存储里。
library;

import 'dart:convert';

import '../../core/json.dart';
import '../../data/key_value_store.dart';
import '../../domain/domain.dart';
import '../../features/accounts/domain/account_scope.dart';
import '../../features/accounts/domain/account_store.dart';
import '../../features/accounts/domain/session_preferences.dart';

/// 用 [KeyValueStore] 缓存已登录账号，键为 `account.<accountStorageKey>`。
class KeyValueAccountStore implements AccountStore {
  KeyValueAccountStore(this._store, {void Function(String message)? log}) : _log = log;

  final KeyValueStore _store;
  final void Function(String message)? _log;

  static String keyFor(AccountScope scope) => 'account.' + scope.accountStorageKey;

  @override
  Future<Account?> read(AccountScope scope) async {
    final raw = await _store.read(keyFor(scope));
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (error) {
      _log?.call('account.decode-failed ' + scope.key + ' ' + error.toString());
      return null;
    }
    final map = asJsonMap(decoded);
    if (map == null) {
      _log?.call('account.format-invalid ' + scope.key);
      return null;
    }
    final account = Account.fromJson(map);
    if (account.provider != scope.provider) {
      _log?.call('account.provider-mismatch ' + scope.key + ' ' + account.provider.wire);
      return null;
    }
    return account;
  }

  @override
  Future<void> write(AccountScope scope, Account account) async {
    if (account.provider != scope.provider) {
      throw MusicFailure(
        kind: MusicFailureKind.provider,
        message: '账号平台与作用域不一致：' + scope.key + ' / ' + account.provider.wire,
      );
    }
    await _store.write(keyFor(scope), jsonEncode(account.toJson()));
  }

  @override
  Future<void> clear(AccountScope scope) => _store.remove(keyFor(scope));
}

/// 记住上次选择的作用域；存 [AccountScope.key]，与页面缓存键一致。
class KeyValueSessionPreferences implements SessionPreferences {
  KeyValueSessionPreferences(this._store);

  final KeyValueStore _store;

  static const String storageKey = 'session.scope';

  @override
  Future<AccountScope?> readScope() async {
    final raw = await _store.read(storageKey);
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    return AccountScope.parse(raw);
  }

  @override
  Future<void> writeScope(AccountScope scope) => _store.write(storageKey, scope.key);
}
