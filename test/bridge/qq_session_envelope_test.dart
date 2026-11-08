import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';

/// 允许测试投递「完全不带 qqSessions 键」的原始 worker 响应；
/// 共享 FakeBridgeChannel.respond 总是写入该键，表达不了缺席形态。
class _RawEnvelopeChannel implements BridgeChannel {
  final StreamController<BridgeEnvelope> _envelopes =
      StreamController<BridgeEnvelope>.broadcast();
  final StreamController<BridgeLifecycleEvent> _lifecycle =
      StreamController<BridgeLifecycleEvent>.broadcast();

  final List<Map<String, Object?>> sent = <Map<String, Object?>>[];

  @override
  Future<void> start() async {}

  @override
  Stream<BridgeEnvelope> get envelopes => _envelopes.stream;

  @override
  Stream<BridgeLifecycleEvent> get lifecycle => _lifecycle.stream;

  @override
  void send(Map<String, Object?> payload) {
    sent.add(payload);
  }

  @override
  Future<void> restart() async {}

  @override
  Future<void> close() async {
    await _envelopes.close();
    await _lifecycle.close();
  }

  Map<String, Object?> get lastRequest => sent.last;

  int get lastId => sent.last['id']! as int;

  /// [withQqSessions] 为 false 时响应里没有 qqSessions 键。
  void reply(
    int id, {
    Map<String, Object?>? body,
    bool withQqSessions = false,
    List<Object?> qqSessions = const <Object?>[],
  }) {
    final envelope = BridgeEnvelope.tryParse(<String, Object?>{
      'id': id,
      'body': body ?? <String, Object?>{'code': 200, 'value': <Object?>['1', '昵称']},
      if (withQqSessions) 'qqSessions': qqSessions,
    });
    if (envelope == null) {
      throw StateError('测试响应不符合 BridgeEnvelope 协议');
    }
    _envelopes.add(envelope);
  }
}

void main() {
  late _RawEnvelopeChannel channel;
  late MusicGateway gateway;

  setUp(() {
    channel = _RawEnvelopeChannel();
    gateway = MusicGateway(
      channel: channel,
      requestTimeout: const Duration(seconds: 30),
      log: (String message) {},
      clock: () => DateTime(2026, 1, 1),
    );
  });

  tearDown(() async {
    await gateway.dispose();
  });

  test('BridgeEnvelope 用 containsKey 区分缺席、清空与有值', () {
    final absent = BridgeEnvelope.tryParse(<String, Object?>{
      'id': 1,
      'body': <String, Object?>{'code': 200},
    });
    expect(absent, isNotNull);
    expect(absent!.hasQqSessions, isFalse);
    expect(absent.qqSessions, isEmpty);

    final cleared = BridgeEnvelope.tryParse(<String, Object?>{
      'id': 2,
      'body': <String, Object?>{'code': 200},
      'qqSessions': <Object?>[],
    });
    expect(cleared!.hasQqSessions, isTrue);
    expect(cleared.qqSessions, isEmpty);

    final present = BridgeEnvelope.tryParse(<String, Object?>{
      'id': 3,
      'body': <String, Object?>{'code': 200},
      'qqSessions': <Object?>['s1', 2],
    });
    expect(present!.hasQqSessions, isTrue);
    expect(present.qqSessions, <Object?>['s1', 2]);

    // 键存在但值不是数组：仍是一次显式下发，只是内容为空。
    final malformed = BridgeEnvelope.tryParse(<String, Object?>{
      'id': 4,
      'body': <String, Object?>{'code': 200},
      'qqSessions': 'broken',
    });
    expect(malformed!.hasQqSessions, isTrue);
    expect(malformed.qqSessions, isEmpty);
  });

  test('显式 qqSessions: [] 在响应到达时清空旧 QQ 会话', () async {
    gateway.restoreCookies(
      <String, String>{'MUSIC_U': 'token'},
      qqSessions: <Object?>['stale'],
    );
    expect(channel.sent, isEmpty);

    final pending = gateway.account();
    final first = channel.lastRequest['cookies']! as Map<String, Object?>;
    expect(first['__qqSessions'], <Object?>['stale']);

    channel.reply(channel.lastId, withQqSessions: true);
    await pending;
    expect(gateway.qqSessions, isEmpty);

    final next = gateway.search('after-clear');
    final cookies = channel.lastRequest['cookies']! as Map<String, Object?>;
    expect(cookies.containsKey('__qqSessions'), isFalse);
    channel.reply(
      channel.lastId,
      body: <String, Object?>{
        'code': 200,
        'value': <String, Object?>{'items': <Object?>[], 'total': 0},
      },
    );
    await next;
  });

  test('响应缺 qqSessions 键时保留已恢复的 QQ 会话', () async {
    gateway.restoreCookies(
      <String, String>{'MUSIC_U': 'token'},
      qqSessions: <Object?>['keep'],
    );

    final pending = gateway.account();
    channel.reply(channel.lastId);
    await pending;
    expect(gateway.qqSessions, <Object?>['keep']);

    final next = gateway.search('keep');
    final cookies = channel.lastRequest['cookies']! as Map<String, Object?>;
    expect(cookies['__qqSessions'], <Object?>['keep']);
    channel.reply(
      channel.lastId,
      body: <String, Object?>{
        'code': 200,
        'value': <String, Object?>{'items': <Object?>[], 'total': 0},
      },
    );
    await next;
  });
}
