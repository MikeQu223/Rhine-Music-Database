/// 桥接层公共类型：通道抽象与生命周期事件；真实 NodeHost 由宿主层实现。
library;

enum BridgeHealth {
  idle,
  connecting,
  ready,
  restarting,
  unrecoverable,
}

enum BridgeLifecycleKind {
  ready,
  workerExited,
  runtimeExited,
  handshakeFailed,
}

class BridgeLifecycleEvent {
  const BridgeLifecycleEvent(this.kind, {this.detail = ''});

  final BridgeLifecycleKind kind;
  final String detail;
}

/// 单条 worker 响应；id 与请求 id 对应，body 为 MusicBridge 返回的 body。
class BridgeEnvelope {
  const BridgeEnvelope({
    required this.id,
    required this.body,
    this.cookies = const <String, String>{},
    this.qqSessions = const <Object?>[],
    this.kugouCredentials,
    this.credentialKey = '',
    this.raw = const <String, Object?>{},
  });

  final int id;
  final Map<String, Object?> body;
  final Map<String, String> cookies;
  final List<Object?> qqSessions;
  final Map<String, Object?>? kugouCredentials;
  final String credentialKey;
  final Map<String, Object?> raw;

  static BridgeEnvelope? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    if (id is! int) {
      return null;
    }
    final body = value['body'];
    if (body is! Map) {
      return null;
    }
    final cookies = <String, String>{};
    final rawCookies = value['cookies'];
    if (rawCookies is Map) {
      rawCookies.forEach((key, cookie) {
        if (cookie is String) {
          cookies[key.toString()] = cookie;
        }
      });
    }
    final sessions = <Object?>[];
    final rawSessions = value['qqSessions'];
    if (rawSessions is List) {
      sessions.addAll(rawSessions);
    }
    Map<String, Object?>? kugou;
    final rawKugou = value['kugouCredentials'];
    if (rawKugou is Map) {
      kugou = <String, Object?>{};
      rawKugou.forEach((key, item) => kugou![key.toString()] = item);
    }
    final normalizedBody = <String, Object?>{};
    body.forEach((key, item) => normalizedBody[key.toString()] = item);
    final normalizedRaw = <String, Object?>{};
    value.forEach((key, item) => normalizedRaw[key.toString()] = item);
    return BridgeEnvelope(
      id: id,
      body: normalizedBody,
      cookies: cookies,
      qqSessions: sessions,
      kugouCredentials: kugou,
      credentialKey: value['_credentialKey'] is String ? value['_credentialKey'] as String : '',
      raw: normalizedRaw,
    );
  }
}

/// 与 NodeHost 的连接抽象；宿主层用 ServerSocket + MethodChannel 实现。
abstract class BridgeChannel {
  Future<void> start();

  Stream<BridgeEnvelope> get envelopes;

  Stream<BridgeLifecycleEvent> get lifecycle;

  void send(Map<String, Object?> payload);

  /// 重启 worker 会话（Node runtime 仍存活时可用）。
  Future<void> restart();

  Future<void> close();
}

