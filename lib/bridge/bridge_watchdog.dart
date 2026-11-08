/// BridgeWatchdog：Worker 退出、握手断开、请求超时的统一恢复策略。
/// runtime 仍存活时重启 Worker 会话；runtime 已退出则进入不可恢复状态。
library;

import 'dart:async';

import '../domain/music_failure.dart';
import 'bridge_types.dart';

class BridgeWatchdog {
  BridgeWatchdog({
    required Future<void> Function() restartWorker,
    required void Function(MusicFailure failure) failPending,
    void Function(BridgeHealth health, String detail)? onHealth,
    this.handshakeTimeout = const Duration(seconds: 8),
    this.restartWindow = const Duration(seconds: 10),
    this.maxRestarts = 3,
    DateTime Function()? clock,
  })  : _restartWorker = restartWorker,
        _failPending = failPending,
        _onHealth = onHealth,
        _clock = clock ?? DateTime.now;

  final Future<void> Function() _restartWorker;
  final void Function(MusicFailure failure) _failPending;
  final void Function(BridgeHealth health, String detail)? _onHealth;
  final DateTime Function() _clock;
  final Duration handshakeTimeout;
  final Duration restartWindow;
  final int maxRestarts;

  BridgeHealth _health = BridgeHealth.idle;
  Timer? _handshakeTimer;
  final List<DateTime> _restarts = <DateTime>[];
  bool _restarting = false;

  BridgeHealth get health => _health;

  bool get isUnrecoverable => _health == BridgeHealth.unrecoverable;

  void start() {
    if (isUnrecoverable) {
      return;
    }
    _enter(BridgeHealth.connecting, '等待 Worker 握手');
    _armHandshake();
  }

  void ready() {
    if (isUnrecoverable) {
      return;
    }
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    _restarts.clear();
    _restarting = false;
    _enter(BridgeHealth.ready, 'Worker 已就绪');
  }

  void requestTimedOut(String route) {
    // 请求超时由 gateway 自己结束该请求；这里只记录，不重启 Worker。
    _onHealth?.call(_health, '请求超时 ' + route);
  }

  void workerExited({int? code, String detail = ''}) {
    if (isUnrecoverable) {
      return;
    }
    _failPending(MusicFailure.workerExited());
    final reason = detail.isEmpty ? 'Worker 退出 code=' + (code?.toString() ?? 'null') : detail;
    _enter(BridgeHealth.restarting, reason);
    _restart();
  }

  void runtimeExited([String detail = '']) {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    _failPending(MusicFailure.runtimeUnavailable());
    _enter(BridgeHealth.unrecoverable, detail.isEmpty ? 'Node runtime 已退出' : detail);
  }

  void handshakeFailed([String detail = '']) {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    workerExited(detail: detail.isEmpty ? '握手超时' : detail);
  }

  Future<void> _restart() async {
    if (_restarting) {
      return;
    }
    _restarting = true;
    final now = _clock();
    _restarts.removeWhere((time) => now.difference(time) > restartWindow);
    _restarts.add(now);
    if (_restarts.length > maxRestarts) {
      _restarting = false;
      _giveUp('Worker 重启次数超过上限');
      return;
    }
    try {
      await _restartWorker();
      _restarting = false;
      start();
    } catch (error) {
      _restarting = false;
      _giveUp('Worker 重启失败：' + error.toString());
    }
  }

  /// Worker 无法重建只代表桥接不可用，不代表 Node runtime 已退出。
  /// 因此这里失败的是 workerExited（可重试），且不触发 gateway 的永久 dispose；
  /// 只有宿主明确报告 runtimeExited 才进入不可恢复的 runtimeUnavailable。
  void _giveUp(String detail) {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    _failPending(MusicFailure.workerExited());
    _enter(BridgeHealth.unrecoverable, detail);
  }

  void _armHandshake() {
    _handshakeTimer?.cancel();
    _handshakeTimer = Timer(handshakeTimeout, () => handshakeFailed());
  }

  void _enter(BridgeHealth health, String detail) {
    _health = health;
    _onHealth?.call(health, detail);
  }

  void dispose() {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
  }
}
