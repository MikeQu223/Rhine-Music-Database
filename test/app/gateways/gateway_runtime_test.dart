import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/gateways/gateway_runtime.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';

import '../../support/fake_bridge_channel.dart';

void main() {
  late FakeBridgeChannel channel;
  late _MemoryStore store;
  late List<String> logs;
  late List<KugouEdition> editions;
  late GatewayRuntime runtime;

  setUp(() {
    channel = FakeBridgeChannel();
    store = _MemoryStore();
    logs = <String>[];
    editions = <KugouEdition>[];
    runtime = GatewayRuntime(
      channel: channel,
      credentials: store,
      onEditionChanged: (edition) async {
        editions.add(edition);
      },
      log: logs.add,
      clock: () => DateTime.utc(2026, 11, 8, 10),
    );
  });

  tearDown(() => runtime.dispose());

  void answerAccount({String uid = 'u1', String nickname = '听歌的人'}) {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      if ((request['route']! as String).endsWith('/account')) {
        reply.respondValue(id, <Object?>[uid, nickname]);
      } else {
        reply.respondValue(id, <String, Object?>{'items': <Object?>[], 'total': 0});
      }
    };
  }

  test('单一通道只启动一次，跨平台仍复用同一个网关', () async {
    answerAccount();

    final netease = await runtime.fetchAccount(AccountScope.forProvider(MusicProvider.netease));
    final qq = await runtime.fetchAccount(AccountScope.forProvider(MusicProvider.qq));

    expect(channel.startMessages, hasLength(1));
    expect(channel.sent.map((request) => request['route']), <String>[
      '/native/netease/account',
      '/native/qq/account',
    ]);
    expect(netease.provider, MusicProvider.netease);
    expect(qq.provider, MusicProvider.qq);
    expect(runtime.scopeKeys, <String>['netease', 'qq']);
  });

  test('租约串行：前一个 action 未结束时绝不安装另一个账号', () async {
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );
    store.records['qq:standard'] = _record(
      MusicProvider.qq,
      cookies: <String, String>{'qqmusic_session': 'q'},
      qqSessions: <Object?>[<String, Object?>{'uin': 1}],
    );

    final release = Completer<void>();
    final entered = Completer<void>();
    var secondEntered = false;
    Map<String, String>? firstCookies;
    List<Object?>? firstSessions;

    final first = runtime.withGateway(
      AccountScope.forProvider(MusicProvider.netease),
      (gateway) async {
        firstCookies = Map<String, String>.of(gateway.cookies);
        firstSessions = List<Object?>.of(gateway.qqSessions);
        entered.complete();
        await release.future;
      },
    );
    await entered.future;

    final second = runtime.withGateway(
      AccountScope.forProvider(MusicProvider.qq),
      (gateway) async {
        secondEntered = true;
        return <Object?>[
          Map<String, String>.of(gateway.cookies),
          List<Object?>.of(gateway.qqSessions),
        ];
      },
    );

    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(secondEntered, isFalse, reason: '第二个租约必须等待第一个 action 完成');

    release.complete();
    await first;
    final seen = await second;
    final secondCookies = seen[0]! as Map<String, String>;
    final secondSessions = seen[1]! as List<Object?>;

    expect(firstCookies, <String, String>{'MUSIC_U': 'n'});
    expect(firstSessions, isEmpty);
    expect(secondCookies, <String, String>{'qqmusic_session': 'q'});
    expect(secondSessions, hasLength(1));
  });

  test('切回旧作用域时从快照恢复，cookie 与 QQ 会话都不串台', () async {
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );
    store.records['qq:standard'] = _record(
      MusicProvider.qq,
      cookies: <String, String>{'qqmusic_session': 'q'},
      qqSessions: <Object?>[<String, Object?>{'uin': 2}],
    );

    final neteaseFirst = await runtime.withGateway(
      AccountScope.forProvider(MusicProvider.netease),
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    final qqSeen = await runtime.withGateway(
      AccountScope.forProvider(MusicProvider.qq),
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    final neteaseAgain = await runtime.withGateway(
      AccountScope.forProvider(MusicProvider.netease),
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    final neteaseSessions = await runtime.withGateway(
      AccountScope.forProvider(MusicProvider.netease),
      (gateway) async => List<Object?>.of(gateway.qqSessions),
    );

    expect(neteaseFirst, <String, String>{'MUSIC_U': 'n'});
    expect(qqSeen, <String, String>{'qqmusic_session': 'q'});
    expect(neteaseAgain, <String, String>{'MUSIC_U': 'n'});
    expect(neteaseSessions, isEmpty);
  });

  test('酷狗版本切换先通知 worker，再切换网关；同一版本不重复通知', () async {
    answerAccount();
    final standard = AccountScope.forProvider(
      MusicProvider.kugou,
      edition: KugouEdition.standard,
    );
    final concept = AccountScope.forProvider(
      MusicProvider.kugou,
      edition: KugouEdition.concept,
    );

    await runtime.withGateway(standard, (gateway) async {
      expect(gateway.edition, 'standard');
    });
    await runtime.withGateway(concept, (gateway) async {
      expect(gateway.edition, 'lite');
    });
    await runtime.withGateway(concept, (gateway) async {
      expect(gateway.edition, 'lite');
    });
    await runtime.withGateway(standard, (gateway) async {
      expect(gateway.edition, 'standard');
    });

    expect(editions, <KugouEdition>[
      KugouEdition.standard,
      KugouEdition.concept,
      KugouEdition.standard,
    ]);
  });

  test('凭据只恢复一次；读取失败不标记 settled，下次租约重试', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );
    store.failReads = true;

    final first = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(first, isEmpty);
    expect(store.reads, 1);
    expect(logs.any((line) => line.startsWith('credential.restore-failed')), isTrue);

    store.failReads = false;
    final second = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(second, <String, String>{'MUSIC_U': 'n'});
    expect(store.reads, 2);

    await runtime.withGateway(scope, (gateway) async {});
    await runtime.withGateway(scope, (gateway) async {});
    expect(store.reads, 2, reason: '恢复成功后不再重复读安全存储');
  });

  test('切到新作用域读凭据失败后，切回旧作用域仍从快照恢复', () async {
    final netease = AccountScope.forProvider(MusicProvider.netease);
    final qq = AccountScope.forProvider(MusicProvider.qq);
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );

    await runtime.withGateway(netease, (gateway) async {});
    store.failReads = true;
    final qqCookies = await runtime.withGateway(
      qq,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(qqCookies, isEmpty);

    store.failReads = false;
    final neteaseCookies = await runtime.withGateway(
      netease,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(neteaseCookies, <String, String>{'MUSIC_U': 'n'});
  });

  test('saveCredentials 只写网关实际持有的会话，未登录不写', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      if ((request['route']! as String) == '/native/netease/account') {
        reply.respond(
          id,
          <String, Object?>{'code': 200, 'value': <Object?>['u9', '九号']},
          cookies: <String, String>{'MUSIC_U': 'abc'},
        );
      } else {
        reply.respondValue(id, <String, Object?>{'code': 200});
      }
    };

    await runtime.withGateway(scope, (gateway) async {
      final account = await gateway.account();
      await runtime.saveCredentials(scope, account);
    });

    expect(store.writes, 1);
    final saved = store.records['netease:standard']!;
    expect(saved.uid, 'u9');
    expect(saved.cookies, <String, String>{'MUSIC_U': 'abc'});
    expect(store.reads, 1, reason: '首次安装读一次；成功写入后的租约直接用内存快照');

    await runtime.withGateway(scope, (gateway) async {
      await runtime.saveCredentials(scope, Account.guest(MusicProvider.netease));
    });
    expect(store.writes, 1);
    expect(logs.any((line) => line.startsWith('credential.skip-unsigned')), isTrue);
  });

  test('写安全存储失败只记录日志，不打断已成功的登录', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    store.failWrites = true;
    final account = const Account(
      provider: MusicProvider.netease,
      uid: 'u1',
      nickname: 'n',
      authenticated: true,
    );
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );

    await runtime.withGateway(scope, (gateway) async {
      await runtime.saveCredentials(scope, account);
    });

    expect(store.writes, 1);
    expect(logs.any((line) => line.startsWith('credential.write-failed')), isTrue);
  });

  test('登出清空当前作用域，旧快照不会把会话带回来', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );

    await runtime.withGateway(scope, (gateway) async {});
    await runtime.forget(scope);
    expect(store.deletes, 1);
    expect(store.records.containsKey('netease:standard'), isFalse);

    final cookies = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(cookies, isEmpty);
    expect(store.reads, 1, reason: '登出后的作用域被抑制，不再读旧记录');
  });

  test('租约内退出登录立即拒绝，不会排队等待自身', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    await runtime.withGateway(scope, (gateway) async {
      await expectLater(runtime.forget(scope), throwsA(isA<StateError>()));
    });
    expect(store.deletes, 0);
    expect(channel.sent, isEmpty);
  });

  test('租约结束后，租约内创建的迟到回调仍可正常登出', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    final done = Completer<void>();
    await runtime.withGateway(scope, (gateway) async {
      Timer(const Duration(milliseconds: 10), () async {
        try {
          await runtime.forget(scope);
          done.complete();
        } catch (error, stack) {
          done.completeError(error, stack);
        }
      });
    });
    await done.future;
    expect(store.deletes, 1);
  });

  test('删除凭据失败如实抛出，并保持抑制避免旧凭据复活', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'n'},
    );
    await runtime.withGateway(scope, (gateway) async {});
    store.failDeletes = true;

    await expectLater(runtime.forget(scope), throwsA(isA<StateError>()));
    expect(store.deletes, 1);

    final cookies = await runtime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(cookies, isEmpty);
    expect(store.reads, 1);

    store.failDeletes = false;
    await runtime.forget(scope);
    expect(store.deletes, 2);
    expect(store.records.containsKey('netease:standard'), isFalse);
  });

  test('排队中的旧租约在登出后取消，且不会执行 action', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    final release = Completer<void>();
    final entered = Completer<void>();
    var staleEntered = false;

    final hold = runtime.withGateway(scope, (gateway) async {
      entered.complete();
      await release.future;
    });
    await entered.future;

    final stale = runtime.withGateway(scope, (gateway) async {
      staleEntered = true;
    });
    final staleExpectation = expectLater(
      stale,
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.kind,
          'kind',
          MusicFailureKind.cancelled,
        ),
      ),
    );
    final forgetting = runtime.forget(scope);

    release.complete();
    await hold;
    await staleExpectation;
    await forgetting;

    expect(staleEntered, isFalse);
    expect(store.deletes, 1);
  });

  test('租约内轮换的 cookie 会写回同一作用域且只写一次', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    store.records['netease:standard'] = _record(
      MusicProvider.netease,
      cookies: <String, String>{'MUSIC_U': 'old'},
    );
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      reply.respond(
        id,
        <String, Object?>{'code': 200},
        cookies: <String, String>{'MUSIC_U': 'rotated'},
      );
    };

    final cookies = await runtime.withGateway(scope, (gateway) async {
      await gateway.raw('/rotate', dedupe: false);
      return Map<String, String>.of(gateway.cookies);
    });

    expect(cookies['MUSIC_U'], 'rotated');
    expect(store.writes, 1);
    expect(store.records['netease:standard']!.cookies['MUSIC_U'], 'rotated');

    await runtime.withGateway(scope, (gateway) async {});
    expect(store.writes, 1, reason: '摘要未变化时不重复写安全存储');
  });

  test('超时后迟到的 200 与 Set-Cookie 不会被登出后的作用域吸收', () async {
    final lateChannel = FakeBridgeChannel();
    final lateStore = _MemoryStore();
    final lateRuntime = GatewayRuntime(
      channel: lateChannel,
      credentials: lateStore,
      requestTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(lateRuntime.dispose);
    final scope = AccountScope.forProvider(MusicProvider.netease);
    int? lateId;
    lateChannel.onSend = (request, reply) {
      lateId = request['id']! as int;
    };

    await expectLater(
      lateRuntime.fetchAccount(scope),
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.kind,
          'kind',
          MusicFailureKind.timeout,
        ),
      ),
    );
    await lateRuntime.forget(scope);
    lateChannel.respond(
      lateId!,
      <String, Object?>{'code': 200, 'value': <Object?>['u1', 'late']},
      cookies: <String, String>{'MUSIC_U': 'late'},
    );
    await pumpEventQueue();

    final cookies = await lateRuntime.withGateway(
      scope,
      (gateway) async => Map<String, String>.of(gateway.cookies),
    );
    expect(cookies, isEmpty);
  });

  test('同一酷狗 uid 两个版本都登录时不猜版本，按入口或当前租约消歧', () async {
    final standard = AccountScope.forProvider(MusicProvider.kugou);
    final concept = AccountScope.forProvider(
      MusicProvider.kugou,
      edition: KugouEdition.concept,
    );
    const account = Account(
      provider: MusicProvider.kugou,
      uid: 'k1',
      nickname: '酷狗',
      authenticated: true,
    );

    runtime.rememberAccountScope(standard, account);
    runtime.rememberAccountScope(concept, account);
    expect(runtime.scopeForAccount(account), isNull);
    expect(runtime.scopeForAccount(account, preferred: concept), concept);

    await runtime.withGateway(standard, (gateway) async {
      expect(runtime.scopeForAccount(account), standard);
    });
    await runtime.forget(standard);
    expect(runtime.scopeForAccount(account), concept);
  });

  test('健康状态来自运行时内建协调器', () async {
    answerAccount();
    expect(runtime.health, BridgeHealth.idle);

    await runtime.withGateway(
      AccountScope.forProvider(MusicProvider.netease),
      (gateway) async {},
    );
    channel.emitLifecycle(BridgeLifecycleKind.ready);
    await pumpEventQueue();

    expect(runtime.health, BridgeHealth.ready);
    expect(runtime.isUnrecoverable, isFalse);
  });

  test('账号作用域映射：非酷狗按平台，酷狗必须亲自见过才返回', () async {
    answerAccount();
    final concept = AccountScope.forProvider(
      MusicProvider.kugou,
      edition: KugouEdition.concept,
    );
    const account = Account(
      provider: MusicProvider.kugou,
      uid: 'k1',
      nickname: '酷狗',
      authenticated: true,
    );

    expect(runtime.scopeForAccount(account), isNull);
    runtime.rememberAccountScope(concept, account);
    expect(runtime.scopeForAccount(account), concept);
    expect(
      runtime.scopeForAccount(Account.guest(MusicProvider.qq)),
      AccountScope.forProvider(MusicProvider.qq),
    );

    expect(
      () => runtime.rememberAccountScope(concept, Account.guest(MusicProvider.netease)),
      throwsA(isA<MusicFailure>()),
    );
    await runtime.fetchAccount(concept);
    expect(runtime.scopeForAccount(account), concept);
  });

  test('嵌套同作用域复用租约，不同作用域同步报错', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    await runtime.withGateway(scope, (gateway) async {
      final nested = await runtime.withGateway(scope, (inner) async {
        expect(identical(inner, gateway), isTrue);
        return 7;
      });
      expect(nested, 7);
      await expectLater(
        runtime.withGateway(AccountScope.forProvider(MusicProvider.qq), (inner) async {}),
        throwsA(isA<StateError>()),
      );
    });
  });

  test('dispose 幂等、关闭唯一通道并拒绝后续租约', () async {
    final first = runtime.dispose();
    final second = runtime.dispose();
    expect(identical(first, second), isTrue);
    await first;
    expect(channel.closed, isTrue);
    expect(runtime.isDisposed, isTrue);
    expect(
      () => runtime.withGateway(
        AccountScope.forProvider(MusicProvider.netease),
        (gateway) async {},
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('dispose 会取消排队租约，并等待进行中的租约结束', () async {
    final scope = AccountScope.forProvider(MusicProvider.netease);
    final release = Completer<void>();
    final entered = Completer<void>();
    final active = runtime.withGateway(scope, (gateway) async {
      entered.complete();
      await release.future;
    });
    await entered.future;

    final queued = runtime.withGateway(
      AccountScope.forProvider(MusicProvider.qq),
      (gateway) async => 'never',
    );
    final queuedExpectation = expectLater(
      queued,
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.kind,
          'kind',
          MusicFailureKind.cancelled,
        ),
      ),
    );
    final disposing = runtime.dispose();
    await queuedExpectation;
    release.complete();
    await active;
    await disposing;

    expect(channel.closed, isTrue);
  });
}

CredentialRecord _record(
  MusicProvider provider, {
  required Map<String, String> cookies,
  List<Object?> qqSessions = const <Object?>[],
  Map<String, Object?>? kugouCredential,
}) =>
    CredentialRecord(
      provider: provider,
      edition: 'standard',
      uid: 'uid-' + provider.wire,
      cookies: cookies,
      qqSessions: qqSessions,
      kugouCredential: kugouCredential,
      updatedAt: DateTime.utc(2026, 11, 8, 9),
    );

class _MemoryStore implements CredentialStore {
  final Map<String, CredentialRecord> records = <String, CredentialRecord>{};
  int reads = 0;
  int writes = 0;
  int deletes = 0;
  bool failReads = false;
  bool failWrites = false;
  bool failDeletes = false;

  String _key(MusicProvider provider, String edition) => provider.wire + ':' + edition;

  @override
  Future<CredentialRecord?> read(MusicProvider provider, {String edition = 'standard'}) async {
    reads++;
    if (failReads) {
      throw StateError('read failed');
    }
    return records[_key(provider, edition)];
  }

  @override
  Future<void> write(CredentialRecord value) async {
    writes++;
    if (failWrites) {
      throw StateError('write failed');
    }
    records[_key(value.provider, value.edition)] = value;
  }

  @override
  Future<void> delete(MusicProvider provider, {String edition = 'standard'}) async {
    deletes++;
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
