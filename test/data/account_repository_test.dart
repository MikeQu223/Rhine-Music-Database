import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/data/repositories/gateway_account_repository.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import '../support/fake_bridge_channel.dart';
import '../support/fake_credential_store.dart';

Map<String, Object?> accountValue() => <String, Object?>{
      'code': 200,
      'value': <Object?>['42', '昵称'],
    };

void main() {
  test('网易云二维码登录：取 key、轮询 803 后持久化凭据', () async {
    final channel = FakeBridgeChannel();
    var accountCalls = 0;
    channel.onSend = (request, ch) {
      final id = request['id'] as int;
      final route = request['route'] as String;
      if (route == '/login/qr/key') {
        expect((request['params'] as Map).containsKey('timestamp'), isTrue);
        ch.respond(id, <String, Object?>{
          'code': 200,
          'data': <String, Object?>{'unikey': 'k1'},
        });
        return;
      }
      if (route == '/login/qr/check') {
        expect((request['params'] as Map)['key'], 'k1');
        ch.respond(id, <String, Object?>{'code': 803, 'message': '授权登录成功'});
        return;
      }
      if (route == '/native/netease/account') {
        accountCalls++;
        ch.respond(id, accountValue(), cookies: <String, String>{'MUSIC_U': 'token'});
        return;
      }
      fail('unexpected route ' + route);
    };
    final store = FakeCredentialStore();
    final gateway = MusicGateway(channel: channel);
    final repository = GatewayAccountRepository(gateway, credentials: store);

    final challenge = await repository.beginQrLogin();
    expect(challenge.key, 'k1');
    expect(challenge.imageData, isEmpty);

    final status = await repository.pollQrLogin('k1');
    expect(status.isSuccess, isTrue);
    expect(status.account!.uid, '42');
    expect(accountCalls, 1);
    expect(store.writes, 1);
    expect(store.record!.cookies['MUSIC_U'], 'token');
    expect(store.record!.redactedSummary().toString(), isNot(contains('token')));
  });

  test('QQ 二维码需要图片数据且校验 data URL', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      final id = request['id'] as int;
      if (request['route'] == '/qq/login/qr/key') {
        ch.respond(id, <String, Object?>{'code': 200, 'data': <String, Object?>{'unikey': 'q1'}});
      } else if (request['route'] == '/qq/login/qr/create') {
        ch.respond(id, <String, Object?>{
          'code': 200,
          'data': <String, Object?>{'qrimg': 'data:image/png;base64,AAA'},
        });
      }
    };
    final repository = GatewayAccountRepository(
      MusicGateway(channel: channel, provider: MusicProvider.qq),
    );
    final challenge = await repository.beginQrLogin();
    expect(challenge.imageData, startsWith('data:image/png;base64,'));
    expect(channel.sent.map((item) => item['route']).toList(), ['/qq/login/qr/key', '/qq/login/qr/create']);
  });

  test('酷狗二维码返回裸 base64 时补成 data URL', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      final id = request['id'] as int;
      if (request['route'] == '/kugou/login/qr/key') {
        ch.respond(id, <String, Object?>{'code': 200, 'data': <String, Object?>{'unikey': 'k1'}});
      } else if (request['route'] == '/kugou/login/qr/create') {
        ch.respond(id, <String, Object?>{
          'code': 200,
          'data': <String, Object?>{'qrimg': 'iVBORw0KGgo='},
        });
      } else {
        fail('unexpected route ' + request['route'].toString());
      }
    };
    final repository = GatewayAccountRepository(
      MusicGateway(channel: channel, provider: MusicProvider.kugou),
    );
    final challenge = await repository.beginQrLogin();
    expect(challenge.imageData, 'data:image/png;base64,iVBORw0KGgo=');
  });

  test('二维码图片格式非法时抛上游格式错误', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      final id = request['id'] as int;
      if (request['route'] == '/qq/login/qr/key') {
        ch.respond(id, <String, Object?>{'code': 200, 'data': <String, Object?>{'unikey': 'q1'}});
      } else {
        ch.respond(id, <String, Object?>{'code': 200, 'data': <String, Object?>{'qrimg': 'https://x'}});
      }
    };
    final repository = GatewayAccountRepository(
      MusicGateway(channel: channel, provider: MusicProvider.qq),
    );
    await expectLater(
      repository.beginQrLogin(),
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.upstreamFormat)),
    );
  });

  test('restore 把安全存储里的 cookie 注入网关', () async {
    final store = FakeCredentialStore()
      ..record = const CredentialRecord(
        provider: MusicProvider.netease,
        edition: 'standard',
        uid: '42',
        cookies: <String, String>{'MUSIC_U': 'stored'},
      );
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      expect(request['route'], '/native/netease/account');
      final cookies = request['cookies'] as Map?;
      expect(cookies?['MUSIC_U'], 'stored');
      ch.respond(request['id'] as int, accountValue());
    };
    final gateway = MusicGateway(channel: channel);
    final repository = GatewayAccountRepository(gateway, credentials: store);
    final account = await repository.restore();
    expect(account!.uid, '42');
    expect(gateway.cookies['MUSIC_U'], 'stored');
  });

  test('restore 遇到失效凭据时清理会话与安全存储', () async {
    final store = FakeCredentialStore()
      ..record = const CredentialRecord(
        provider: MusicProvider.netease,
        edition: 'standard',
        uid: '42',
        cookies: <String, String>{'MUSIC_U': 'expired'},
      );
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      ch.respond(request['id'] as int, <String, Object?>{
        'code': 301,
        'message': '需要登录',
        'authExpired': true,
      });
    };
    final gateway = MusicGateway(channel: channel);
    final repository = GatewayAccountRepository(gateway, credentials: store);
    expect(await repository.restore(), isNull);
    expect(gateway.cookies, isEmpty);
    expect(store.record, isNull);
    expect(store.deletes, 1);
  });

  test('restore 遇到超时保留本机凭据', () async {
    final store = FakeCredentialStore()
      ..record = const CredentialRecord(
        provider: MusicProvider.netease,
        edition: 'standard',
        uid: '42',
        cookies: <String, String>{'MUSIC_U': 'stored'},
      );
    // 不注册 onSend：请求只能等到超时，模拟离线启动。
    final gateway = MusicGateway(
      channel: FakeBridgeChannel(),
      requestTimeout: const Duration(milliseconds: 20),
    );
    final repository = GatewayAccountRepository(gateway, credentials: store);
    expect(await repository.restore(), isNull);
    expect(store.record, isNotNull);
    expect(store.deletes, 0);
  });

  test('短信验证码手机号与频率在本地校验', () async {
    var now = DateTime(2026, 1, 1, 8);
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      expect(request['route'], '/captcha/sent');
      ch.respond(request['id'] as int, <String, Object?>{'code': 200});
    };
    final repository = GatewayAccountRepository(MusicGateway(channel: channel), clock: () => now);

    await expectLater(
      repository.sendCaptcha('12345'),
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.provider)),
    );
    expect(channel.sent, isEmpty);

    await repository.sendCaptcha('13800138000');
    expect(channel.sent, hasLength(1));
    now = now.add(const Duration(seconds: 30));
    await expectLater(
      repository.sendCaptcha('13800138000'),
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.rateLimited)),
    );
    expect(channel.sent, hasLength(1));
  });

  test('验证码登录成功后写入凭据，非法验证码不发请求', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      final route = request['route'] as String;
      if (route == '/login/cellphone') {
        expect((request['params'] as Map)['countrycode'], '86');
        ch.respond(request['id'] as int, <String, Object?>{'code': 200});
        return;
      }
      ch.respond(request['id'] as int, accountValue(), cookies: <String, String>{'MUSIC_U': 't'});
    };
    final store = FakeCredentialStore();
    final repository = GatewayAccountRepository(
      MusicGateway(channel: channel),
      credentials: store,
    );
    await expectLater(
      repository.loginWithCaptcha(phone: '13800138000', captcha: '12'),
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.provider)),
    );
    expect(channel.sent, isEmpty);

    final account = await repository.loginWithCaptcha(phone: '13800138000', captcha: '1234');
    expect(account.uid, '42');
    expect(store.record!.uid, '42');
  });

  test('logout 清空会话并删除安全存储记录', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      ch.respond(request['id'] as int, accountValue(), cookies: <String, String>{'MUSIC_U': 't'});
    };
    final store = FakeCredentialStore();
    final gateway = MusicGateway(channel: channel);
    final repository = GatewayAccountRepository(gateway, credentials: store);
    await repository.load();
    expect(gateway.cookies['MUSIC_U'], 't');
    await repository.logout();
    expect(gateway.cookies, isEmpty);
    expect(store.record, isNull);
  });
}
