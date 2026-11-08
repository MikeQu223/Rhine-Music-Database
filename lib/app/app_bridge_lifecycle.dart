/// 生命周期重放：BridgeCoordinator 在通道已 ready 后才订阅时，仍能看到最后一次状态。
///
/// 通道的 lifecycle 是 broadcast 且不重放；生产组合根为了避免 watchdog 把
/// “原生启动失败”自动重试成不可恢复，会先启动通道再启动协调器。这个包装层
/// 在构造时就开始记录，并把最后一次事件重放给每个新订阅者。
library;

import 'dart:async';

import '../bridge/bridge_types.dart';

class LifecycleReplayChannel implements BridgeChannel {
  LifecycleReplayChannel(this._inner) {
    _subscription = _inner.lifecycle.listen(
      _record,
      onError: (Object error, StackTrace stack) {
        for (final StreamController<BridgeLifecycleEvent> listener
            in List<StreamController<BridgeLifecycleEvent>>.of(_listeners)) {
          listener.addError(error, stack);
        }
      },
    );
  }

  final BridgeChannel _inner;
  final Set<StreamController<BridgeLifecycleEvent>> _listeners =
      <StreamController<BridgeLifecycleEvent>>{};
  late final StreamSubscription<BridgeLifecycleEvent> _subscription;
  BridgeLifecycleEvent? _latest;
  bool _disposed = false;

  @override
  Future<void> start() => _inner.start();

  @override
  Stream<BridgeEnvelope> get envelopes => _inner.envelopes;

  @override
  Stream<BridgeLifecycleEvent> get lifecycle {
    late StreamController<BridgeLifecycleEvent> controller;
    controller = StreamController<BridgeLifecycleEvent>(
      onListen: () {
        if (_disposed) {
          return;
        }
        _listeners.add(controller);
        final BridgeLifecycleEvent? latest = _latest;
        if (latest != null) {
          controller.add(latest);
        }
      },
      onCancel: () {
        _listeners.remove(controller);
      },
    );
    return controller.stream;
  }

  @override
  void send(Map<String, Object?> payload) => _inner.send(payload);

  @override
  Future<void> restart() => _inner.restart();

  @override
  Future<void> close() => _inner.close();

  void _record(BridgeLifecycleEvent event) {
    _latest = event;
    for (final StreamController<BridgeLifecycleEvent> listener
        in List<StreamController<BridgeLifecycleEvent>>.of(_listeners)) {
      if (!listener.isClosed) {
        listener.add(event);
      }
    }
  }

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await _subscription.cancel();
    for (final StreamController<BridgeLifecycleEvent> listener
        in List<StreamController<BridgeLifecycleEvent>>.of(_listeners)) {
      await listener.close();
    }
    _listeners.clear();
  }
}
