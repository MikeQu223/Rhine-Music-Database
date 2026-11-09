import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/gateways/discover_gateway.dart';
import 'package:rhine_music_database/app/gateways/gateway_runtime.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/discover/discover_route.dart';
import 'package:rhine_music_database/features/discover/discover_tab.dart';

import '../../support/fake_bridge_channel.dart';
import '../../support/fake_credential_store.dart';

/// 网易云原始路由返回的是条目数组而不是分页 Map 包装；这里锁定
/// [BridgeDiscoverGateway] 必须把数组真正解成条目，而不是静默空页。
void main() {
  late FakeBridgeChannel channel;
  late GatewayRuntime runtime;
  late BridgeDiscoverGateway discover;

  setUp(() {
    channel = FakeBridgeChannel();
    runtime = GatewayRuntime(
      channel: channel,
      credentials: FakeCredentialStore(),
      clock: () => DateTime.utc(2026, 11, 9, 10),
    );
    discover = BridgeDiscoverGateway(runtime);
  });

  tearDown(() => runtime.dispose());

  test('推荐歌单的 raw 数组解出歌单条目并保留真实 rawCount', () async {
    channel.onSend = (request, reply) {
      reply.respond(request['id']! as int, <String, Object?>{
        'code': 200,
        'result': <Object?>[
          <String, Object?>{
            'id': 24381616,
            'name': '夜曲',
            'creator': <String, Object?>{
              'userId': 1,
              'nickname': '云音乐官方歌单',
            },
            'coverImgUrl': 'https://p1.music.126.net/cover.jpg',
            'description': '周杰伦',
            'trackCount': 30,
            'specialType': 0,
          },
        ],
      });
    };

    final page = await discover.page(
      const DiscoverRequest.raw(
        tab: DiscoverTab.playlists,
        offset: 0,
        route: '/personalized',
        field: 'result',
        kind: MediaKind.playlist,
      ),
      scope: AccountScope.forProvider(MusicProvider.netease),
    );

    expect(channel.lastRoute, '/personalized');
    expect(page.items, hasLength(1));
    expect(page.rawCount, 1);
    // 上游没有 total 字段时不编造总量。
    expect(page.total, 0);
    expect(page.more, isFalse);
    final item = page.items.single;
    expect(item.id, '24381616');
    expect(item.title, '夜曲');
    expect(item.artist, '云音乐官方歌单');
    expect(item.creatorId, '1');
    expect(item.cover, 'https://p1.music.126.net/cover.jpg');
    expect(item.trackCount, 30);
    expect(item.extra['specialType'], 0);
    expect(item.extra['special'], isFalse);
  });

  test('每日推荐歌曲把 ar/al/dt 归一成条目，跳过脏歌手', () async {
    channel.onSend = (request, reply) {
      reply.respond(request['id']! as int, <String, Object?>{
        'code': 200,
        'data': <String, Object?>{
          'dailySongs': <Object?>[
            <String, Object?>{
              'id': 186016,
              'name': '晴天',
              'ar': <Object?>[
                <String, Object?>{'id': 6452, 'name': '周杰伦'},
                <String, Object?>{'id': 0, 'name': ''},
              ],
              'al': <String, Object?>{
                'id': 18875,
                'name': '叶惠美',
                'picUrl': 'https://p1.music.126.net/al.jpg',
              },
              'dt': 269000,
              'publishTime': 1059609600000,
            },
          ],
        },
      });
    };

    final page = await discover.page(
      const DiscoverRequest.raw(
        tab: DiscoverTab.daily,
        offset: 0,
        route: '/recommend/songs',
        field: 'data.dailySongs',
        fallbackField: 'recommend',
        kind: MediaKind.song,
      ),
      scope: AccountScope.forProvider(MusicProvider.netease),
    );

    final item = page.items.single;
    expect(item.id, '186016');
    expect(item.title, '晴天');
    expect(item.artist, '周杰伦');
    expect(item.artists, hasLength(1));
    expect(item.artists.single.id, '6452');
    expect(item.albumId, '18875');
    expect(item.album, '叶惠美');
    expect(item.cover, 'https://p1.music.126.net/al.jpg');
    expect(item.duration, const Duration(milliseconds: 269000));
    expect(item.date, '2003-07-31');
    expect(page.rawCount, 1);
  });

  test('raw 数组为空时 hasMore 仍按上游透传，不伪造条目', () async {
    channel.onSend = (request, reply) {
      reply.respond(request['id']! as int, <String, Object?>{
        'code': 200,
        'data': <Object?>[],
        'hasMore': true,
      });
    };

    final page = await discover.page(
      const DiscoverRequest.raw(
        tab: DiscoverTab.artists,
        offset: 0,
        route: '/artist/sublist',
        field: 'data',
        moreField: 'hasMore',
        kind: MediaKind.artist,
      ),
      scope: AccountScope.forProvider(MusicProvider.netease),
    );

    expect(page.items, isEmpty);
    expect(page.rawCount, 0);
    expect(page.more, isTrue);
  });

  test('raw 响应仍是 Map 包装时保持公共 PageResult 解码', () async {
    channel.onSend = (request, reply) {
      reply.respond(request['id']! as int, <String, Object?>{
        'code': 200,
        'data': <String, Object?>{
          'items': <Object?>[
            <String, Object?>{'id': 'p1', 'title': '华语', 'cover': 'c'},
          ],
          'total': 9,
          'rawCount': 1,
          'more': true,
        },
      });
    };

    final page = await discover.page(
      const DiscoverRequest.raw(
        tab: DiscoverTab.playlists,
        offset: 0,
        route: '/personalized',
        field: 'data',
        kind: MediaKind.playlist,
      ),
      scope: AccountScope.forProvider(MusicProvider.netease),
    );

    expect(page.items.single.id, 'p1');
    expect(page.total, 9);
    expect(page.rawCount, 1);
    expect(page.more, isTrue);
  });

  test('QQ 发现页的 Map 包装不受网易云数组修复影响', () async {
    channel.onSend = (request, reply) {
      reply.respondValue(request['id']! as int, <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'id': 'q1', 'title': '华语', 'creatorID': 'u1'},
        ],
        'total': 1,
        'rawCount': 1,
        'more': false,
      });
    };

    final page = await discover.page(
      const DiscoverRequest.api(
        tab: DiscoverTab.playlists,
        offset: 0,
        operation: 'discover',
        args: <Object?>['playlists', 0, '全部'],
      ),
      scope: AccountScope.forProvider(MusicProvider.qq),
    );

    expect(channel.lastRoute, '/native/qq/discover');
    expect(page.items.single.id, 'q1');
    expect(page.items.single.title, '华语');
    expect(page.total, 1);
  });
}
