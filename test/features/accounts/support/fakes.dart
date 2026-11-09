/// M3 账号测试替身：可控时钟、登录网关与内存 store。
library;

import 'dart:async';

import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/accounts/domain/account_store.dart';
import 'package:rhine_music_database/features/accounts/domain/login_clock.dart';
import 'package:rhine_music_database/features/accounts/domain/login_gateway.dart';
import 'package:rhine_music_database/features/accounts/domain/login_method.dart';
import 'package:rhine_music_database/features/accounts/domain/session_preferences.dart';

const String qrDataUri =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2n0kAAAAASUVORK5CYII=';

Account signedIn(
  MusicProvider provider, {
  String uid = 'uid',
  String nickname = '测试用户',
  String vipLevel = 'unknown',
  Map<String, Object?> capabilities = const <String, Object?>{},
}) =>
    Account(
      provider: provider,
      uid: uid,
      nickname: nickname,
      authenticated: true,
      vipLevel: vipLevel,
      capabilities: capabilities,
    );

class FakeLoginClock implements LoginClock {
  DateTime _now = DateTime.utc(2026, 11, 8, 3, 0, 0);
  final List<_FakeTask> _tasks = <_FakeTask>[];

  @override
  DateTime now() => _now;

  @override
  LoginTimer schedule(Duration delay, void Function() callback) {
    final task = _FakeTask(_now.add(delay), callback);
    _tasks.add(task);
    return task;
  }

  Future<void> elapse(Duration duration) async {
    final target = _now.add(duration);
    while (true) {
      _FakeTask? next;
      _tasks.sort((a, b) => a.when.compareTo(b.when));
      for (final task in _tasks) {
        if (!task.cancelled && !task.done && !task.when.isAfter(target)) {
          next = task;
          break;
        }
      }
      if (next == null) {
        break;
      }
      _now = next.when;
      next.done = true;
      next.callback();
      await flushMicrotasks();
    }
    _now = target;
    await flushMicrotasks();
  }

  Future<void> flushMicrotasks() async {
    for (var i = 0; i < 4; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }
}

class _FakeTask implements LoginTimer {
  _FakeTask(this.when, this.callback);

  final DateTime when;
  final void Function() callback;
  bool cancelled = false;
  bool done = false;

  @override
  void cancel() {
    cancelled = true;
  }
}

class FakeLoginGateway implements LoginGateway {
  QrTicket ticket = const QrTicket(key: 'qr-key', image: qrDataUri);
  Object? createError;
  Completer<QrTicket>? createGate;

  /// 按调用顺序依次消费的创建门；用于让两次 startQr 的创建结果分别落地。
  final List<Completer<QrTicket>> createGates = <Completer<QrTicket>>[];
  final List<LoginMethod> createdMethods = <LoginMethod>[];

  final List<QrPollResult> pollResults = <QrPollResult>[];
  Object? checkError;
  int checkCalls = 0;
  final List<String> checkKeys = <String>[];

  final List<String> cancelKeys = <String>[];
  bool blockCancels = false;
  final List<Completer<void>> cancelGates = <Completer<void>>[];

  int sendSmsCalls = 0;
  final List<String> sentPhones = <String>[];
  Object? sendSmsError;
  Completer<void>? sendSmsGate;

  int smsLoginCalls = 0;
  Account? smsAccount;
  Object? smsLoginError;
  Completer<Account>? smsLoginGate;

  final List<AccountScope> fetchedScopes = <AccountScope>[];
  final Map<String, Account> accounts = <String, Account>{};

  /// 显式指定上游返回的账号（例如游客账号，用于验证拒绝逻辑）。
  Account? fetchedAccount;
  Object? fetchError;
  Completer<Account>? fetchGate;

  final List<AccountScope> logoutScopes = <AccountScope>[];
  Object? logoutError;
  Completer<void>? logoutGate;

  @override
  Future<QrTicket> createQr({
    required LoginMethod method,
    required String timestamp,
  }) async {
    createdMethods.add(method);
    final error = createError;
    if (error != null) {
      throw error;
    }
    if (createGates.isNotEmpty) {
      return createGates.removeAt(0).future;
    }
    final gate = createGate;
    if (gate != null) {
      return gate.future;
    }
    return ticket;
  }

  @override
  Future<QrPollResult> checkQr({
    required LoginMethod method,
    required String key,
    required String timestamp,
  }) async {
    checkCalls++;
    checkKeys.add(key);
    final error = checkError;
    if (error != null) {
      throw error;
    }
    if (pollResults.isEmpty) {
      return const QrPollResult(code: 801);
    }
    return pollResults.removeAt(0);
  }

  @override
  Future<void> cancelQr({
    required LoginMethod method,
    required String key,
  }) async {
    cancelKeys.add(key);
    if (blockCancels) {
      final gate = Completer<void>();
      cancelGates.add(gate);
      await gate.future;
    }
  }

  @override
  Future<void> sendSmsCode({required String phone}) async {
    sendSmsCalls++;
    sentPhones.add(phone);
    final error = sendSmsError;
    if (error != null) {
      throw error;
    }
    final gate = sendSmsGate;
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<Account> loginWithSms({
    required String phone,
    required String captcha,
  }) async {
    smsLoginCalls++;
    final error = smsLoginError;
    if (error != null) {
      throw error;
    }
    final gate = smsLoginGate;
    if (gate != null) {
      return gate.future;
    }
    return smsAccount ?? signedIn(MusicProvider.netease, uid: 'sms-uid');
  }

  @override
  Future<Account> fetchAccount(AccountScope scope) async {
    fetchedScopes.add(scope);
    final error = fetchError;
    if (error != null) {
      throw error;
    }
    final gate = fetchGate;
    if (gate != null) {
      return gate.future;
    }
    final explicit = fetchedAccount;
    if (explicit != null) {
      return explicit;
    }
    return accounts[scope.key] ??
        signedIn(
          scope.provider,
          uid: 'uid-${scope.key}',
          nickname: '账号 ${scope.displayName}',
        );
  }

  @override
  Future<void> logout(AccountScope scope) async {
    logoutScopes.add(scope);
    final gate = logoutGate;
    if (gate != null) {
      await gate.future;
    }
    final error = logoutError;
    if (error != null) {
      throw error;
    }
  }
}

MemoryAccountStore newStore() => MemoryAccountStore();

/// clear 必定失败的 store：验证退出/失效在缓存清理失败时仍然完成本地登出。
class ThrowingAccountStore implements AccountStore {
  ThrowingAccountStore({
    MemoryAccountStore? backing,
    this.clearError = const FormatException('cache down'),
  }) : _backing = backing ?? MemoryAccountStore();

  final MemoryAccountStore _backing;
  final Object clearError;

  @override
  Future<Account?> read(AccountScope scope) => _backing.read(scope);

  @override
  Future<void> write(AccountScope scope, Account account) =>
      _backing.write(scope, account);

  @override
  Future<void> clear(AccountScope scope) async {
    throw clearError;
  }
}

/// 写入可被闸门卡住的账号 store：验证迟到写入与退出清理的先后顺序。
class GatedAccountStore implements AccountStore {
  final MemoryAccountStore _inner = MemoryAccountStore();
  bool blockWrites = false;
  final List<Completer<void>> writeGates = <Completer<void>>[];

  @override
  Future<Account?> read(AccountScope scope) => _inner.read(scope);

  @override
  Future<void> write(AccountScope scope, Account account) async {
    if (blockWrites) {
      final gate = Completer<void>();
      writeGates.add(gate);
      await gate.future;
    }
    await _inner.write(scope, account);
  }

  @override
  Future<void> clear(AccountScope scope) => _inner.clear(scope);
}

/// 可阻塞的偏好存储：用于验证并发切换时作用域写入的先后顺序。
class GatedSessionPreferences implements SessionPreferences {
  AccountScope? _scope;
  final List<AccountScope> writes = <AccountScope>[];
  final List<Completer<void>> gates = <Completer<void>>[];
  bool blockWrites = false;

  @override
  Future<AccountScope?> readScope() async => _scope;

  @override
  Future<void> writeScope(AccountScope scope) async {
    writes.add(scope);
    if (blockWrites) {
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    }
    _scope = scope;
  }
}

MemorySessionPreferences newPreferences([AccountScope? scope]) {
  final preferences = MemorySessionPreferences();
  if (scope != null) {
    unawaited(preferences.writeScope(scope));
  }
  return preferences;
}

MusicFailure failure(
  MusicFailureKind kind, {
  String message = '失败',
  Duration? retryAfter,
  Map<String, Object?> details = const <String, Object?>{},
  int? code,
}) =>
    MusicFailure(
      kind: kind,
      message: message,
      retryAfter: retryAfter,
      details: details,
      code: code,
    );
