import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';

import '../support/fake_bridge_channel.dart';

void main() {
  late FakeBridgeChannel channel;
  late MusicGateway gateway;
  late DateTime now;

  MusicGateway createGateway({Duration timeout = const Duration(seconds: 30)}) {
    now = DateTime(2026, 1, 1);
    return MusicGateway(
      channel: channel,
      requestTimeout: timeout,
      log: (message) {},
      clock: () => now,
    );
  }

  setUp(() {
    channel = FakeBridgeChannel();
    gateway = createGateway();
  });

  tearDown(() async {
    await gateway.dispose();
  });

  test('adapted 路由带 provider 前缀并从 body.value 取值', () async {
    final future = gateway.search('周杰伦');
    expect(channel.lastRoute, '/native/netease/search');
    expect(channel.lastRequest['params'], {
      'args': ['周杰伦', 'song', 0],
    });
    channel.respondValue(channel.lastId, {
      'items': [
        {'id': '1', 'title': 'A', 'kind': 'song'},
      ],
      'total': 1,
      'rawCount': 1,
      'more': false,
    });
    final page = await future;
    expect(page.items.single.title, 'A');
    expect(page.total, 1);
  });

  test('原始路由默认 200，扫码状态码集合不会报错', () async {
    final future = gateway.raw(
      '/login/qr/check',
      params: {'key': 'k'},
      allowedCodes: const {800, 801, 802, 803},
      dedupe: false,
    );
    expect(channel.lastRoute, '/login/qr/check');
    channel.respond(channel.lastId, {'code': 800, 'message': '二维码过期'});
    final body = await future;
    expect(body['code'], 800);
  });

  test('非允许状态码归类为 MusicFailure', () async {
    final future = gateway.raw('/search', params: {'keywords': 'a'});
    channel.respond(channel.lastId, {'code': 500, 'message': '上游错误'});
    await expectLater(future, throwsA(isA<MusicFailure>()));
  });

  test('QQ 原始路由自动加 provider 前缀', () async {
    gateway.setProvider(MusicProvider.qq);
    final future = gateway.raw('/user/playlist', params: {'page': 1}, dedupe: false);
    expect(channel.lastRoute, '/qq/user/playlist');
    channel.respondValue(channel.lastId, {'items': []});
    await future;
  });

  test('超时结束在途请求并移除 pending', () async {
    final quick = createGateway(timeout: const Duration(milliseconds: 20));
    final future = quick.search('x');
    await expectLater(
      future,
      throwsA(isA<MusicFailure>().having((value) => value.kind, 'kind', MusicFailureKind.timeout)),
    );
    // 迟到的响应不会再次完成请求，也不会抛未捕获异常。
    channel.respondValue(channel.lastId, {'items': []});
    await Future<void>.delayed(Duration.zero);
    await quick.dispose();
  });

  test('取消在途请求返回 cancelled', () async {
    final future = gateway.search('x');
    gateway.cancel(channel.lastId);
    await expectLater(
      future,
      throwsA(isA<MusicFailure>().having((value) => value.kind, 'kind', MusicFailureKind.cancelled)),
    );
  });

  test('切换 provider 使旧代数请求作废且迟到响应被丢弃', () async {
    final future = gateway.search('x');
    final oldId = channel.lastId;
    gateway.setProvider(MusicProvider.qq);
    await expectLater(
      future,
      throwsA(isA<MusicFailure>().having((value) => value.kind, 'kind', MusicFailureKind.cancelled)),
    );
    channel.respondValue(oldId, {
      'items': [
        {'id': '1', 'title': '旧账号'},
      ],
    });
    await Future<void>.delayed(Duration.zero);
    expect(gateway.provider, MusicProvider.qq);
  });

  test('相同读请求合并，随后命中缓存', () async {
    final first = gateway.search('same');
    final second = gateway.search('same');
    expect(channel.sent, hasLength(1));
    channel.respondValue(channel.lastId, {
      'items': [
        {'id': '1', 'title': 'A'},
      ],
      'total': 1,
    });
    await Future.wait(<Future<Object?>>[first, second]);
    expect(gateway.cacheStats.hits, 0);

    await gateway.search('same');
    expect(channel.sent, hasLength(1));
    expect(gateway.cacheStats.hits, 1);
    expect(gateway.cacheLog.any((line) => line.startsWith('cache.hit')), isTrue);
  });

  test('缓存按 TTL 过期', () async {
    final first = gateway.search('ttl');
    channel.respondValue(channel.lastId, {'items': [], 'total': 0});
    await first;
    now = now.add(const Duration(seconds: 901));
    final second = gateway.search('ttl');
    expect(channel.sent, hasLength(2));
    channel.respondValue(channel.lastId, {'items': [], 'total': 0});
    await second;
  });

  test('cookie jar 过滤内部键并保留登录态', () async {
    final future = gateway.account();
    channel.respond(
      channel.lastId,
      {'code': 200, 'value': ['42', '昵称']},
      cookies: {'MUSIC_U': 'token-value', '__kugou': 'internal'},
      qqSessions: ['s1'],
    );
    final account = await future;
    expect(account.uid, '42');
    expect(gateway.cookies['MUSIC_U'], 'token-value');
    expect(gateway.cookies.containsKey('__kugou'), isFalse);

    final next = gateway.search('after');
    final cookies = channel.lastRequest['cookies']! as Map<String, Object?>;
    expect(cookies['MUSIC_U'], 'token-value');
    // netease 请求不携带 QQ 会话。
    expect(cookies.containsKey('__qqSessions'), isFalse);
    channel.respondValue(channel.lastId, {'items': []});
    await next;
    // 响应里的 qqSessions 不能写进 QQ 桶：切回 QQ 后仍应为空。
    gateway.setProvider(MusicProvider.qq);
    expect(gateway.qqSessions, isEmpty);
  });

  test('酷狗凭据只以不透明 key 持有', () async {
    final future = gateway.account();
    channel.respond(
      channel.lastId,
      {'code': 200, 'value': ['7', '酷狗用户']},
      kugouCredentials: {'token': 'secret', 'userid': 7},
      credentialKey: 'cred-1',
    );
    await future;
    expect(gateway.credentialKeys, ['cred-1']);
    final credential = gateway.takeKugouCredential('cred-1');
    expect(credential!['token'], 'secret');
    expect(gateway.takeKugouCredential('cred-1'), isNull);
  });

  test('local provider 拒绝所有请求', () async {
    expect(
      () => gateway.setProvider(MusicProvider.local),
      throwsA(isA<MusicFailure>().having((value) => value.kind, 'kind', MusicFailureKind.unsupported)),
    );
  });
}
