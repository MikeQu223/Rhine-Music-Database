import 'dart:async';

import 'package:rhine_music_database/bridge/bridge_types.dart';

/// 测试用桥接通道：记录请求并允许测试同步回包。
class FakeBridgeChannel implements BridgeChannel {
  final StreamController<BridgeEnvelope> _envelopes =
      StreamController<BridgeEnvelope>.broadcast();
  final StreamController<BridgeLifecycleEvent> _lifecycle =
      StreamController<BridgeLifecycleEvent>.broadcast();

  final List<Map<String, Object?>> sent = <Map<String, Object?>>[];
  final List<Map<String, Object?>> startMessages = <Map<String, Object?>>[];
  int restarts = 0;
  bool closed = false;
  bool started = false;

  /// 测试可在 send 内同步调用 respond。
  void Function(Map<String, Object?> request, FakeBridgeChannel channel)? onSend;

  @override
  Future<void> start() async {
    started = true;
    startMessages.add(<String, Object?>{'type': 'start'});
  }

  @override
  Stream<BridgeEnvelope> get envelopes => _envelopes.stream;

  @override
  Stream<BridgeLifecycleEvent> get lifecycle => _lifecycle.stream;

  @override
  void send(Map<String, Object?> payload) {
    sent.add(payload);
    onSend?.call(payload, this);
  }

  @override
  Future<void> restart() async {
    restarts++;
  }

  @override
  Future<void> close() async {
    closed = true;
    await _envelopes.close();
    await _lifecycle.close();
  }

  void respond(
    int id,
    Map<String, Object?> body, {
    Map<String, String> cookies = const <String, String>{},
    List<Object?> qqSessions = const <Object?>[],
    Map<String, Object?>? kugouCredentials,
    String credentialKey = '',
  }) {
    _envelopes.add(BridgeEnvelope(
      id: id,
      body: body,
      cookies: cookies,
      qqSessions: qqSessions,
      kugouCredentials: kugouCredentials,
      credentialKey: credentialKey,
    ));
  }

  void respondValue(int id, Object? value) {
    respond(id, <String, Object?>{'code': 200, 'value': value});
  }

  void emitLifecycle(BridgeLifecycleKind kind, {String detail = ''}) {
    _lifecycle.add(BridgeLifecycleEvent(kind, detail: detail));
  }

  Map<String, Object?> get lastRequest => sent.last;

  int get lastId => sent.last['id']! as int;

  String get lastRoute => sent.last['route']! as String;
}
