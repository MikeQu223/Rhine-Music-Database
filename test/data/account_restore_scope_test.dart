import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/data/repositories/gateway_account_repository.dart';
import 'package:rhine_music_database/domain/provider.dart';
import '../support/fake_bridge_channel.dart';

Map<String, Object?> accountValue() => <String, Object?>{
      'code': 200,
      'value': <Object?>['42', '昵称'],
    };

String scopeKey(MusicProvider provider, String edition) => provider.wire + ':' + edition;

/// 按 provider+edition 分槽的凭据存储：支持门控 read 与注入失败，用来验证
/// 恢复/退出只作用于发起时的作用域。
class ScopedCredentialStore implements CredentialStore {
  final Map<String, CredentialRecord> records = <String, CredentialRecord>{};
  final List<String> reads = <String>[];
  final List<String> deletes = <String>[];
  final List<CredentialRecord> writes = <CredentialRecord>[];
  final Map<String, Completer<CredentialRecord?>> gates =
      <String, Completer<CredentialRecord?>>{};
  Object? readError;
  Object? writeError;
  Object? deleteError;
  Completer<void>? writeGate;

  @override
  Future<CredentialRecord?> read(MusicProvider provider, {String edition = 'standard'}) {
    final key = scopeKey(provider, edition);
    reads.add(key);
    final readFailure = readError;
    if (readFailure != null) {
      throw readFailure;
    }
    final gate = gates.remove(key);
    if (gate != null) {
      return gate.future;
    }
    return Future<CredentialRecord?>.value(records[key]);
  }

  @override
  Future<void> write(CredentialRecord value) async {
    writes.add(value);
    final gate = writeGate;
    if (gate != null) {
      await gate.future;
    }
    final error = writeError;
    if (error != null) {
      throw error;
    }
    records[scopeKey(value.provider, value.edition)] = value;
  }

  @override
  Future<void> delete(MusicProvider provider, {String edition = 'standard'}) async {
    final key = scopeKey(provider, edition);
    deletes.add(key);
    final error = deleteError;
    if (error != null) {
      throw error;
    }
    records.remove(key);
  }

  @override
  Future<void> clear() async {
    records.clear();
  }
}

CredentialRecord neteaseRecord({String cookie = 'stored', String uid = '42'}) => CredentialRecord(
      provider: MusicProvider.netease,
      edition: 'standard',
      uid: uid,
      cookies: <String, String>{'MUSIC_U': cookie},
    );

/// 登录发起时必须取消更早的 restore account pending；否则其迟到 Set-Cookie
/// 仍会在 _onEnvelope 里被吸收，清掉或覆盖刚登录的 MUSIC_U。
Future<void> expectCaptchaLoginKeepsFreshAfterLateResponse({
  required Map<String, Object?> lateBody,
  required Map<String, String> lateCookies,
}) async {
  final store = ScopedCredentialStore();
  store.records[scopeKey(MusicProvider.netease, 'standard')] =
      neteaseRecord(cookie: 'old');
  final logs = <String>[];
  final channel = FakeBridgeChannel();
  int? restoreAccountId;
  var loginInFlight = false;
  channel.onSend = (request, ch) {
    final id = request['id'] as int;
    final route = request['route'] as String;
    if (route == '/native/netease/account') {
      if (loginInFlight) {
        ch.respond(id, accountValue(), cookies: <String, String>{'MUSIC_U': 'fresh'});
      } else {
        restoreAccountId = id;
      }
      return;
    }
    if (route == '/login/cellphone') {
      loginInFlight = true;
      ch.respond(id, <String, Object?>{'code': 200},
          cookies: <String, String>{'MUSIC_U': 'fresh'});
      return;
    }
    fail('unexpected route ' + route);
  };
  final gateway = MusicGateway(channel: channel, log: logs.add);
  final repository =
      GatewayAccountRepository(gateway, credentials: store, log: logs.add);

  final restoring = repository.restore();
  await Future<void>.delayed(Duration.zero);
  expect(restoreAccountId, isNotNull);
  expect(channel.sent, hasLength(1));

  final account =
      await repository.loginWithCaptcha(phone: '13800138000', captcha: '1234');
  expect(account.uid, '42');
  expect(gateway.cookies['MUSIC_U'], 'fresh');
  expect(await restoring, isNull);

  channel.respond(restoreAccountId!, lateBody, cookies: lateCookies);
  await Future<void>.delayed(Duration.zero);

  expect(gateway.cookies['MUSIC_U'], 'fresh');
  expect(store.records['netease:standard']!.cookies['MUSIC_U'], 'fresh');
  expect(store.records['netease:standard']!.uid, '42');
  expect(store.deletes, isEmpty);
  expect(logs, contains('late response id=' + restoreAccountId.toString()));
}

/// QR 803 走同一修复路径：先 ++_epoch 与 cancelAll，再请求 account。
Future<void> expectQrLoginKeepsFreshAfterLateResponse({
  required Map<String, Object?> lateBody,
  required Map<String, String> lateCookies,
}) async {
  final store = ScopedCredentialStore();
  store.records[scopeKey(MusicProvider.netease, 'standard')] =
      neteaseRecord(cookie: 'old');
  final logs = <String>[];
  final channel = FakeBridgeChannel();
  int? restoreAccountId;
  var qrAccepted = false;
  channel.onSend = (request, ch) {
    final id = request['id'] as int;
    final route = request['route'] as String;
    if (route == '/native/netease/account') {
      if (qrAccepted) {
        ch.respond(id, accountValue(), cookies: <String, String>{'MUSIC_U': 'fresh-qr'});
      } else {
        restoreAccountId = id;
      }
      return;
    }
    if (route == '/login/qr/check') {
      qrAccepted = true;
      ch.respond(id, <String, Object?>{'code': 803, 'message': '授权成功'});
      return;
    }
    fail('unexpected route ' + route);
  };
  final gateway = MusicGateway(channel: channel, log: logs.add);
  final repository =
      GatewayAccountRepository(gateway, credentials: store, log: logs.add);

  final restoring = repository.restore();
  await Future<void>.delayed(Duration.zero);
  expect(restoreAccountId, isNotNull);

  final status = await repository.pollQrLogin('qr-key');
  expect(status.code, 803);
  expect(status.account!.uid, '42');
  expect(gateway.cookies['MUSIC_U'], 'fresh-qr');
  expect(await restoring, isNull);

  channel.respond(restoreAccountId!, lateBody, cookies: lateCookies);
  await Future<void>.delayed(Duration.zero);

  expect(gateway.cookies['MUSIC_U'], 'fresh-qr');
  expect(store.records['netease:standard']!.cookies['MUSIC_U'], 'fresh-qr');
  expect(store.records['netease:standard']!.uid, '42');
  expect(store.deletes, isEmpty);
  expect(logs, contains('late response id=' + restoreAccountId.toString()));
}

void main() {
  test('restore 遇到网络错误时保留有效凭据，不退出登录', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = neteaseRecord();
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      throw StateError('SECRET-NETWORK boom');
    };
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    expect(await repository.restore(), isNull);

    expect(gateway.cookies['MUSIC_U'], 'stored');
    expect(store.records.containsKey(scopeKey(MusicProvider.netease, 'standard')), isTrue);
    expect(store.deletes, isEmpty);
    expect(logs, contains('credential.restore.kept netease/standard network'));
    expect(logs.join('\n'), isNot(contains('SECRET-NETWORK')));
  });

  test('restore 遇到上游格式错误时保留有效凭据', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = neteaseRecord();
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      ch.respond(request['id'] as int, <String, Object?>{'code': 200});
    };
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    expect(await repository.restore(), isNull);

    expect(gateway.cookies['MUSIC_U'], 'stored');
    expect(store.deletes, isEmpty);
    expect(store.records.containsKey(scopeKey(MusicProvider.netease, 'standard')), isTrue);
    expect(logs, contains('credential.restore.kept netease/standard upstream-format'));
  });

  test('restore 遇到安全存储读取异常时保留记录且不抛异常', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] =
        neteaseRecord(cookie: 'SECRET-COOKIE');
    store.readError = StateError('SECRET-READ boom');
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) => fail('读取失败时不应发出请求');
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    expect(await repository.restore(), isNull);

    expect(channel.sent, isEmpty);
    expect(store.deletes, isEmpty);
    expect(store.records.containsKey(scopeKey(MusicProvider.netease, 'standard')), isTrue);
    expect(gateway.cookies, isEmpty);
    expect(logs, contains('credential.restore.read-failed netease/standard StateError'));
    expect(logs.join('\n'), isNot(contains('SECRET')));
  });

  test('restore 遇到明确失效只清理本作用域，日志不含上游正文', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] =
        neteaseRecord(cookie: 'SECRET-COOKIE');
    store.records[scopeKey(MusicProvider.qq, 'standard')] = const CredentialRecord(
      provider: MusicProvider.qq,
      edition: 'standard',
      uid: '9',
      cookies: <String, String>{'qqmusic_session': 'SECRET-QQ'},
    );
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      ch.respond(request['id'] as int, <String, Object?>{
        'code': 301,
        'message': '需要登录 SECRET-COOKIE',
        'authExpired': true,
      });
    };
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    expect(await repository.restore(), isNull);

    expect(gateway.cookies, isEmpty);
    expect(store.deletes, <String>['netease:standard']);
    expect(store.records.containsKey('qq:standard'), isTrue);
    expect(logs, contains('credential.restore.invalid netease/standard auth-expired/301'));
    expect(logs.join('\n'), isNot(contains('SECRET')));
  });

  test('restore 读取期间切换来源：旧记录不注入、不请求、不删除', () async {
    final store = ScopedCredentialStore();
    final record = neteaseRecord();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = record;
    final gate = Completer<CredentialRecord?>();
    store.gates[scopeKey(MusicProvider.netease, 'standard')] = gate;
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) => fail('不应发出请求');
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    final future = repository.restore();
    await Future<void>.delayed(Duration.zero);
    gateway.setProvider(MusicProvider.kugou, edition: 'lite');
    gate.complete(record);

    expect(await future, isNull);
    expect(channel.sent, isEmpty);
    expect(gateway.cookies, isEmpty);
    expect(store.deletes, isEmpty);
    expect(store.records.containsKey(scopeKey(MusicProvider.netease, 'standard')), isTrue);
    expect(logs, contains('credential.restore.superseded netease/standard'));
  });

  test('restore 请求在途时切换来源：迟到的失效响应不删除另一账号凭据', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = neteaseRecord();
    store.records[scopeKey(MusicProvider.qq, 'standard')] = const CredentialRecord(
      provider: MusicProvider.qq,
      edition: 'standard',
      uid: '9',
      cookies: <String, String>{'qqmusic_session': 'SESSION-QQ'},
    );
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      // 故意不回复：模拟 account 请求仍在途。
    };
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    final future = repository.restore();
    await Future<void>.delayed(Duration.zero);
    final pendingId = channel.lastId;
    gateway.setProvider(MusicProvider.qq);

    expect(await future, isNull);
    channel.respond(pendingId, <String, Object?>{
      'code': 301,
      'message': '需要登录',
      'authExpired': true,
    });
    await Future<void>.delayed(Duration.zero);

    expect(gateway.provider, MusicProvider.qq);
    expect(store.deletes, isEmpty);
    expect(store.records.containsKey('netease:standard'), isTrue);
    expect(store.records.containsKey('qq:standard'), isTrue);
    expect(logs.any((line) => line.contains('credential.restore.superseded')), isTrue);
  });

  test('restore 请求在途时切换来源：迟到的成功响应不覆盖新作用域 cookie', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = neteaseRecord();
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      // 故意不回复。
    };
    final gateway = MusicGateway(channel: channel);
    final repository = GatewayAccountRepository(gateway, credentials: store);

    final future = repository.restore();
    await Future<void>.delayed(Duration.zero);
    final pendingId = channel.lastId;
    gateway.setProvider(MusicProvider.qq);
    expect(await future, isNull);

    channel.respond(pendingId, accountValue(), cookies: <String, String>{'MUSIC_U': 'late'});
    await Future<void>.delayed(Duration.zero);

    expect(gateway.cookies['MUSIC_U'], 'stored');
    expect(gateway.cookies['MUSIC_U'], isNot('late'));
  });

  test('后发起的 restore 取代先前在途 restore，只提交最后一次', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = neteaseRecord();
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    var accountRequests = 0;
    channel.onSend = (request, ch) {
      accountRequests++;
      if (accountRequests >= 2) {
        ch.respond(request['id'] as int, accountValue());
      }
    };
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    final first = repository.restore();
    await Future<void>.delayed(Duration.zero);
    final second = repository.restore();

    expect(await first, isNull);
    final account = await second;
    expect(account!.uid, '42');
    expect(accountRequests, 2);
    expect(store.writes, isEmpty);
    // 第一条被第二次 restoreCookies 的 generation bump 取消，detail 会带 cancelled。
    expect(logs.any((line) => line.contains('credential.restore.superseded netease/standard')), isTrue);
  });

  test('登录时取消旧 pending：迟到 301 空 MUSIC_U 不清新会话', () async {
    await expectCaptchaLoginKeepsFreshAfterLateResponse(
      lateBody: <String, Object?>{
        'code': 301,
        'message': '需要登录',
        'authExpired': true,
      },
      lateCookies: <String, String>{'MUSIC_U': ''},
    );
  });

  test('登录时取消旧 pending：迟到 200 旧 MUSIC_U 不覆盖新会话', () async {
    await expectCaptchaLoginKeepsFreshAfterLateResponse(
      lateBody: accountValue(),
      lateCookies: <String, String>{'MUSIC_U': 'stale'},
    );
  });

  test('二维码 803 取消旧 pending：迟到 301 空 MUSIC_U 不清新会话', () async {
    await expectQrLoginKeepsFreshAfterLateResponse(
      lateBody: <String, Object?>{
        'code': 301,
        'message': '需要登录',
        'authExpired': true,
      },
      lateCookies: <String, String>{'MUSIC_U': ''},
    );
  });

  test('二维码 803 取消旧 pending：迟到 200 旧 MUSIC_U 不覆盖新会话', () async {
    await expectQrLoginKeepsFreshAfterLateResponse(
      lateBody: accountValue(),
      lateCookies: <String, String>{'MUSIC_U': 'stale'},
    );
  });

  test('logout 只删除发起时作用域的凭据', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = neteaseRecord();
    store.records[scopeKey(MusicProvider.qq, 'standard')] = const CredentialRecord(
      provider: MusicProvider.qq,
      edition: 'standard',
      uid: '9',
      cookies: <String, String>{'qqmusic_session': 'SESSION-QQ'},
    );
    store.records[scopeKey(MusicProvider.netease, 'lite')] = const CredentialRecord(
      provider: MusicProvider.netease,
      edition: 'lite',
      uid: '42',
      cookies: <String, String>{'MUSIC_U': 'lite'},
    );
    final gateway = MusicGateway(channel: FakeBridgeChannel());
    gateway.restoreCookies(<String, String>{'MUSIC_U': 'stored'});
    final repository = GatewayAccountRepository(gateway, credentials: store);

    await repository.logout();

    expect(store.deletes, <String>['netease:standard']);
    expect(store.records.keys,
        containsAll(<String>['qq:standard', 'netease:lite']));
    expect(gateway.cookies, isEmpty);
  });

  test('restore 删除凭据失败时只记录分类并保留会话清理结果', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = neteaseRecord();
    store.deleteError = StateError('SECRET-DELETE');
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      ch.respond(request['id'] as int, <String, Object?>{
        'code': 301,
        'message': '需要登录',
        'authExpired': true,
      });
    };
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    expect(await repository.restore(), isNull);

    expect(gateway.cookies, isEmpty);
    expect(store.deletes, <String>['netease:standard']);
    expect(logs, contains('credential.delete-failed netease/standard StateError'));
    expect(logs.join('\n'), isNot(contains('SECRET-DELETE')));
  });

  test('logout 删除凭据失败时保留会话并向上抛出，避免半登出复活', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.netease, 'standard')] = neteaseRecord();
    store.deleteError = StateError('SECRET-DELETE');
    final logs = <String>[];
    final gateway = MusicGateway(channel: FakeBridgeChannel());
    gateway.restoreCookies(<String, String>{'MUSIC_U': 'stored'});
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    await expectLater(repository.logout(), throwsA(isA<StateError>()));

    // 删除失败=没有登出成功：内存会话与磁盘记录都保持原样，由调用方重试。
    expect(store.records.containsKey(scopeKey(MusicProvider.netease, 'standard')), isTrue);
    expect(gateway.cookies['MUSIC_U'], 'stored');
    expect(logs, contains('credential.delete-failed netease/standard StateError'));
    expect(logs.join('\n'), isNot(contains('SECRET-DELETE')));
  });

  test('logout 排在进行中的登录写盘之后，不会把刚退出的记录写回', () async {
    final store = ScopedCredentialStore();
    store.writeGate = Completer<void>();
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      final id = request['id'] as int;
      if (request['route'] == '/login/cellphone') {
        ch.respond(id, <String, Object?>{'code': 200});
        return;
      }
      ch.respond(id, accountValue(), cookies: <String, String>{'MUSIC_U': 'fresh'});
    };
    final gateway = MusicGateway(channel: channel);
    final repository = GatewayAccountRepository(gateway, credentials: store);

    final login = repository.loginWithCaptcha(phone: '13800138000', captcha: '1234');
    await Future<void>.delayed(Duration.zero);
    expect(store.writes, hasLength(1));

    final logout = repository.logout();
    await Future<void>.delayed(Duration.zero);
    // 写入仍被门控：退出必须等它落盘后再删，而不是先删后被在途写入写回。
    expect(store.deletes, isEmpty);

    store.writeGate!.complete();
    expect((await login).uid, '42');
    await logout;

    expect(store.deletes, <String>['netease:standard']);
    expect(store.records.containsKey('netease:standard'), isFalse);
    expect(gateway.cookies, isEmpty);
  });

  test('登录写盘失败只记录分类，不泄漏 cookie 与异常正文', () async {
    final store = ScopedCredentialStore();
    store.writeError = StateError('SECRET-WRITE disk');
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      final id = request['id'] as int;
      if (request['route'] == '/login/cellphone') {
        ch.respond(id, <String, Object?>{'code': 200});
        return;
      }
      ch.respond(id, accountValue(), cookies: <String, String>{'MUSIC_U': 'SECRET-COOKIE'});
    };
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    final account =
        await repository.loginWithCaptcha(phone: '13800138000', captcha: '1234');

    expect(account.uid, '42');
    expect(store.writes, hasLength(1));
    expect(logs, contains('credential.write-failed netease/standard StateError'));
    expect(logs.join('\n'), isNot(contains('SECRET')));
  });

  test('restore 遇到槽位串台或空登录态时不吸收、不删除', () async {
    final store = ScopedCredentialStore();
    store.records['netease:standard'] = const CredentialRecord(
      provider: MusicProvider.qq,
      edition: 'standard',
      uid: '9',
      cookies: <String, String>{'qqmusic_session': 'SESSION-QQ'},
    );
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) => fail('不应发出请求');
    final gateway = MusicGateway(channel: channel);
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    expect(await repository.restore(), isNull);
    expect(channel.sent, isEmpty);
    expect(gateway.cookies, isEmpty);
    expect(store.deletes, isEmpty);
    expect(logs, contains('credential.restore.mismatch netease/standard'));

    store.records['netease:standard'] = const CredentialRecord(
      provider: MusicProvider.netease,
      edition: 'standard',
      uid: '',
    );
    expect(await repository.restore(), isNull);
    expect(channel.sent, isEmpty);
    expect(store.deletes, isEmpty);
    expect(logs, contains('credential.restore.empty netease/standard'));
  });

  test('restore 遇到同平台跨版本槽位时不吸收凭据', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.kugou, 'lite')] = const CredentialRecord(
      provider: MusicProvider.kugou,
      edition: 'standard',
      uid: '7',
      kugouCredential: <String, Object?>{'token': 'KUGOU-STANDARD'},
    );
    final logs = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) => fail('不应发出请求');
    final gateway = MusicGateway(
      channel: channel,
      provider: MusicProvider.kugou,
      edition: 'lite',
    );
    final repository =
        GatewayAccountRepository(gateway, credentials: store, log: logs.add);

    expect(await repository.restore(), isNull);
    expect(channel.sent, isEmpty);
    expect(gateway.currentKugouCredential, isNull);
    expect(store.deletes, isEmpty);
    expect(logs, contains('credential.restore.mismatch kugou/lite'));
  });

  test('酷狗恢复写入发起时的 edition 桶', () async {
    final store = ScopedCredentialStore();
    store.records[scopeKey(MusicProvider.kugou, 'lite')] = const CredentialRecord(
      provider: MusicProvider.kugou,
      edition: 'lite',
      uid: '7',
      kugouCredential: <String, Object?>{'token': 'KUGOU-TOKEN'},
    );
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      expect(request['route'], '/native/kugou/account');
      final cookies = request['cookies'] as Map?;
      expect(cookies?['__kugou'], <String, Object?>{'token': 'KUGOU-TOKEN'});
      ch.respond(request['id'] as int, accountValue());
    };
    final gateway = MusicGateway(
      channel: channel,
      provider: MusicProvider.kugou,
      edition: 'lite',
    );
    final repository = GatewayAccountRepository(gateway, credentials: store);

    final account = await repository.restore();

    expect(account!.uid, '42');
    expect(gateway.currentKugouCredential?['token'], 'KUGOU-TOKEN');
  });
}
