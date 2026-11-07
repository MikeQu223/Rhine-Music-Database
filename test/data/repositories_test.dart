import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/data/repositories/repositories.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/provider.dart';
import '../support/fake_bridge_channel.dart';

Map<String, Object?> song(String id) => <String, Object?>{'id': id, 'name': '歌曲' + id, 'ar': <Object?>[]};

Track track(String id) => Track(provider: 'netease', id: id, title: '歌曲' + id, artist: '歌手');

FakeBridgeChannel channelWithBody(Map<String, Object?> body) {
  final channel = FakeBridgeChannel();
  channel.onSend = (request, ch) {
    final id = request['id'] as int;
    ch.respond(id, body);
  };
  return channel;
}

void main() {
  test('搜索建议解析 allMatch 并忽略空关键词', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      expect(request['route'], '/search/suggest');
      expect((request['params'] as Map)['keywords'], '周杰');
      ch.respond(request['id'] as int, <String, Object?>{
        'code': 200,
        'result': <String, Object?>{
          'allMatch': <Object?>[
            <String, Object?>{'keyword': '周杰伦'},
            <String, Object?>{'keyword': ''},
          ],
        },
      });
    };
    final gateway = MusicGateway(channel: channel);
    final repository = GatewaySearchRepository(gateway);
    expect(await repository.suggest('周杰'), const ['周杰伦']);
    expect(await GatewaySearchRepository(MusicGateway(channel: channel, provider: MusicProvider.qq))
        .suggest('x'), isEmpty);
  });

  test('收藏与订阅写操作路由和参数与 Qt 对齐', () async {
    final routes = <String>[];
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      routes.add(request['route'] as String);
      ch.respond(request['id'] as int, <String, Object?>{'code': 200});
    };
    final gateway = MusicGateway(channel: channel);
    final repository = GatewayLibraryRepository(gateway);
    await repository.setLiked(track('1'), true);
    await repository.setSubscribed('playlist', '9', true);
    await repository.setSubscribed('album', '8', false);
    await repository.setSubscribed('artist', '7', true);
    expect(routes, ['/like', '/playlist/subscribe', '/album/sub', '/artist/sub']);
    final like = channel.sent.first;
    expect((like['params'] as Map)['id'], '1');
    expect((like['params'] as Map)['like'], 'true');
    final album = channel.sent[2];
    expect((album['params'] as Map)['t'], 0);
  });

  test('QQ 写操作走 mutate operation', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      expect(request['route'], '/native/qq/mutate');
      expect((request['params'] as Map)['args'], <Object?>['/like', <String, Object?>{'id': '1'}]);
      ch.respond(request['id'] as int, <String, Object?>{
        'code': 200,
        'value': <String, Object?>{'verified': true},
      });
    };
    final gateway = MusicGateway(channel: channel, provider: MusicProvider.qq);
    final result = await GatewayLibraryRepository(gateway).mutate('/like', <String, Object?>{'id': '1'});
    expect(result['verified'], isTrue);
  });

  test('订阅状态解析字符串结果', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      expect(request['route'], '/native/netease/subscriptionStatus');
      ch.respond(request['id'] as int, <String, Object?>{'code': 200, 'value': 'subscribed'});
    };
    final gateway = MusicGateway(channel: channel);
    expect(await GatewayLibraryRepository(gateway).subscriptionStatus('album', '1'), 'subscribed');
  });

  test('发现与分类经由 gateway 解析成 PageResult', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      final route = request['route'] as String;
      if (route == '/native/qq/categories') {
        ch.respond(request['id'] as int, <String, Object?>{
          'code': 200,
          'value': <String, Object?>{
            'items': <Object?>[
              <String, Object?>{'id': '1', 'name': '华语'},
            ],
          },
        });
        return;
      }
      expect(route, '/native/qq/discover');
      ch.respond(request['id'] as int, <String, Object?>{
        'code': 200,
        'value': <String, Object?>{
          'items': <Object?>[song('1')],
          'total': 1,
          'rawCount': 1,
          'more': false,
          'areas': <Object?>[
            <String, Object?>{'id': '全部', 'name': '全部'},
          ],
        },
      });
    };
    // 网易云的发现页走原始路由，typed PageResult 解析用 QQ 适配层验证。
    final gateway = MusicGateway(channel: channel, provider: MusicProvider.qq);
    final discover = GatewayDiscoverRepository(gateway);
    final page = await discover.discover('playlists', offset: 30, category: '华语');
    expect(page.items.single.id, '1');
    expect(page.items.single.kind, MediaKind.playlist);
    final categories = await discover.categories();
    expect(categories.single.name, '华语');
  });

  test('详情与歌词仓储直接复用 gateway 的类型化结果', () async {
    final channel = FakeBridgeChannel();
    channel.onSend = (request, ch) {
      final route = request['route'] as String;
      if (route == '/native/netease/detail') {
        ch.respond(request['id'] as int, <String, Object?>{
          'code': 200,
          'value': <Object?>[song('1'), <Object?>[], <Object?>[]],
        });
        return;
      }
      if (route == '/native/netease/lyrics') {
        ch.respond(request['id'] as int, <String, Object?>{
          'code': 200,
          'value': <String, Object?>{
            'version': 1,
            'source': 'netease',
            'timing': 'line',
            'lines': <Object?>[],
            'plainText': '歌词',
          },
        });
        return;
      }
      fail('unexpected route ' + route);
    };
    final gateway = MusicGateway(channel: channel);
    final detail = await GatewayDetailRepository(gateway).detail(track('1'));
    expect(detail.value!.id, '1');
    final document = await GatewayLyricsRepository(gateway).lyrics(track('1'));
    expect(document.plainText, '歌词');
  });
}
