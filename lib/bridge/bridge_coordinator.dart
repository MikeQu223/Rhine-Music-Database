/// BridgeCoordinator：把 BridgeChannel 的生命周期事件接到 BridgeWatchdog 与
/// MusicGateway，避免生产入口各接一半导致“重启了 Worker，但在途请求仍等 30 秒”。
library;

import 'dart:async';

import 'bridge_types.dart';
import 'bridge_watchdog.dart';
import 'music_gateway.dart';

class BridgeCoordinator {
  BridgeCoordinator({
    required BridgeChannel channel,
    required MusicGateway gateway,
    BridgeWatchdog? watchdog,
    void Function(BridgeHealth health, String detail)? onHealth,
  })  : _channel = channel,
        _gateway = gateway,
        _watchdog = watchdog ??
            BridgeWatchdog(
              restartWorker: channel.restart,
              failPending: gateway.failPending,
              onHealth: onHealth,
            );

  final BridgeChannel _channel;
  final MusicGateway _gateway;
  final BridgeWatchdog _watchdog;
  StreamSubscription<BridgeLifecycleEvent>? _lifecycle;

  BridgeWatchdog get watchdog => _watchdog;

  BridgeHealth get health => _watchdog.health;

  Future<void> start() async {
    _lifecycle ??= _channel.lifecycle.listen(_onLifecycle);
    _watchdog.start();
    try {
      await _channel.start();
    } catch (error) {
      _watchdog.handshakeFailed('Worker 启动失败：' + error.toString());
    }
  }

  void _onLifecycle(BridgeLifecycleEvent event) {
    switch (event.kind) {
      case BridgeLifecycleKind.ready:
        _watchdog.ready();
        break;
      case BridgeLifecycleKind.workerExited:
        _watchdog.workerExited(detail: event.detail);
        break;
      case BridgeLifecycleKind.runtimeExited:
        _watchdog.runtimeExited(event.detail);
        // watchdog 先失败在途请求（runtimeUnavailable），再让 gateway 永久拒绝新请求。
        _gateway.onRuntimeExited(event.detail);
        break;
      case BridgeLifecycleKind.handshakeFailed:
        _watchdog.handshakeFailed(event.detail);
        break;
    }
  }

  Future<void> dispose() async {
    await _lifecycle?.cancel();
    _lifecycle = null;
    _watchdog.dispose();
    await _gateway.dispose();
  }
}
