/// 六种登录方式的唯一状态机。
///
/// 约束：
/// - 二维码每 1 秒轮询，最多 300 次；801 待扫、802 待确认、803 成功、800 过期。
/// - 任何异步结果都带 generation，取消/重开后旧结果不得回写。
/// - 取消二维码必须调用 `/login/qr/cancel`，并停止后续轮询。
/// - 短信重发冷却为应用侧 60 秒，不修改上游参数。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../domain/models/account.dart';
import '../../../domain/music_failure.dart';
import '../../../domain/provider.dart';
import '../domain/account_scope.dart';
import '../domain/account_store.dart';
import '../domain/login_clock.dart';
import '../domain/login_failure_messages.dart';
import '../domain/login_gateway.dart';
import '../domain/login_method.dart';
import '../domain/login_state.dart';

class LoginController extends ChangeNotifier {
  LoginController({
    required this.gateway,
    required this.store,
    this.clock = const SystemLoginClock(),
    this.onAuthenticated,
    this.pollInterval = const Duration(seconds: 1),
    this.maxPolls = 300,
    this.smsCooldown = const Duration(seconds: 60),
  });

  final LoginGateway gateway;
  final AccountStore store;
  final LoginClock clock;
  final void Function(AccountScope scope, Account account)? onAuthenticated;
  final Duration pollInterval;
  final int maxPolls;
  final Duration smsCooldown;

  LoginState _state = const LoginState();
  LoginTimer? _pollTimer;
  LoginTimer? _cooldownTimer;
  int _generation = 0;

  /// 每次开始登录/提交短信的意图号：被更新意图取代的一方不得回写状态。
  int _startIntent = 0;
  bool _polling = false;
  bool _disposed = false;

  LoginState get state => _state;

  bool get isBusy => _state.isBusy;

  /// 开始一种二维码登录；会先取消旧二维码，避免两个轮询同时存在。
  Future<void> startQr(LoginMethod method) async {
    if (!method.isQr) {
      throw ArgumentError.value(method, 'method', '不是二维码登录方式');
    }
    final intent = ++_startIntent;
    if (_state.cooldown > Duration.zero) {
      // 冷却期内不能重新生成，但必须把状态机切到本次选择的方式：
      // 否则面板会拿上一个方式的二维码/文案渲染，形成方式错配。
      _pollTimer?.cancel();
      _pollTimer = null;
      // 使在途的取消/创建结果失效，避免它们稍后覆盖本次冷却提示。
      ++_generation;
      _state = _state.copyWith(
        method: method,
        phase: LoginPhase.failed,
        status: LoginFailureMessages.rateLimited,
        error: LoginFailureMessages.rateLimited,
        qrImage: '',
        qrPayload: '',
        qrKey: '',
        pollCount: 0,
      );
      _notify();
      return;
    }
    await cancel(silent: true);
    if (_disposed || intent != _startIntent) {
      // 等待取消期间已被更新的开始/提交调用取代，不得再写状态。
      return;
    }
    final token = ++_generation;
    _state = LoginState(
      method: method,
      phase: LoginPhase.preparing,
      status: '准备二维码…',
      cooldown: _state.cooldown,
      smsCooldown: _state.smsCooldown,
      phone: _state.phone,
    );
    _notify();
    try {
      final ticket = await gateway.createQr(
        method: method,
        timestamp: _timestamp(),
      );
      if (token != _generation || _disposed) {
        // 创建结果已被取消/新意图取代：上游票据若已生成必须尽力回收，
        // 否则它会留在服务端成为无人轮询的孤儿二维码。
        await _cancelOrphanTicket(method, ticket);
        return;
      }
      if (ticket.key.isEmpty) {
        _fail('二维码读取失败');
        return;
      }
      // 网易云上游只返回 unikey（image 为空），二维码内容必须由本地按
      // Qt/src/Host.cpp:848 的固定前缀拼出；即使上游误带图片也不采用，
      // 保证展示的二维码与 key 严格一致。QQ/酷狗仍要求上游 data:image。
      final localPayload = method.provider == MusicProvider.netease
          ? QrLocalPayload.neteaseLogin(ticket.key)
          : null;
      if (localPayload == null &&
          (!ticket.image.startsWith('data:image/') ||
              !ticket.image.contains(';base64,'))) {
        _fail('二维码格式无效，请重新生成');
        return;
      }
      _state = _state.copyWith(
        phase: LoginPhase.waiting,
        qrKey: ticket.key,
        qrImage: localPayload == null ? ticket.image : '',
        qrPayload: localPayload?.value ?? '',
        status: method.scanHint,
        error: null,
        pollCount: 0,
      );
      _notify();
      _schedulePoll();
    } catch (error) {
      if (token == _generation && !_disposed) {
        _handleFailure(error);
      }
    }
  }

  /// 被取代的二维码创建结果：尽力取消上游票据，避免孤儿二维码。
  Future<void> _cancelOrphanTicket(LoginMethod method, QrTicket ticket) async {
    if (_disposed || ticket.key.isEmpty || _state.qrKey == ticket.key) {
      return;
    }
    try {
      await gateway.cancelQr(method: method, key: ticket.key);
    } catch (_) {
      // 孤儿票据清理是尽力而为：失败不影响本地状态。
    }
  }

  /// 进入短信表单；不会自动发短信。
  Future<void> startSms(LoginMethod method) async {
    if (!method.isSms) {
      throw ArgumentError.value(method, 'method', '不是短信登录方式');
    }
    final intent = ++_startIntent;
    await cancel(silent: true);
    if (_disposed || intent != _startIntent) {
      return;
    }
    ++_generation;
    _state = LoginState(
      method: method,
      phase: LoginPhase.idle,
      status: '请输入手机号获取验证码',
      cooldown: _state.cooldown,
      smsCooldown: _state.smsCooldown,
      phone: _state.phone,
    );
    _notify();
  }

  Future<void> sendSmsCode(String phone) async {
    final method = _state.method;
    if (method == null || !method.isSms) {
      return;
    }
    if (_state.phase == LoginPhase.preparing) {
      // 正在发送：忽略重复点击，避免重复消耗验证码配额。
      return;
    }
    final normalized = phone.trim();
    if (!_isValidPhone(normalized)) {
      _state = _state.copyWith(
        phase: LoginPhase.idle,
        error: '请输入有效的中国大陆手机号码',
        status: '请输入有效的中国大陆手机号码',
        phone: normalized,
      );
      _notify();
      return;
    }
    if (_state.smsCooldown > Duration.zero) {
      final message = '请等待 ${_state.smsCooldown.inSeconds} 秒后重发';
      _state = _state.copyWith(
        phase: LoginPhase.idle,
        error: message,
        status: message,
        phone: normalized,
      );
      _notify();
      return;
    }

    final token = _generation;
    _state = _state.copyWith(
      phase: LoginPhase.preparing,
      status: '正在发送短信验证码…',
      error: null,
      phone: normalized,
      smsCooldown: smsCooldown,
    );
    _notify();
    _startCooldownTicker();
    try {
      await gateway.sendSmsCode(phone: normalized);
      if (token != _generation || _disposed) {
        return;
      }
      _state = _state.copyWith(
        phase: LoginPhase.idle,
        status: '验证码已发送，请查看手机短信',
        error: null,
      );
      _notify();
    } catch (error) {
      if (token == _generation && !_disposed) {
        _handleFailure(error);
      }
    }
  }

  Future<void> submitSmsCode({
    required String phone,
    required String captcha,
  }) async {
    final method = _state.method;
    if (method == null || !method.isSms) {
      _state = _state.copyWith(
        phase: LoginPhase.failed,
        error: '请选择短信登录方式',
        status: '请选择短信登录方式',
      );
      _notify();
      return;
    }
    if (_state.phase == LoginPhase.confirming ||
        _state.phase == LoginPhase.preparing) {
      // 已在提交或正在发送验证码：忽略重复点击，避免并发创建登录会话
      // 或在发送未完成时提前提交。
      return;
    }
    final normalizedPhone = phone.trim();
    final normalizedCaptcha = captcha.trim();
    if (!_isValidPhone(normalizedPhone) || !_isValidCaptcha(normalizedCaptcha)) {
      const message = '请输入中国大陆手机号码和短信验证码';
      _state = _state.copyWith(
        phase: LoginPhase.idle,
        error: message,
        status: message,
        phone: normalizedPhone,
      );
      _notify();
      return;
    }

    final intent = ++_startIntent;
    await cancel(silent: true);
    if (_disposed || intent != _startIntent) {
      return;
    }
    final token = ++_generation;
    _state = _state.copyWith(
      method: method,
      phase: LoginPhase.confirming,
      status: '正在登录…',
      error: null,
      account: null,
      phone: normalizedPhone,
      pollCount: 0,
    );
    _notify();
    try {
      final account = await gateway.loginWithSms(
        phone: normalizedPhone,
        captcha: normalizedCaptcha,
      );
      if (token != _generation || _disposed) {
        return;
      }
      await _completeLogin(token, method, account);
    } catch (error) {
      if (token == _generation && !_disposed) {
        _handleFailure(error);
      }
    }
  }

  /// 取消当前登录。二维码会调用 `/login/qr/cancel`，并立即使旧轮询失效。
  Future<void> cancel({bool silent = false}) async {
    final method = _state.method;
    final key = _state.qrKey;
    final token = ++_generation;
    _pollTimer?.cancel();
    _pollTimer = null;
    _polling = false;
    if (method != null && method.isQr && key.isNotEmpty) {
      try {
        await gateway.cancelQr(method: method, key: key);
      } catch (_) {
        // 取消是尽力而为：即使上游失败也必须停止本地轮询。
      }
    }
    if (_disposed || token != _generation) {
      // 等待上游取消期间已有更新的开始/取消动作：本次取消不得回写状态。
      return;
    }
    _state = _state.copyWith(
      phase: silent ? LoginPhase.idle : LoginPhase.cancelled,
      status: silent ? '' : LoginFailureMessages.cancelled,
      error: null,
      account: null,
      qrImage: '',
      qrPayload: '',
      qrKey: '',
      pollCount: 0,
    );
    _notify();
  }

  /// 关闭登录面板时调用；不保留上一次的错误/二维码，但保留应用侧冷却。
  Future<void> reset() async {
    await cancel(silent: true);
    if (_disposed) {
      return;
    }
    _state = LoginState(
      cooldown: _state.cooldown,
      smsCooldown: _state.smsCooldown,
    );
    _notify();
  }

  void _schedulePoll() {
    if (_disposed || _pollTimer != null) {
      return;
    }
    final phase = _state.phase;
    if (phase != LoginPhase.waiting && phase != LoginPhase.scanned) {
      return;
    }
    final token = _generation;
    _pollTimer = clock.schedule(pollInterval, () {
      _pollTimer = null;
      if (token == _generation && !_disposed) {
        unawaited(_poll());
      }
    });
  }

  Future<void> _poll() async {
    if (_disposed || _polling) {
      return;
    }
    final method = _state.method;
    if (method == null || !method.isQr) {
      return;
    }
    if (_state.phase != LoginPhase.waiting && _state.phase != LoginPhase.scanned) {
      return;
    }
    final nextCount = _state.pollCount + 1;
    if (nextCount > maxPolls) {
      _expire(LoginFailureMessages.qrTimeout);
      return;
    }
    final token = _generation;
    final key = _state.qrKey;
    _polling = true;
    try {
      final result = await gateway.checkQr(
        method: method,
        key: key,
        timestamp: _timestamp(),
      );
      if (token != _generation || _disposed) {
        return;
      }
      if (_state.method != method) {
        // 二维码已切到其它方式：本轮结果不再回写，避免方式错配。
        return;
      }
      _state = _state.copyWith(pollCount: nextCount);

      if (result.isExpired) {
        _expire(result.message.isEmpty ? LoginFailureMessages.qrExpired : result.message);
        return;
      }
      if (result.isScanned) {
        _state = _state.copyWith(
          phase: LoginPhase.scanned,
          status: '已扫描，请在手机上确认',
          error: null,
        );
        _notify();
        _schedulePoll();
        return;
      }
      if (result.isSuccess) {
        _state = _state.copyWith(
          phase: LoginPhase.confirming,
          status: '正在确认登录…',
          error: null,
        );
        _notify();
        await _finishQrLogin(token, method);
        return;
      }
      if (result.isWaiting) {
        _state = _state.copyWith(
          phase: LoginPhase.waiting,
          status: method.scanHint,
          error: null,
        );
        _notify();
        if (nextCount >= maxPolls) {
          _expire(LoginFailureMessages.qrTimeout);
        } else {
          _schedulePoll();
        }
        return;
      }

      _handleFailure(
        result.failure ??
            MusicFailure(
              kind: MusicFailureKind.unknown,
              message: result.message.isEmpty ? LoginFailureMessages.generic : result.message,
            ),
      );
    } catch (error) {
      if (token == _generation && !_disposed) {
        _handleFailure(error);
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _finishQrLogin(int token, LoginMethod method) async {
    try {
      final account = await gateway.fetchAccount(method.scope);
      if (token != _generation || _disposed) {
        return;
      }
      await _completeLogin(token, method, account);
    } catch (error) {
      if (token == _generation && !_disposed) {
        _handleFailure(error);
      }
    }
  }

  Future<void> _completeLogin(
    int token,
    LoginMethod method,
    Account account,
  ) async {
    if (_disposed || token != _generation) {
      return;
    }
    if (account.provider != method.provider) {
      _fail('登录返回的平台与预期不一致');
      return;
    }
    if (!account.isSignedIn) {
      // 缺少 uid/authenticated 的账号不能进入登录成功态，更不能写回缓存。
      _fail(LoginFailureMessages.invalidAccount);
      return;
    }
    try {
      await store.write(method.scope, account);
    } catch (_) {
      if (token == _generation && !_disposed) {
        _fail('登录信息保存失败，请重试');
      }
      return;
    }
    if (token != _generation || _disposed) {
      // 写盘期间用户已取消或切换平台：撤销这次迟到写入，避免下次启动
      // 把从未完成登录的账号当成已登录。仅当缓存仍是本账号时才清理。
      try {
        final current = await store.read(method.scope);
        if (current == account) {
          await store.clear(method.scope);
        }
      } catch (_) {
        // 回滚失败不能掩盖取消/切换的最终状态。
      }
      return;
    }
    _pollTimer?.cancel();
    _pollTimer = null;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _state = _state.copyWith(
      phase: LoginPhase.success,
      account: account,
      status: '已登录：${account.displayName}',
      error: null,
      qrImage: '',
      qrPayload: '',
      qrKey: '',
      cooldown: Duration.zero,
      smsCooldown: Duration.zero,
    );
    _notify();
    onAuthenticated?.call(method.scope, account);
  }

  void _handleFailure(Object error) {
    final failure = error is MusicFailure
        ? error
        : const MusicFailure(
            kind: MusicFailureKind.unknown,
            // 不把异常 toString（可能含 socket/堆栈细节）暴露给用户。
            message: LoginFailureMessages.generic,
          );
    final message = LoginFailureMessages.forFailure(
      failure,
      method: _state.method,
    );
    final retryAfter = LoginFailureMessages.retryAfter(failure);
    _pollTimer?.cancel();
    _pollTimer = null;
    _state = _state.copyWith(
      phase: LoginPhase.failed,
      error: message,
      status: message,
      qrImage: '',
      qrPayload: '',
      qrKey: '',
      cooldown: retryAfter > Duration.zero ? retryAfter : _state.cooldown,
      smsCooldown: retryAfter > Duration.zero && _state.isSms
          ? retryAfter
          : _state.smsCooldown,
    );
    if (retryAfter > Duration.zero) {
      _startCooldownTicker();
    }
    _notify();
  }

  void _expire(String message) {
    ++_generation;
    _pollTimer?.cancel();
    _pollTimer = null;
    _state = _state.copyWith(
      phase: LoginPhase.expired,
      status: message,
      error: message,
      qrImage: '',
      qrPayload: '',
      qrKey: '',
    );
    _notify();
  }

  void _fail(String message) {
    _pollTimer?.cancel();
    _pollTimer = null;
    _state = _state.copyWith(
      phase: LoginPhase.failed,
      status: message,
      error: message,
      account: null,
      qrImage: '',
      qrPayload: '',
      qrKey: '',
    );
    _notify();
  }

  void _startCooldownTicker() {
    _cooldownTimer?.cancel();
    if (_state.cooldown <= Duration.zero && _state.smsCooldown <= Duration.zero) {
      return;
    }
    void tick() {
      if (_disposed) {
        return;
      }
      final nextQr = _state.cooldown - const Duration(seconds: 1);
      final nextSms = _state.smsCooldown - const Duration(seconds: 1);
      _state = _state.copyWith(
        cooldown: nextQr > Duration.zero ? nextQr : Duration.zero,
        smsCooldown: nextSms > Duration.zero ? nextSms : Duration.zero,
      );
      _notify();
      if (_state.cooldown <= Duration.zero && _state.smsCooldown <= Duration.zero) {
        _cooldownTimer = null;
        return;
      }
      _cooldownTimer = clock.schedule(const Duration(seconds: 1), tick);
    }

    _cooldownTimer = clock.schedule(const Duration(seconds: 1), tick);
  }

  String _timestamp() => clock.now().millisecondsSinceEpoch.toString();

  bool _isValidPhone(String value) => RegExp(r'^1[0-9]{10}$').hasMatch(value);

  bool _isValidCaptcha(String value) => RegExp(r'^[0-9]{4,8}$').hasMatch(value);

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    _pollTimer?.cancel();
    _cooldownTimer?.cancel();
    super.dispose();
  }
}
