import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/gateways/gateway_runtime.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';

import '../../support/fake_bridge_channel.dart';

/// 同步抛错的通道，用于验证失败 Future 不会永久滞留。
class _SyncThrowingChannel extends FakeBridgeChannel {
  int attempts = 0;

  @override
  Future<void> start() {
    attempts += 1;
    throw StateError('channel start failed synchronously');
  }
}

class _MemoryCredentialStore implements CredentialStore {
  final Map<String, CredentialRecord> records = <String, CredentialRecord>{};
  int reads = 0;
  int writes = 0;
  int deletes = 0;
  bool failReads = false;
  bool failWrites = false;
  bool failDeletes = false;
  Completer<void>? readGate;

  String _key(MusicProvider provider, String edition) => provider.wire + ':' + edition;

  @override
  Future<CredentialRecord?> read(MusicProvider provider, {String edition = 'standard'}) async {
    reads += 1;
    if (failReads) {
      throw StateError('secure store offline');
    }
    // 先取快照再等待，模拟"读完但尚未应用"期间发生的登出。
    final record = records[_key(provider, edition)];
    final gate = readGate;
    if (gate != null) {
      await gate.future;
    }
    return record;
  }

  @override
  Future<void> write(CredentialRecord record) async {
    writes += 1;
    if (failWrites) {
      throw StateError('keychain locked');
    }
    records[_key(record.provider, record.edition)] = record;
  }

  @override
  Future<void> delete(MusicProvider provider, {String edition = 'standard'}) async {
    deletes += 1;
    if (failDeletes) {
      throw StateError('keychain busy');
    }
    records.remove(_key(provider, edition));
  }

  @override
  Future<void> clear() async {
    records.clear();
  }
}

class _Harness {
  _Harness() {
    runtime = GatewayRuntime(
      channelFactory: (AccountScope scope) {
        final channel = FakeBridgeChannel();
        channels.add(channel);
        return channel;
      },
      credentials: credentials,
      clock: () => DateTime.utc(2026, 11, 8, 10, 0),
    );
  }

  final _MemoryCredentialStore credentials = _MemoryCredentialStore();
  final List<FakeBridgeChannel> channels = <FakeBridgeChannel>[];
  late final GatewayRuntime runtime;
}

void main() {
  const netease = AccountScope(MusicProvider.netease);

  group('GatewayRuntime', () {
    test('ready 启动通道并复用同一网关', () async {
      final harness = _Harness();

      final gateway = await harness.runtime.ready(netease);

      expect(gateway.provider, MusicProvider.netease);
      expect(gateway.edition, 'standard');
      expect(harness.channels, hasLength(1));
      expect(harness.channels.single.started, isTrue);

      final again = await harness.runtime.ready(netease);

      expect(identical(again, gateway), isTrue);
      expect(harness.channels, hasLength(1));
      expect(harness.channels.single.startMessages, hasLength(1));

      await harness.runtime.dispose();
    });

    test('酷狗两个版本各自独立网关与通道', () async {
      final harness = _Harness();
      const standard = AccountScope(MusicProvider.kugou);
      const concept = AccountScope(MusicProvider.kugou, edition: KugouEdition.concept);

      final standardGateway = await harness.runtime.ready(standard);
      final conceptGateway = await harness.runtime.ready(concept);

      expect(identical(standardGateway, conceptGateway), isFalse);
      expect(standardGateway.edition, 'standard');
      expect(conceptGateway.edition, 'lite');
      expect(harness.channels, hasLength(2));
      expect(harness.credentials.reads, 2);
      expect(harness.runtime.scopeKeys, containsAll(<String>['kugou:standard', 'kugou:lite']));

      await harness.runtime.dispose();
    });

    test('从安全存储恢复凭据且只读一次', () async {
      final harness = _Harness();
      harness.credentials.records['netease:standard'] = const CredentialRecord(
        provider: MusicProvider.netease,
        edition: 'standard',
        uid: '9',
        cookies: <String, String>{'MUSIC_U': 'secure-token'},
      );

      final gateway = await harness.runtime.ready(netease);

      expect(gateway.cookies['MUSIC_U'], 'secure-token');
      expect(harness.credentials.reads, 1);

      await harness.runtime.ready(netease);

      expect(harness.credentials.reads, 1);

      await harness.runtime.dispose();
    });

    test('恢复失败不删除凭据，并允许下次重试', () async {
      final harness = _Harness();
      harness.credentials.records['netease:standard'] = const CredentialRecord(
        provider: MusicProvider.netease,
        edition: 'standard',
        uid: '9',
        cookies: <String, String>{'MUSIC_U': 'secure-token'},
      );
      harness.credentials.failReads = true;

      final gateway = await harness.runtime.ready(netease);

      expect(harness.credentials.records.containsKey('netease:standard'), isTrue);
      expect(gateway.cookies, isEmpty);

      harness.credentials.failReads = false;
      await harness.runtime.ready(netease);

      expect(gateway.cookies['MUSIC_U'], 'secure-token');
      expect(harness.credentials.reads, 2);

      await harness.runtime.dispose();
    });

    test('saveCredentials 写入快照，forget 清会话并删除凭据', () async {
      final harness = _Harness();
      final gateway = await harness.runtime.ready(netease);
      gateway.restoreCookies(<String, String>{'MUSIC_U': 'fresh-token'});
      const account = Account(
        provider: MusicProvider.netease,
        uid: '7',
        nickname: '登录用户',
        authenticated: true,
      );

      await harness.runtime.saveCredentials(netease, account);

      final saved = harness.credentials.records['netease:standard'];
      expect(saved, isNotNull);
      expect(saved?.uid, '7');
      expect(saved?.hasLogin, isTrue);
      expect(saved?.cookies['MUSIC_U'], 'fresh-token');
      expect(saved?.updatedAt, DateTime.utc(2026, 11, 8, 10, 0));

      await harness.runtime.forget(netease);

      expect(harness.credentials.records, isEmpty);
      expect(harness.credentials.deletes, 1);
      expect(gateway.cookies, isEmpty);

      await harness.runtime.dispose();
    });

    test('未登录账号不写入凭据', () async {
      final harness = _Harness();
      await harness.runtime.ready(netease);
      const guest = Account(provider: MusicProvider.netease, nickname: '未登录');

      await harness.runtime.saveCredentials(netease, guest);

      expect(harness.credentials.writes, 0);
      expect(harness.credentials.records, isEmpty);

      await harness.runtime.dispose();
    });

    test('安全存储写入失败只记日志，不打断登录', () async {
      final harness = _Harness();
      await harness.runtime.ready(netease);
      harness.runtime.gatewayFor(netease).restoreCookies(<String, String>{'MUSIC_U': 't'});
      harness.credentials.failWrites = true;
      const account = Account(
        provider: MusicProvider.netease,
        uid: '7',
        authenticated: true,
      );

      await harness.runtime.saveCredentials(netease, account);

      expect(harness.credentials.writes, 1);
      expect(harness.credentials.records, isEmpty);

      await harness.runtime.dispose();
    });

    test('平台与作用域不一致时拒绝保存', () async {
      final harness = _Harness();
      await harness.runtime.ready(netease);
      const account = Account(provider: MusicProvider.qq, uid: '1', authenticated: true);

      await expectLater(
        harness.runtime.saveCredentials(netease, account),
        throwsA(isA<MusicFailure>()),
      );
      expect(harness.credentials.writes, 0);
      await harness.runtime.dispose();
    });

    test('QQ 会话 cookie 经桥接写入后可保存与恢复', () async {
      final harness = _Harness();
      const qq = AccountScope(MusicProvider.qq);
      final gateway = await harness.runtime.ready(qq);
      gateway.restoreCookies(
        <String, String>{'qqmusic_session': 'qq-token'},
        qqSessions: <Object?>[
          <String, Object?>{'uin': '1'},
        ],
      );
      const account = Account(provider: MusicProvider.qq, uid: '1', authenticated: true);

      await harness.runtime.saveCredentials(qq, account);

      final saved = harness.credentials.records['qq:standard'];
      expect(saved, isNotNull);
      expect(saved?.hasLogin, isTrue);
      expect(saved?.cookies['qqmusic_session'], 'qq-token');
      expect(saved?.qqSessions, hasLength(1));
      await harness.runtime.dispose();
    });

    test('酷狗两个版本的凭据分别保存', () async {
      final harness = _Harness();
      const standard = AccountScope(MusicProvider.kugou);
      const concept = AccountScope(MusicProvider.kugou, edition: KugouEdition.concept);
      final standardGateway = await harness.runtime.ready(standard);
      final conceptGateway = await harness.runtime.ready(concept);
      standardGateway.restoreKugouCredential('standard', <String, Object?>{'token': 's'});
      conceptGateway.restoreKugouCredential('lite', <String, Object?>{'token': 'l'});

      await harness.runtime.saveCredentials(
        standard,
        const Account(provider: MusicProvider.kugou, uid: 's', authenticated: true),
      );
      await harness.runtime.saveCredentials(
        concept,
        const Account(provider: MusicProvider.kugou, uid: 'l', authenticated: true),
      );

      expect(harness.credentials.records['kugou:standard']?.kugouCredential?['token'], 's');
      expect(harness.credentials.records['kugou:lite']?.kugouCredential?['token'], 'l');
      await harness.runtime.dispose();
    });

    test('删除凭据失败时保留抑制标记，不用残留记录复活', () async {
      final harness = _Harness();
      harness.credentials.records['netease:standard'] = const CredentialRecord(
        provider: MusicProvider.netease,
        edition: 'standard',
        uid: '9',
        cookies: <String, String>{'MUSIC_U': 'secure-token'},
      );
      final gateway = await harness.runtime.ready(netease);
      harness.credentials.failDeletes = true;

      await expectLater(harness.runtime.forget(netease), throwsStateError);

      expect(harness.credentials.records.containsKey('netease:standard'), isTrue);
      await harness.runtime.ready(netease);
      expect(gateway.cookies, isEmpty);
      expect(harness.credentials.reads, 1);
      await harness.runtime.dispose();
    });

    test('登出后到达的旧凭据不会装回网关', () async {
      final harness = _Harness();
      harness.credentials.records['netease:standard'] = const CredentialRecord(
        provider: MusicProvider.netease,
        edition: 'standard',
        uid: '9',
        cookies: <String, String>{'MUSIC_U': 'stale'},
      );
      final gate = Completer<void>();
      harness.credentials.readGate = gate;

      final readyFuture = harness.runtime.ready(netease);
      await Future<void>.delayed(Duration.zero);
      expect(harness.credentials.reads, 1);

      await harness.runtime.forget(netease);
      gate.complete();
      final gateway = await readyFuture;

      expect(gateway.cookies, isEmpty);
      await harness.runtime.dispose();
    });

    test('启动同步抛错后清掉失败 Future，下次仍会重试', () async {
      final channel = _SyncThrowingChannel();
      final runtime = GatewayRuntime(
        channelFactory: (_) => channel,
        credentials: _MemoryCredentialStore(),
      );

      await expectLater(runtime.ready(netease), throwsStateError);
      await expectLater(runtime.ready(netease), throwsStateError);

      expect(channel.attempts, 2);
      await runtime.dispose();
    });

    test('dispose 并发调用幂等', () async {
      final harness = _Harness();
      await harness.runtime.ready(netease);

      await Future.wait(<Future<void>>[
        harness.runtime.dispose(),
        harness.runtime.dispose(),
      ]);

      expect(harness.channels.single.closed, isTrue);
      await harness.runtime.dispose();
    });

    test('dispose 关闭通道并拒绝继续取网关', () async {
      final harness = _Harness();
      await harness.runtime.ready(netease);

      await harness.runtime.dispose();

      expect(harness.channels.single.closed, isTrue);
      expect(harness.runtime.isDisposed, isTrue);
      expect(() => harness.runtime.gatewayFor(netease), throwsStateError);
    });
  });
}
