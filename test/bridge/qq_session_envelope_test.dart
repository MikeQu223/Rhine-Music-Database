import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';

/// 允许测试投递「完全不带 qqSessions 键」或畸形值的原始 worker 响应；
/// 共享 FakeBridgeChannel.respond 只表达缺席与数组两种形态。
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

Map<String, Object?> _searchBody() => <String, Object?>{
      'code': 200,
      'value': <String, Object?>{
        'items': <Object?>[],
        'total': 0,
      },
    };

void main() {
  late _RawEnvelopeChannel channel;
  late MusicGateway gateway;

  setUp(() {
    channel = _RawEnvelopeChannel();
    gateway = MusicGateway(
      channel: channel,
      provider: MusicProvider.qq,
      requestTimeout: const Duration(seconds: 30),
      log: (String message) {},
      clock: () => DateTime(2026, 1, 1),
    );
  });

  tearDown(() async {
    await gateway.dispose();
  });

  test('只有数组才视为显式下发 qqSessions', () {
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

    // 键存在但值不是数组：畸形数据按缺席处理，不能清空已有会话。
    for (final malformed in <Object?>[
      null,
      'broken',
      <String, Object?>{'token': 'x'},
    ]) {
      final envelope = BridgeEnvelope.tryParse(<String, Object?>{
        'id': 4,
        'body': <String, Object?>{'code': 200},
        'qqSessions': malformed,
      });
      expect(envelope, isNotNull);
      expect(
        envelope!.hasQqSessions,
        isFalse,
        reason: '非数组值不能用来清空会话: ' + malformed.toString(),
      );
      expect(envelope.qqSessions, isEmpty);
    }
  });

  test('显式 qqSessions: [] 清空会话但保留登录 cookie', () async {
    gateway.restoreCookies(
      <String, String>{'qqmusic_session': 'qq-token'},
      qqSessions: <Object?>['stale'],
    );

    final pending = gateway.account();
    final first = channel.lastRequest['cookies']! as Map<String, Object?>;
    expect(first['__qqSessions'], <Object?>['stale']);

    channel.reply(channel.lastId, withQqSessions: true);
    await pending;
    expect(gateway.qqSessions, isEmpty);
    expect(gateway.qqSession, 'qq-token');

    final next = gateway.search('after-clear');
    final cookies = channel.lastRequest['cookies']! as Map<String, Object?>;
    // QQ 请求始终带键；空数组让 worker 明确清空，而不是省略后保留旧值。
    expect(cookies['__qqSessions'], <Object?>[]);
    channel.reply(channel.lastId, body: _searchBody());
    await next;
  });

  test('响应缺 qqSessions 键时保留已恢复的 QQ 会话', () async {
    gateway.restoreCookies(
      <String, String>{'qqmusic_session': 'qq-token'},
      qqSessions: <Object?>['keep'],
    );

    final pending = gateway.account();
    channel.reply(channel.lastId);
    await pending;
    expect(gateway.qqSessions, <Object?>['keep']);

    final next = gateway.search('keep');
    final cookies = channel.lastRequest['cookies']! as Map<String, Object?>;
    expect(cookies['__qqSessions'], <Object?>['keep']);
    channel.reply(channel.lastId, body: _searchBody());
    await next;
  });

  test('QQ 请求即使没有会话也携带空数组', () async {
    final pending = gateway.search('empty');
    final cookies = channel.lastRequest['cookies']! as Map<String, Object?>;
    expect(cookies.containsKey('__qqSessions'), isTrue);
    expect(cookies['__qqSessions'], <Object?>[]);
    channel.reply(channel.lastId, body: _searchBody());
    await pending;
  });

  test('QQ 会话按 provider 隔离，netease 响应不能改写', () async {
    gateway.restoreCookies(
      <String, String>{'qqmusic_session': 'qq-token'},
      qqSessions: <Object?>['qq-session'],
    );

    final qqPending = gateway.account();
    expect(
      (channel.lastRequest['cookies']! as Map<String, Object?>)['__qqSessions'],
      <Object?>['qq-session'],
    );
    channel.reply(channel.lastId);
    await qqPending;

    gateway.setProvider(MusicProvider.netease);
    final neteasePending = gateway.account();
    final neteaseCookies = channel.lastRequest['cookies'];
    if (neteaseCookies != null) {
      expect(
        (neteaseCookies as Map<String, Object?>).containsKey('__qqSessions'),
        isFalse,
      );
    }
    channel.reply(
      channel.lastId,
      withQqSessions: true,
      qqSessions: <Object?>['injected'],
    );
    await neteasePending;
    expect(gateway.qqSessions, isEmpty);

    gateway.setProvider(MusicProvider.qq);
    final again = gateway.account();
    expect(
      (channel.lastRequest['cookies']! as Map<String, Object?>)['__qqSessions'],
      <Object?>['qq-session'],
    );
    channel.reply(channel.lastId);
    await again;
  });

  test('切换来源后迟到的 QQ 响应不会改写会话', () async {
    gateway.restoreCookies(
      <String, String>{'qqmusic_session': 'qq-token'},
      qqSessions: <Object?>['keep'],
    );

    final pending = gateway.account();
    final expectation = expectLater(pending, throwsA(isA<MusicFailure>()));
    gateway.setProvider(MusicProvider.netease);
    channel.reply(
      channel.lastId,
      withQqSessions: true,
      qqSessions: <Object?>['stale'],
    );
    await expectation;

    gateway.setProvider(MusicProvider.qq);
    expect(gateway.qqSessions, <Object?>['keep']);
  });

  test('退出登录清空所有来源的 QQ 会话，切回 QQ 不会重发旧会话', () async {
    gateway.restoreCookies(
      <String, String>{'qqmusic_session': 'qq-token'},
      qqSessions: <Object?>['stale'],
    );
    gateway.setProvider(MusicProvider.netease);
    // cookie jar 是全局的：netease 退出会清掉 qqmusic_session，
    // 因此 QQ 会话桶也不能留下，否则切回 QQ 会带着没有登录态的旧会话。
    gateway.clearSession();
    gateway.setProvider(MusicProvider.qq);

    expect(gateway.qqSessions, isEmpty);
    final pending = gateway.search('after-logout');
    final cookies = channel.lastRequest['cookies']! as Map<String, Object?>;
    expect(cookies['__qqSessions'], <Object?>[]);
    expect(cookies.containsKey('qqmusic_session'), isFalse);
    channel.reply(channel.lastId, body: _searchBody());
    await pending;
  });
}
