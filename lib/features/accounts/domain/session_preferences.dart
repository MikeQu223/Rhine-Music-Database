/// 会话偏好端口：只保存当前平台/版本，不保存凭据与主题。
library;

import 'account_scope.dart';

abstract class SessionPreferences {
  Future<AccountScope?> readScope();

  Future<void> writeScope(AccountScope scope);
}

class MemorySessionPreferences implements SessionPreferences {
  AccountScope? _scope;

  @override
  Future<AccountScope?> readScope() async => _scope;

  @override
  Future<void> writeScope(AccountScope scope) async {
    _scope = scope;
  }
}
