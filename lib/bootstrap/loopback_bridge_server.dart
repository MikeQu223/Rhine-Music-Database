import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// 回环地址与一次性令牌；Node 侧以 token 作为首行完成握手。
@immutable
class LoopbackBridgeEndpoint {
  const LoopbackBridgeEndpoint({required this.port, required this.token});

  final int port;
  final String token;

  String get host => InternetAddress.loopbackIPv4.address;

  @override
  String toString() => 'LoopbackBridgeEndpoint($host:$port)';
}

/// 握手失败：令牌不匹配、首行不是 JSON 或连接提前断开。
class LoopbackHandshakeException implements Exception {
  const LoopbackHandshakeException(this.message);

  final String message;

  @override
  String toString() => 'LoopbackHandshakeException: $message';
}

/// 已握手的单条 Node 运行时连接；消息按行 JSON 编解码。
class LoopbackBridgePeer {
  LoopbackBridgePeer._(this._socket, this._messages, this._subscription, this._controller);

  final Socket _socket;
  final Stream<Map<String, Object?>> _messages;
  final StreamSubscription<String> _subscription;
  final StreamController<Map<String, Object?>> _controller;
  bool _closed = false;

  /// 单订阅流：消息在首个 listen 之前会被缓冲。
  Stream<Map<String, Object?>> get messages => _messages;

  bool get isClosed => _closed;

  /// 发送一条 JSON 消息；连接已关闭时静默丢弃，避免退出竞态抛错。
  void send(Map<String, Object?> message) {
    if (_closed) {
      return;
    }
    try {
      _socket.add(utf8.encode('${jsonEncode(message)}\n'));
    } on StateError {
      _closed = true;
    } on IOException {
      _closed = true;
    }
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _subscription.cancel();
    await _controller.close();
    try {
      await _socket.flush();
      await _socket.close();
    } on IOException {
      _socket.destroy();
    } on StateError {
      _socket.destroy();
    }
  }
}

/// 只在 127.0.0.1 上监听一个一次性端口，供 Node 运行时主动连入。
class LoopbackBridgeServer {
  LoopbackBridgeServer._(this._server, this._token) {
    _subscription = _server.listen(
      _onConnection,
      onError: (Object error, StackTrace stackTrace) {
        if (!_connections.isCompleted) {
          _connections.completeError(error, stackTrace);
        }
      },
    );
  }

  /// 绑定 127.0.0.1:0；端口的实际值由系统分配。
  static Future<LoopbackBridgeServer> bind() async {
    final ServerSocket server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
      shared: false,
    );
    return LoopbackBridgeServer._(server, generateToken());
  }

  /// 生成 32 字节随机令牌（base64url，无填充）。
  static String generateToken([Random? random]) {
    final Random source = random ?? Random.secure();
    final List<int> bytes = List<int>.generate(32, (_) => source.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  final ServerSocket _server;
  final String _token;
  final Completer<Socket> _connections = Completer<Socket>();
  late final StreamSubscription<Socket> _subscription;
  LoopbackBridgePeer? _peer;
  bool _closed = false;

  int get port => _server.port;

  String get token => _token;

  String get host => InternetAddress.loopbackIPv4.address;

  LoopbackBridgeEndpoint get endpoint =>
      LoopbackBridgeEndpoint(port: port, token: token);

  bool get isClosed => _closed;

  bool get hasPeer => _peer != null;

  /// 等待 Node 连入并校验首行令牌；只允许一个连接。
  Future<LoopbackBridgePeer> accept({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (_closed) {
      throw StateError('回环服务已关闭');
    }
    if (_peer != null) {
      throw StateError('只允许一个 Node 运行时连接');
    }

    final Socket socket = await _connections.future.timeout(
      timeout,
      onTimeout: () => throw TimeoutException('等待 Node 运行时连接超时', timeout),
    );

    // 单订阅 controller 会缓冲 listen 之前的消息；Node 可能在 accept 返回前
    // 就写入回包，broadcast 会把它们静默丢弃。桥接通道只允许一个消费者。
    final StreamController<Map<String, Object?>> controller =
        StreamController<Map<String, Object?>>();
    final Completer<void> handshake = Completer<void>();
    late final StreamSubscription<String> subscription;

    subscription = socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (String line) {
        final Map<String, Object?>? message = _decode(line);
        if (!handshake.isCompleted) {
          if (message == null || message['token'] != _token) {
            handshake.completeError(
              const LoopbackHandshakeException('Node 运行时令牌不匹配'),
            );
            socket.destroy();
            return;
          }
          handshake.complete();
          return;
        }
        if (message == null) {
          controller.addError(FormatException('无法解析 Node 消息: $line'));
          return;
        }
        controller.add(message);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!handshake.isCompleted) {
          handshake.completeError(error, stackTrace);
        }
        controller.addError(error, stackTrace);
      },
      onDone: () {
        if (!handshake.isCompleted) {
          handshake.completeError(
            const LoopbackHandshakeException('Node 运行时在握手前断开'),
          );
        }
        controller.close();
      },
    );

    try {
      await handshake.future.timeout(timeout);
    } catch (_) {
      await subscription.cancel();
      socket.destroy();
      await controller.close();
      rethrow;
    }

    final LoopbackBridgePeer peer =
        LoopbackBridgePeer._(socket, controller.stream, subscription, controller);
    _peer = peer;
    return peer;
  }

  /// 关闭监听与当前连接；已关闭时幂等。
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _subscription.cancel();
    await _peer?.close();
    _peer = null;
    await _server.close();
  }

  void _onConnection(Socket socket) {
    if (_closed || _connections.isCompleted) {
      socket.destroy();
      return;
    }
    _connections.complete(socket);
  }
}

Map<String, Object?>? _decode(String line) {
  final String trimmed = line.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  try {
    final Object? value = jsonDecode(trimmed);
    if (value is Map) {
      return value.map<String, Object?>(
        (Object? key, Object? item) => MapEntry<String, Object?>(key.toString(), item),
      );
    }
  } on FormatException {
    return null;
  }
  return null;
}
