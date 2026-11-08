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
  late BridgeSearchGateway gateway;

  setUp(() {
    channel = FakeBridgeChannel();
    credentials = FakeCredentialStore();
    gateway = BridgeSearchGateway(
      GatewayRuntime(
        channelFactory: (_) => channel,
        credentials: credentials,
      ),
    );
  });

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
  });

  test('酷狗使用标准版作用域且负数偏移被拒绝', () async {
    late AccountScope seenScope;
    final scopedChannel = FakeBridgeChannel();
    final scoped = BridgeSearchGateway(
      GatewayRuntime(
        channelFactory: (scope) {
          seenScope = scope;
          return scopedChannel;
        },
        credentials: credentials,
      ),
    );

    await expectLater(
      scoped.search(
        provider: MusicProvider.kugou,
        kind: MediaKind.song,
        query: '晴天',
        offset: -1,
      ),
      throwsA(isA<MusicFailure>()),
    );
    expect(scopedChannel.sent, isEmpty);
    expect(seenScope.key, 'kugou:standard');
  });
}
