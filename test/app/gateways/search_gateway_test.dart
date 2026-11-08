import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/gateways/gateway_runtime.dart';
import 'package:rhine_music_database/app/gateways/search_gateway.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';

import '../../support/fake_bridge_channel.dart';
import '../../support/fake_credential_store.dart';

void main() {
  late FakeBridgeChannel channel;
  late FakeCredentialStore credentials;
  late GatewayRuntime runtime;
  late BridgeSearchGateway gateway;

  setUp(() {
    channel = FakeBridgeChannel();
    credentials = FakeCredentialStore();
    runtime = GatewayRuntime(channel: channel, credentials: credentials);
    gateway = BridgeSearchGateway(runtime);
  });

  tearDown(() => runtime.dispose());

  test('关键词去空白后走平台原生搜索并累计偏移', () async {
    channel.onSend = (request, reply) {
      reply.respondValue(request['id']! as int, <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'id': '9', 'title': '晴天', 'provider': 'netease'},
        ],
        'total': 1,
        'rawCount': 1,
        'more': false,
      });
    };

    final page = await gateway.search(
      provider: MusicProvider.netease,
      kind: MediaKind.song,
      query: '  晴天  ',
      offset: 30,
    );

    expect(page.items.single.title, '晴天');
    expect(page.total, 1);
    expect(channel.startMessages, hasLength(1));
    expect(channel.lastRoute, '/native/netease/search');
    final params = channel.lastRequest['params']! as Map<String, Object?>;
    expect(params['args'], <Object?>['晴天', 'song', 30]);
  });

  test('QQ 关键词超过 60 字在发送前失败', () async {
    await expectLater(
      gateway.search(
        provider: MusicProvider.qq,
        kind: MediaKind.song,
        query: 'a' * 61,
      ),
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.message,
          'message',
          '请输入 1–60 字关键词',
        ),
      ),
    );
    expect(channel.sent, isEmpty);
    expect(channel.started, isFalse);
  });

  test('空关键词在发送前失败', () async {
    await expectLater(
      gateway.search(
        provider: MusicProvider.netease,
        kind: MediaKind.album,
        query: '   ',
      ),
      throwsA(isA<MusicFailure>()),
    );
    expect(channel.sent, isEmpty);
    expect(channel.started, isFalse);
  });

  test('本地来源直接拒绝', () async {
    await expectLater(
      gateway.search(
        provider: MusicProvider.local,
        kind: MediaKind.song,
        query: '晴天',
      ),
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.message,
          'message',
          '当前版本不支持本地音乐',
        ),
      ),
    );
    expect(channel.sent, isEmpty);
    expect(channel.started, isFalse);
  });

  test('负数偏移在启动通道前被拒绝', () async {
    await expectLater(
      gateway.search(
        provider: MusicProvider.kugou,
        kind: MediaKind.song,
        query: '晴天',
        offset: -1,
      ),
      throwsA(isA<MusicFailure>()),
    );
    expect(channel.sent, isEmpty);
    expect(channel.started, isFalse);
  });

  test('酷狗搜索先把 worker 切到标准版，再走标准版原生路由', () async {
    final editions = <KugouEdition>[];
    final scopedChannel = FakeBridgeChannel();
    final scopedRuntime = GatewayRuntime(
      channel: scopedChannel,
      credentials: credentials,
      onEditionChanged: (edition) async {
        editions.add(edition);
      },
    );
    addTearDown(scopedRuntime.dispose);
    final scoped = BridgeSearchGateway(scopedRuntime);
    scopedChannel.onSend = (request, reply) {
      reply.respondValue(request['id']! as int, <String, Object?>{
        'items': <Object?>[],
        'total': 0,
      });
    };

    await scoped.search(
      provider: MusicProvider.kugou,
      kind: MediaKind.song,
      query: '晴天',
    );

    expect(editions, <KugouEdition>[KugouEdition.standard]);
    expect(scopedChannel.lastRoute, '/native/kugou/search');
    final params = scopedChannel.lastRequest['params']! as Map<String, Object?>;
    expect(params['args'], <Object?>['晴天', 'song', 0]);
  });
}
