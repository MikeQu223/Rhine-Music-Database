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
    this.hasQqSessions = false,
    this.kugouCredentials,
    this.credentialKey = '',
    this.raw = const <String, Object?>{},
  });

  final int id;
  final Map<String, Object?> body;
  final Map<String, String> cookies;
  final List<Object?> qqSessions;

  /// worker 是否随本条响应下发了 qqSessions 数组；空数组代表清空会话，
  /// 与「字段缺席/非数组」必须区分，否则退出登录后旧会话会一直残留。
  final bool hasQqSessions;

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
    final cookies = _parseCookies(value['cookies']);
    final sessions = <Object?>[];
    final rawSessions = value['qqSessions'];
    // 只有明确的数组才算 worker 下发了 QQ 会话；null、字符串或对象
    // 属于畸形数据，按「字段缺席」处理，不能用来清空已有会话。
    final hasSessions = rawSessions is List;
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
      hasQqSessions: hasSessions,
      kugouCredentials: kugou,
      credentialKey: value['_credentialKey'] is String ? value['_credentialKey'] as String : '',
      raw: normalizedRaw,
    );
  }

  /// worker 回传的是 Set-Cookie 字符串数组（如 "MUSIC_U=abc; Path=/; HttpOnly"），
  /// 也兼容测试/旧宿主使用的 name→value 映射。
  static Map<String, String> _parseCookies(Object? value) {
    final cookies = <String, String>{};
    if (value is Map) {
      value.forEach((key, cookie) {
        if (cookie is String) {
          cookies[key.toString()] = cookie;
        }
      });
      return cookies;
    }
    if (value is List) {
      for (final entry in value) {
        if (entry is! String) {
          continue;
        }
        final pair = entry.split(';').first.trim();
        final separator = pair.indexOf('=');
        if (separator <= 0) {
          continue;
        }
        final name = pair.substring(0, separator).trim();
        if (name.isEmpty) {
          continue;
        }
        cookies[name] = pair.substring(separator + 1);
      }
    }
    return cookies;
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

