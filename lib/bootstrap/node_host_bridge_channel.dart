import 'dart:async';
import 'dart:convert';

import '../bridge/bridge_types.dart';
import 'loopback_bridge_server.dart';
import 'node_host.dart';
import 'rhine_environment.dart';

/// 桥接启动失败；不伪造“已连接”状态。
class BridgeStartException implements Exception {
  const BridgeStartException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'BridgeStartException: $message';
}

/// 把 Android NodeHost 与回环 ServerSocket 组装成 [BridgeChannel]。
///
/// 启动顺序（计划 §3.2）：
/// 1. `prepare()` 解包 Node 运行时并取得路径；
/// 2. Dart 先绑定 127.0.0.1:0，得到端口和一次性令牌；
/// 3. `start(port, token)` 交给 NodeHost，Node 运行时主动连回并首行出示令牌；
/// 4. Dart 发送 `start` 命令（session/script/env/stderrLog），等待 `started`；
/// 5. Worker 的 JSON 行经 base64 转为 [BridgeEnvelope]，失败经 [BridgeLifecycleEvent] 上报。
class NodeHostBridgeChannel implements BridgeChannel {
  NodeHostBridgeChannel({
    required NodeHostChannel nodeHost,
    RhineEnvironment Function(NodeHostPrepared prepared)? environment,
    this.session = 'music',
    this.handshakeTimeout = const Duration(seconds: 20),
    this.sessionTimeout = const Duration(seconds: 20),
    String? stderrLog,
    void Function(String message)? log,
  })  : _nodeHost = nodeHost,
        _environmentBuilder = environment ?? _defaultEnvironment,
        _stderrLog = stderrLog,
        _log = log ?? _ignore;

  final NodeHostChannel _nodeHost;
  final RhineEnvironment Function(NodeHostPrepared prepared) _environmentBuilder;
  final String session;
  final Duration handshakeTimeout;
  final Duration sessionTimeout;
  final String? _stderrLog;
  final void Function(String message) _log;

  final StreamController<BridgeEnvelope> _envelopes =
      StreamController<BridgeEnvelope>.broadcast();
  final StreamController<BridgeLifecycleEvent> _lifecycle =
      StreamController<BridgeLifecycleEvent>.broadcast();

  LoopbackBridgeServer? _server;
  LoopbackBridgePeer? _peer;
  StreamSubscription<Map<String, Object?>>? _peerMessages;
  StreamSubscription<NodeHostRuntimeEvent>? _nodeEvents;
  NodeHostPrepared? _prepared;
  Completer<void>? _sessionReady;
  Future<void>? _starting;
  int _generation = 0;
  bool _ready = false;
  bool _closed = false;

  /// Worker 会话名；重启时生成新名字，避免把上一代 finished 当成当前失败。
  String get _workerSession =>
      _generation == 0 ? session : '$session-$_generation';

  static RhineEnvironment _defaultEnvironment(NodeHostPrepared prepared) {
    return RhineEnvironment(
      tmpDir: prepared.tmpDir,
      qqDeviceStatePath: prepared.qqStatePath,
      kugouDeviceStatePath: prepared.kugouStatePath,
    );
  }

  static void _ignore(String message) {}

  @override
  Stream<BridgeEnvelope> get envelopes => _envelopes.stream;

  @override
  Stream<BridgeLifecycleEvent> get lifecycle => _lifecycle.stream;

  @override
  Future<void> start() {
    if (_closed) {
      return Future<void>.error(const BridgeStartException('桥接通道已关闭'));
    }
    if (_ready) {
      return Future<void>.value();
    }
    final Future<void>? pending = _starting;
    if (pending != null) {
      return pending;
    }
    final Future<void> attempt = _bootstrap();
    _starting = attempt;
    return attempt.whenComplete(() {
      if (identical(_starting, attempt)) {
        _starting = null;
      }
    });
  }

  Future<void> _bootstrap() async {
    final NodeHostPrepared prepared;
    try {
      prepared = await _nodeHost.prepare();
    } on NodeHostException catch (error) {
      throw BridgeStartException('NodeHost 解包失败：${error.message}', cause: error);
    }
    if (!prepared.isComplete) {
      throw const BridgeStartException('NodeHost prepare() 返回的路径不完整');
    }
    _prepared = prepared;
    _listenNodeHost();

    final LoopbackBridgeServer server = await LoopbackBridgeServer.bind();
    _server = server;

    try {
      await _nodeHost.start(port: server.port, token: server.token);
    } catch (error) {
      await server.close();
      _server = null;
      throw BridgeStartException('NodeHost.start 失败：$error', cause: error);
    }

    final LoopbackBridgePeer peer;
    try {
      peer = await server.accept(timeout: handshakeTimeout);
    } catch (error) {
      await server.close();
      _server = null;
      throw BridgeStartException('Node 运行时未建立回环连接：$error', cause: error);
    }
    _peer = peer;
    _peerMessages = peer.messages.listen(
      _onPeerMessage,
      onError: _onPeerError,
      onDone: _onPeerDone,
    );

    try {
      await _startSession();
    } catch (_) {
      await peer.close();
      if (identical(_peer, peer)) {
        _peer = null;
      }
      await server.close();
      if (identical(_server, server)) {
        _server = null;
      }
      rethrow;
    }
  }

  /// 复用已握手连接，仅重启 Worker（不重启 Node 运行时）。
  @override
  Future<void> restart() async {
    if (_closed) {
      throw const BridgeStartException('桥接通道已关闭');
    }
    final LoopbackBridgePeer? peer = _peer;
    if (peer == null) {
      throw const BridgeStartException('Node 运行时未连接，无法只重启 Worker');
    }
    _ready = false;
    peer.send(<String, Object?>{'type': 'stop', 'session': _workerSession});
    _generation += 1;
    await _startSession();
  }

  Future<void> _startSession() async {
    final NodeHostPrepared? prepared = _prepared;
    final LoopbackBridgePeer? peer = _peer;
    if (prepared == null || peer == null) {
      throw const BridgeStartException('Node 运行时尚未准备');
    }

    final RhineEnvironment environment = _environmentBuilder(prepared);
    if (!environment.isComplete) {
      throw const BridgeStartException('Node 环境路径不完整');
    }

    final Completer<void> ready = Completer<void>();
    _sessionReady = ready;
    try {
      peer.send(<String, Object?>{
        'type': 'start',
        'session': _workerSession,
        'script': prepared.workerPath,
        'env': environment.toWorkerEnvironment(),
        'stderrLog': _stderrLog ?? '${prepared.tmpDir}/worker.log',
      });
      await ready.future.timeout(
        sessionTimeout,
        onTimeout: () => throw const BridgeStartException('Worker 启动超时'),
      );
    } on BridgeStartException {
      rethrow;
    } catch (error) {
      throw BridgeStartException('Worker 启动失败：$error', cause: error);
    } finally {
      if (identical(_sessionReady, ready)) {
        _sessionReady = null;
      }
    }

    if (_closed) {
      return;
    }
    _ready = true;
    _emitLifecycle(BridgeLifecycleKind.ready);
  }

  @override
  void send(Map<String, Object?> payload) {
    final LoopbackBridgePeer? peer = _peer;
    if (_closed || peer == null) {
      _log('丢弃请求：Node 运行时未连接');
      return;
    }
    peer.send(<String, Object?>{
      'type': 'input',
      'session': _workerSession,
      'data': base64Encode(utf8.encode(jsonEncode(payload))),
    });
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _ready = false;
    final LoopbackBridgePeer? peer = _peer;
    _peer = null;
    if (peer != null) {
      peer.send(<String, Object?>{'type': 'stop', 'session': _workerSession});
      await peer.close();
    }
    await _peerMessages?.cancel();
    _peerMessages = null;
    await _nodeEvents?.cancel();
    _nodeEvents = null;
    await _server?.close();
    _server = null;
    await _envelopes.close();
    await _lifecycle.close();
  }

  void _listenNodeHost() {
    _nodeEvents ??= _nodeHost.events.listen(
      _onNodeEvent,
      onError: (Object error) {
        _log('NodeHost 事件流错误：$error');
      },
    );
  }

  void _onNodeEvent(NodeHostRuntimeEvent event) {
    if (_closed) {
      return;
    }
    switch (event.type) {
      case NodeHostEventType.prepareStarted:
        _log('Node 运行时开始解包');
        return;
      case NodeHostEventType.extractProgress:
        _log('解包进度：${event.bytes ?? 0}/${event.total ?? 0}');
        return;
      case NodeHostEventType.prepareFinished:
        _log('解包完成：${event.bundleVersion}');
        return;
      case NodeHostEventType.prepareFailed:
        _log('解包失败：${event.message}');
        return;
      case NodeHostEventType.runtimeStarted:
        _log('Node 运行时已启动：端口 ${event.port}');
        return;
      case NodeHostEventType.runtimeExited:
        _fail(
          BridgeLifecycleKind.runtimeExited,
          'Node 运行时已退出（code: ${event.exitCode}）',
        );
        unawaited(_teardownConnection());
        return;
      case NodeHostEventType.unknown:
        _log('未知 NodeHost 事件');
        return;
    }
  }

  void _onPeerMessage(Map<String, Object?> message) {
    switch (message['type']) {
      case 'started':
        final Completer<void>? ready = _sessionReady;
        if (ready != null && !ready.isCompleted) {
          ready.complete();
        }
        return;
      case 'output':
        _onOutput(message['data']);
        return;
      case 'stderr':
        _log('Worker stderr：${message['data']}');
        return;
      case 'error':
        _fail(
          BridgeLifecycleKind.workerExited,
          '${message['detail'] ?? 'Worker 错误'}',
        );
        return;
      case 'finished':
        _fail(
          BridgeLifecycleKind.workerExited,
          'Worker 已退出（code: ${message['exitCode']}）',
        );
        return;
      case 'system-trust':
        _log('Worker 请求 system-trust');
        return;
      default:
        _log('未知 Node 消息：${message['type']}');
        return;
    }
  }

  void _onOutput(Object? data) {
    if (data is! String || data.isEmpty) {
      return;
    }
    final String line;
    try {
      line = utf8.decode(base64Decode(data));
    } on FormatException catch (error) {
      _log('Worker 输出不是有效 base64：$error');
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException catch (error) {
      _log('Worker 输出不是有效 JSON：$error');
      return;
    }
    final BridgeEnvelope? envelope = BridgeEnvelope.tryParse(decoded);
    if (envelope == null) {
      _log('无法解析 Worker 回包');
      return;
    }
    if (!_envelopes.isClosed) {
      _envelopes.add(envelope);
    }
  }

  void _onPeerError(Object error) {
    _fail(BridgeLifecycleKind.workerExited, '回环连接错误：$error');
    unawaited(_teardownConnection());
  }

  void _onPeerDone() {
    _peerMessages = null;
    if (_closed) {
      return;
    }
    _fail(BridgeLifecycleKind.runtimeExited, '回环连接已断开');
    unawaited(_teardownConnection());
  }

  void _fail(BridgeLifecycleKind kind, String detail) {
    _ready = false;
    final Completer<void>? ready = _sessionReady;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(BridgeStartException(detail));
    }
    _emitLifecycle(kind, detail);
  }

  Future<void> _teardownConnection() async {
    final LoopbackBridgePeer? peer = _peer;
    _peer = null;
    await _peerMessages?.cancel();
    _peerMessages = null;
    await peer?.close();
    await _server?.close();
    _server = null;
  }

  void _emitLifecycle(BridgeLifecycleKind kind, [String detail = '']) {
    if (!_lifecycle.isClosed) {
      _lifecycle.add(BridgeLifecycleEvent(kind, detail: detail));
    }
  }
}
