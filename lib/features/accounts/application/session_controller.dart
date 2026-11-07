/// 当前平台/版本、账号缓存与登录状态的总入口。
///
/// 平台隔离规则：
/// - 切换平台先取消登录、停止播放（通过回调交给播放层），并使旧页面的异步结果失效；
/// - 账号缓存按 [AccountScope.accountStorageKey] 隔离，酷狗标准版与概念版互不覆盖；
/// - 登录失效只更新账号与提示，不清除本机歌单等用户数据。
library;

import 'package:flutter/foundation.dart';

import '../../../domain/models/account.dart';
import '../../../domain/music_failure.dart';
import '../../../domain/provider.dart';
import '../domain/account_scope.dart';
import '../domain/account_store.dart';
import '../domain/login_clock.dart';
import 'login_controller.dart';
import '../domain/login_failure_messages.dart';
import '../domain/login_gateway.dart';
import '../domain/login_method.dart';
import '../domain/login_state.dart';
import '../domain/session_preferences.dart';

typedef ScopeChangedCallback = void Function(
  AccountScope previous,
  AccountScope next,
);
typedef ScopeCallback = void Function(AccountScope scope);

class SessionController extends ChangeNotifier {
  SessionController({
    required AccountGateway gateway,
    required AccountStore store,
    required SessionPreferences preferences,
    LoginClock clock = const SystemLoginClock(),
    this.onScopeChanged,
    this.onAccountChanged,
    this.onLogout,
  })  : _gateway = gateway,
        _store = SerializedAccountStore(store),
        _preferences = preferences {
    login = LoginController(
      gateway: gateway is LoginGateway ? gateway as LoginGateway : _UnsupportedLoginGateway(),
      store: _store,
      clock: clock,
      onAuthenticated: _handleAuthenticated,
    );
    login.addListener(_notify);
    _scope = AccountScope.forProvider(MusicProvider.netease);
    _account = Account.guest(MusicProvider.netease);
  }

  final AccountGateway _gateway;
  final AccountStore _store;
  final SessionPreferences _preferences;

  /// 平台切换后触发：调用方应停止播放、清空 Browse/Search/Library 的旧页面状态。
  final ScopeChangedCallback? onScopeChanged;

  /// 账号身份变化（登录成功/恢复/失效）。
  final ScopeCallback? onAccountChanged;

  /// 已退出登录：调用方应清空最近播放等账号数据，但保留主题等本机偏好。
  final ScopeCallback? onLogout;

  late final LoginController login;

  late AccountScope _scope;
  late Account _account;
  String _status = '';
  String? _error;
  bool _restoring = false;
  bool _loginExpired = false;
  bool _initialized = false;
  int _generation = 0;
  int _switchIntent = 0;
  int _revision = 0;
  bool _disposed = false;

  /// 偏好写入串行化：并发切换时，后发起的作用域必须最后落盘。
  Future<void> _preferenceWrites = Future<void>.value();

  AccountScope get scope => _scope;

  MusicProvider get provider => _scope.provider;

  KugouEdition get edition => _scope.edition;

  Account get account => _account;

  bool get isSignedIn => _account.isSignedIn;

  bool get isRestoring => _restoring;

  bool get isLoginExpired => _loginExpired;

  bool get isInitialized => _initialized;

  String get status => _status;

  String? get error => _error;

  /// 每次平台切换/退出递增；下游控制器用它丢弃旧账号的迟到结果。
  int get revision => _revision;

  LoginState get loginState => login.state;

  String get platformLabel => _scope.displayName;

  String get accountLabel => _account.displayName;

  String get uidLabel => _account.uid.isEmpty ? '—' : _account.uid;

  /// 塞壬不需要登录；在线平台的会员标识仅在 QQ 有值时展示。
  String get membershipLabel {
    if (provider == MusicProvider.siren) {
      return '官网曲库 · 无需登录';
    }
    if (!isSignedIn) {
      return '未登录';
    }
    final vip = _account.vipLevel.trim();
    if (provider == MusicProvider.qq &&
        vip.isNotEmpty &&
        vip != 'unknown') {
      return '会员：$vip';
    }
    return '已登录';
  }

  Future<void> initialize() async {
    if (_initialized || _disposed) {
      return;
    }
    final stored = await _preferences.readScope();
    _scope = stored ?? AccountScope.forProvider(MusicProvider.netease);
    _account = Account.guest(_scope.provider);
    _initialized = true;
    await _loadScopeAccount(_scope, ++_generation);
  }

  /// 切换平台或酷狗版本。成功返回 true；本地平台不在此处开放。
  Future<bool> switchTo(AccountScope next) async {
    if (_disposed) {
      return false;
    }
    if (!_initialized) {
      await initialize();
    }
    if (next == _scope) {
      return true;
    }
    if (next.provider == MusicProvider.local) {
      return false;
    }

    final previous = _scope;
    // 用户意图在任何 await 之前登记：重叠切换时只有最后一次点击生效，
    // 否则先发起的调用可能在下游取消/持久化较慢时反而最后落地。
    final intent = ++_switchIntent;
    await login.reset();
    if (_disposed) {
      return false;
    }
    if (intent != _switchIntent) {
      return true;
    }
    final token = ++_generation;
    ++_revision;
    _scope = next;
    _account = Account.guest(next.provider);
    _status = '';
    _error = null;
    _restoring = false;
    _loginExpired = false;
    _notify();
    onScopeChanged?.call(previous, next);
    try {
      await _persistScope(next, intent);
    } catch (_) {
      // 偏好写入失败不阻塞切换：内存作用域已生效，重启后需重新选择。
    }
    if (token != _generation) {
      return true;
    }
    await _loadScopeAccount(next, token);
    return true;
  }

  /// 串行写入当前平台偏好；失败由调用方决定是否提示。
  Future<void> _persistScope(AccountScope scope, int intent) {
    Future<void> write() async {
      if (intent != _switchIntent) {
        // 已被更新的选择取代：不把过期作用域写进持久化。
        return;
      }
      await _preferences.writeScope(scope);
    }

    final pending = _preferenceWrites.then(
      (_) => write(),
      onError: (Object _, StackTrace __) => write(),
    );
    _preferenceWrites = pending.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return pending;
  }

  Future<void> _loadScopeAccount(AccountScope scope, int token) async {
    if (scope.provider == MusicProvider.siren) {
      if (token != _generation) {
        return;
      }
      _account = Account.guest(scope.provider);
      _status = '官网曲库 · 无需登录';
      _error = null;
      _restoring = false;
      _notify();
      return;
    }
    if (!scope.supportsLogin) {
      return;
    }

    final cached = await _store.read(scope);
    if (token != _generation) {
      return;
    }
    _account = cached ?? Account.guest(scope.provider);
    if (!_account.isSignedIn) {
      _status = '未登录';
      _restoring = false;
      _error = null;
      _notify();
      return;
    }

    _restoring = true;
    _status = '正在恢复登录…';
    _notify();
    await _restoreAccount(scope, token);
  }

  Future<void> _restoreAccount(AccountScope scope, int token) async {
    try {
      final fetched = await _gateway.fetchAccount(scope);
      if (token != _generation || scope != _scope) {
        return;
      }
      if (fetched.provider != scope.provider) {
        throw MusicFailure(
          kind: MusicFailureKind.provider,
          message: '账号平台与当前平台不一致',
        );
      }
      if (!fetched.isSignedIn) {
        // 上游只返回游客身份：按登录失效处理，绝不把游客账号写回缓存。
        await _markExpired(scope, token);
        return;
      }
      await _store.write(scope, fetched);
      if (token != _generation) {
        return;
      }
      _account = fetched;
      _restoring = false;
      _loginExpired = false;
      _error = null;
      _status = '已登录：${fetched.displayName}';
      _notify();
      onAccountChanged?.call(scope);
    } on MusicFailure catch (failure) {
      if (token != _generation || scope != _scope) {
        return;
      }
      _restoring = false;
      if (failure.isAuthExpired) {
        await _markExpired(scope, token);
        return;
      }
      _error = LoginFailureMessages.forFailure(failure);
      _status = '网络异常，保留本机账号信息';
      _notify();
    } catch (_) {
      if (token != _generation || scope != _scope) {
        return;
      }
      _restoring = false;
      // 未知异常只展示通用文案，避免把内部实现细节泄漏到界面。
      _error = LoginFailureMessages.generic;
      _status = '网络异常，保留本机账号信息';
      _notify();
    }
  }

  Future<void> refreshAccount() async {
    final scope = _scope;
    if (_disposed ||
        !scope.supportsLogin ||
        !_account.isSignedIn ||
        _restoring) {
      return;
    }
    final token = _generation;
    _restoring = true;
    _error = null;
    _status = '正在刷新账号信息…';
    _notify();
    try {
      await _restoreAccount(scope, token);
    } finally {
      // 无论成功、失效还是被更新的请求取代，刷新都必须收敛，避免永久转圈。
      if (!_disposed && token == _generation && _restoring) {
        _restoring = false;
        _notify();
      }
    }
  }

  /// 登录成功后由 [LoginController] 回调；只接受当前平台的账号。
  Future<void> _handleAuthenticated(
    AccountScope scope,
    Account account,
  ) async {
    if (_disposed || scope != _scope) {
      return;
    }
    if (account.provider != scope.provider || !account.isSignedIn) {
      // 登录结果未通过身份校验：保持当前缓存，不切换到该账号。
      return;
    }
    // 登录结果比在途的缓存恢复更新：递增 generation 丢弃旧响应。
    ++_generation;
    _account = account;
    _restoring = false;
    _loginExpired = false;
    _error = null;
    _status = '已登录：${account.displayName}';
    _notify();
    onAccountChanged?.call(scope);
  }

  /// 返回 false 表示方式与当前作用域不匹配、调用方应回滚选择。
  Future<bool> beginLogin(LoginMethod method) async {
    if (method.provider != _scope.provider || method.edition != _scope.edition) {
      return false;
    }
    if (method.isQr) {
      await login.startQr(method);
    } else {
      await login.startSms(method);
    }
    return true;
  }

  Future<void> cancelLogin() => login.cancel();

  Future<void> resetLogin() => login.reset();

  /// 退出登录：清账号缓存、停止播放、清最近播放（由 onLogout 承担）。
  Future<void> logout() async {
    final scope = _scope;
    if (!scope.supportsLogin) {
      return;
    }
    final token = ++_generation;
    await login.reset();
    try {
      await _store.clear(scope);
    } catch (_) {
      // 本机缓存清理失败不能阻塞退出：内存会话必须立即失效。
    }
    try {
      await _gateway.logout(scope);
    } catch (_) {
      // 本地退出优先；上游会话失效不应阻止用户退出。
    }
    if (_disposed) {
      return;
    }
    if (token == _generation && scope == _scope) {
      ++_revision;
      _account = Account.guest(scope.provider);
      _restoring = false;
      _loginExpired = false;
      _error = null;
      _status = '已退出登录';
      _notify();
    }
    onLogout?.call(scope);
  }

  /// 下游接口返回 301/401/800 时调用：只失效账号，不清本机歌单缓存。
  Future<void> markLoginExpired() async {
    final scope = _scope;
    if (_disposed || !scope.supportsLogin || !_account.isSignedIn) {
      return;
    }
    // 使在途的恢复/刷新失效，避免失效标记被迟到的成功响应覆盖。
    final token = ++_generation;
    await _markExpired(scope, token);
  }

  Future<void> _markExpired(AccountScope scope, int token) async {
    if (_disposed || token != _generation || scope != _scope) {
      return;
    }
    try {
      await _store.clear(scope);
    } catch (_) {
      // 缓存清理失败仍要标记失效，避免用户继续以旧身份操作。
    }
    if (_disposed || token != _generation || scope != _scope) {
      return;
    }
    _account = Account(provider: scope.provider, nickname: '登录已失效');
    _restoring = false;
    _loginExpired = true;
    _error = LoginFailureMessages.loginExpired;
    _status = LoginFailureMessages.loginExpired;
    _notify();
    onAccountChanged?.call(scope);
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    login.removeListener(_notify);
    login.dispose();
    super.dispose();
  }
}

/// 仅实现 AccountGateway、没有登录能力的适配器；正常应由 LoginGateway 注入。
class _UnsupportedLoginGateway implements LoginGateway {
  @override
  Future<Account> fetchAccount(AccountScope scope) async {
    throw MusicFailure.unsupported('当前网关不支持登录');
  }

  @override
  Future<void> logout(AccountScope scope) async {}

  @override
  Future<QrTicket> createQr({
    required LoginMethod method,
    required String timestamp,
  }) async {
    throw MusicFailure.unsupported('当前网关不支持登录');
  }

  @override
  Future<QrPollResult> checkQr({
    required LoginMethod method,
    required String key,
    required String timestamp,
  }) async {
    throw MusicFailure.unsupported('当前网关不支持登录');
  }

  @override
  Future<void> cancelQr({
    required LoginMethod method,
    required String key,
  }) async {}

  @override
  Future<void> sendSmsCode({required String phone}) async {
    throw MusicFailure.unsupported('当前网关不支持登录');
  }

  @override
  Future<Account> loginWithSms({
    required String phone,
    required String captcha,
  }) async {
    throw MusicFailure.unsupported('当前网关不支持登录');
  }
}
