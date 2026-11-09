import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/gateways/gateway_runtime.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';

import '../../support/fake_bridge_channel.dart';

/// 租约 epoch 归登出所有：登出之后，旧租约既不能提交内存态，也不能把凭据
/// 写回磁盘；而登出之后重新登录必须能正常解除抑制。
void main() {
  late FakeBridgeChannel channel;
  late _GatedStore store;
  late List<String> logs;
  late List<KugouEdition> editions;
  late GatewayRuntime runtime;

  setUp(() {
    channel = FakeBridgeChannel();
    store = _GatedStore();
    logs = <String>[];
    editions = <KugouEdition>[];
    runtime = GatewayRuntime(
      channel: channel,
      credentials: store,
      onEditionChanged: (edition) async => editions.add(edition),
      log: logs.add,
      clock: () => DateTime.utc(2026, 11, 8, 10),
    );
  });

  tearDown(() => runtime.dispose());

  /// 登录回包：账号接口返回 uid 与昵称，并带上 [cookies]。
  void answerLogin({
    String uid = 'u1',
    String nickname = '听歌的人',
    Map<String, String> cookies = const <String, String>{'MUSIC_U': 'abc'},
  }) {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      reply.respond(
        id,
        <String, Object?>{
          'code': 200,
          'value': <Object?>[uid, nickname],
        },
        cookies: cookies,
      );
    };
  }

  test('短信登录在途登出：迟到的账号提交被拒绝且不复活会话', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    answerLogin();

    final entered = Completer<void>();
    final resume = Completer<void>();
    final signIn = runtime.withGateway(scope, (gateway) async {
      entered.complete();
      await resume.future;
      // 上游短信校验此刻才回来。
      final account = await gateway.account();
      runtime.rememberAccountScope(scope, account);
      await runtime.saveCredentials(scope, account);
      return account;
    });
    await entered.future;

    final forgetting = runtime.forget(scope);
    final expectation = expectLater(
      signIn,
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.kind,
          'kind',
          MusicFailureKind.cancelled,
        ),
      ),
    );
    resume.complete();
    await expectation;
    await forgetting;

    expect(store.writes, 0, reason: '旧租约不能再把凭据写进安全存储');
    expect(store.records, isEmpty);
    expect(runtime.scopeForAccount(Account.guest(MusicProvider.netease)), isNull);

    final cookies = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(cookies, isEmpty, reason: '登出后的作用域不能被迟到的旧租约带回来');
    expect(store.reads, 1, reason: '抑制标记生效，不再额外读盘');
  });

  test('安全存储在途登出：旧租约的提交被丢弃并删掉刚落盘的记录', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    answerLogin();

    final gate = Completer<void>();
    store.writeGate = gate;
    final entered = Completer<void>();
    final signIn = runtime.withGateway(scope, (gateway) async {
      final account = await gateway.account();
      entered.complete();
      await runtime.saveCredentials(scope, account);
      return account;
    });
    await entered.future;
    await pumpEventQueue();
    expect(store.writes, 1, reason: '写盘已经开始并卡在安全存储里');

    final forgetting = runtime.forget(scope);
    gate.complete();
    await signIn;
    await forgetting;

    expect(store.records, isEmpty, reason: '旧租约刚落盘的记录必须被删掉');
    expect(store.deletes, 2, reason: '一次回滚旧写，一次由登出删除');
    expect(
      logs.any((line) => line.startsWith('credential.write-discarded')),
      isTrue,
    );

    // 切到别的平台，逼运行时清空网关再从快照/存储装回。
    store.records['qq:standard'] = _record(
      MusicProvider.qq,
      cookies: <String, String>{'qqmusic_session': 'q'},
    );
    await runtime.withGateway(
      AccountScope.forProvider(MusicProvider.qq),
      (gateway) async {},
    );
    final cookies = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(cookies, isEmpty, reason: '登出后的作用域不能被旧快照或残留记录带回来');
  });

  test('登出后的嵌套租约必须拒绝而不是复用旧网关', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    answerLogin();

    final entered = Completer<void>();
    final resume = Completer<void>();
    final outer = runtime.withGateway(scope, (gateway) async {
      entered.complete();
      await resume.future;
      return runtime.withGateway(
        scope,
        (nested) async => Map<String, String>.of(nested.cookies),
      );
    });
    await entered.future;

    final forgetting = runtime.forget(scope);
    final expectation = expectLater(
      outer,
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.kind,
          'kind',
          MusicFailureKind.cancelled,
        ),
      ),
    );
    resume.complete();
    await expectation;
    await forgetting;

    expect(store.writes, 0);
    expect(store.deletes, 1);
  });

  test('登出后旧租约结束时不再把轮换结果写回磁盘', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    var rotated = false;
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      if ((request['route']! as String).endsWith('/account')) {
        reply.respond(
          id,
          <String, Object?>{
            'code': 200,
            'value': <Object?>['u1', '听歌的人'],
          },
          cookies: <String, String>{'MUSIC_U': 'abc'},
        );
        return;
      }
      rotated = true;
      reply.respond(
        id,
        <String, Object?>{'code': 200},
        cookies: <String, String>{'MUSIC_U': 'rotated'},
      );
    };

    final gate = Completer<void>();
    store.writeGate = gate;
    final entered = Completer<void>();
    final signIn = runtime.withGateway(scope, (gateway) async {
      final account = await gateway.account();
      entered.complete();
      await runtime.saveCredentials(scope, account);
      await gateway.raw('/rotate', dedupe: false);
      return account;
    });
    await entered.future;
    await pumpEventQueue();

    final forgetting = runtime.forget(scope);
    gate.complete();
    await signIn;
    await forgetting;

    expect(rotated, isTrue);
    expect(store.writes, 1, reason: '只有被丢弃的那次写盘；结束时不能再补写一次');
    expect(
      logs.any((line) => line.startsWith('credential.rotated-persisted')),
      isFalse,
    );
    expect(store.records, isEmpty);
  });

  test('登出删盘失败保持抑制，跨作用域往返后也不会被残留记录登回去', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );
    store.records['qq:standard'] = _record(
      MusicProvider.qq,
      cookies: <String, String>{'qqmusic_session': 'q'},
    );
    await runtime.withGateway(scope, (gateway) async {});
    expect(store.reads, 1);

    store.failDeletes = true;
    await expectLater(runtime.forget(scope), throwsA(isA<StateError>()));
    expect(store.records.containsKey('netease:standard'), isTrue);

    await runtime.withGateway(
      AccountScope.forProvider(MusicProvider.qq),
      (gateway) async {},
    );
    final cookies = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(cookies, isEmpty);
    expect(store.reads, 2, reason: 'netease 仍被抑制，不再读残留记录');

    store.failDeletes = false;
    await runtime.forget(scope);
    expect(store.records.containsKey('netease:standard'), isFalse);
  });

  test('登出后重新登录可以解除抑制并写回新的凭据', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'old'},
    );
    await runtime.withGateway(scope, (gateway) async {});
    await runtime.forget(scope);
    expect(store.records, isEmpty);
    final readsAfterForget = store.reads;

    answerLogin(uid: 'u2', nickname: '新账号', cookies: const <String, String>{'MUSIC_U': 'fresh'});
    final account = await runtime.withGateway(scope, (gateway) async {
      final signedIn = await gateway.account();
      await runtime.saveCredentials(scope, signedIn);
      return signedIn;
    });
    expect(account.uid, 'u2');
    expect(store.records['netease:standard']!.cookies['MUSIC_U'], 'fresh');
    expect(store.records['netease:standard']!.uid, 'u2');

    // 切到别的平台再回来，必须装回新会话，而不是继续被抑制。
    store.records['qq:standard'] = _record(
      MusicProvider.qq,
      cookies: <String, String>{'qqmusic_session': 'q'},
    );
    await runtime.withGateway(
      AccountScope.forProvider(MusicProvider.qq),
      (gateway) async {},
    );
    final cookies = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(cookies['MUSIC_U'], 'fresh');
    expect(store.reads, readsAfterForget + 1, reason: '只补读一次其他平台记录');
  });

  test('登出一个作用域不会误杀其他平台与酷狗另一版本', () async {
    final netease = AccountScope.forProvider(MusicProvider.netease);
    final standard = AccountScope.forProvider(MusicProvider.kugou);
    final concept = AccountScope.forProvider(
      MusicProvider.kugou,
      edition: KugouEdition.concept,
    );
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );
    store.records['kugou:standard'] = _record(
      MusicProvider.kugou,
      kugouCredential: <String, Object?>{'token': 'standard'},
    );
    store.records['kugou:lite'] = _record(
      MusicProvider.kugou,
      edition: 'lite',
      kugouCredential: <String, Object?>{'token': 'concept'},
    );

    await runtime.withGateway(netease, (gateway) async {});
    await runtime.forget(netease);

    expect(store.records.containsKey('netease:standard'), isFalse);
    expect(store.records.containsKey('kugou:standard'), isTrue);
    expect(store.records.containsKey('kugou:lite'), isTrue);
    expect(store.deletes, 1);

    final standardCredential = await runtime.withGateway(
      standard,
      (gateway) async => gateway.currentKugouCredential,
    );
    expect(standardCredential, <String, Object?>{'token': 'standard'});

    final conceptCredential = await runtime.withGateway(
      concept,
      (gateway) async => gateway.currentKugouCredential,
    );
    expect(conceptCredential, <String, Object?>{'token': 'concept'});
  });

  test('登出排队在活动租约之后：不自我死锁，后续新登录不被误删', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    answerLogin();

    final entered = Completer<void>();
    final release = Completer<void>();
    var forgetDone = false;
    final hold = runtime.withGateway(scope, (gateway) async {
      entered.complete();
      await release.future;
    });
    await entered.future;

    final forgetting = runtime.forget(scope);
    unawaited(forgetting.whenComplete(() => forgetDone = true));
    await pumpEventQueue();
    expect(forgetDone, isFalse, reason: '登出必须等活动租约结束，不能等待自身');
    expect(store.deletes, 0, reason: '删除凭据排在活动租约之后');

    final queued = runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    release.complete();
    await hold;
    await forgetting;
    expect(await queued, isEmpty);
    expect(store.deletes, 1);

    // 登出完成后重新登录：写盘必须成功，且不会被迟到的旧租约清理误删。
    answerLogin(uid: 'u3', nickname: '再登录', cookies: const <String, String>{'MUSIC_U': 'again'});
    await runtime.withGateway(scope, (gateway) async {
      final account = await gateway.account();
      await runtime.saveCredentials(scope, account);
    });
    expect(store.records['netease:standard']!.cookies['MUSIC_U'], 'again');
    expect(store.deletes, 1, reason: '新登录的凭据不能被旧租约的清理删掉');
  });

  test('旧租约写入的记录删不掉时如实抛出，不假装提交成功', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    answerLogin();

    final gate = Completer<void>();
    store.writeGate = gate;
    final entered = Completer<void>();
    final signIn = runtime.withGateway(scope, (gateway) async {
      final account = await gateway.account();
      entered.complete();
      await runtime.saveCredentials(scope, account);
      return account;
    });
    await entered.future;
    await pumpEventQueue();
    expect(store.writes, 1);

    final forgetting = runtime.forget(scope);
    final forgetExpectation = expectLater(
      forgetting,
      throwsA(isA<StateError>()),
    );
    final signInExpectation = expectLater(signIn, throwsA(isA<StateError>()));
    store.failDeletes = true;
    gate.complete();
    await signInExpectation;
    await forgetExpectation;

    expect(store.records.containsKey('netease:standard'), isTrue);

    store.failDeletes = false;
    final cookies = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(cookies, isEmpty, reason: '抑制标记仍在，残留记录不会把账号登回去');

    await runtime.forget(scope);
    expect(store.records.containsKey('netease:standard'), isFalse);
  });
}

CredentialRecord _record(
  MusicProvider provider, {
  Map<String, String> cookies = const <String, String>{},
  List<Object?> qqSessions = const <Object?>[],
  Map<String, Object?>? kugouCredential,
  String edition = 'standard',
}) =>
    CredentialRecord(
      provider: provider,
      edition: edition,
      uid: 'uid-' + provider.wire,
      cookies: cookies,
      qqSessions: qqSessions,
      kugouCredential: kugouCredential,
      updatedAt: DateTime.utc(2026, 11, 8, 9),
    );

/// 可卡住写/删的安全存储：用来制造「写盘在途时登出」的交错。
class _GatedStore implements CredentialStore {
  final Map<String, CredentialRecord> records = <String, CredentialRecord>{};
  final List<String> events = <String>[];
  int reads = 0;
  int writes = 0;
  int deletes = 0;
  bool failDeletes = false;
  Completer<void>? writeGate;
  Completer<void>? deleteGate;

  String _key(MusicProvider provider, String edition) =>
      provider.wire + ':' + edition;

  @override
  Future<CredentialRecord?> read(
    MusicProvider provider, {
    String edition = 'standard',
  }) async {
    reads++;
    events.add('read:' + _key(provider, edition));
    return records[_key(provider, edition)];
  }

  @override
  Future<void> write(CredentialRecord record) async {
    writes++;
    events.add('write:' + _key(record.provider, record.edition));
    final gate = writeGate;
    if (gate != null) {
      writeGate = null;
      await gate.future;
    }
    records[_key(record.provider, record.edition)] = record;
  }

  @override
  Future<void> delete(
    MusicProvider provider, {
    String edition = 'standard',
  }) async {
    deletes++;
    events.add('delete:' + _key(provider, edition));
    final gate = deleteGate;
    if (gate != null) {
      deleteGate = null;
      await gate.future;
    }
    if (failDeletes) {
      throw StateError('delete failed');
    }
    records.remove(_key(provider, edition));
  }

  @override
  Future<void> clear() async {
    records.clear();
  }
}
