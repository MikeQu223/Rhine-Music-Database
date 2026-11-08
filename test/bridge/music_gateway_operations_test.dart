import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/models/session.dart';
import 'package:rhine_music_database/domain/provider.dart';

import '../support/fake_bridge_channel.dart';

/// 22 个 operation 的路由、参数与返回解析一次性回归。
void main() {
  late FakeBridgeChannel channel;
  late MusicGateway gateway;
  late Map<String, Object?> values;

  setUp(() {
    channel = FakeBridgeChannel();
    values = <String, Object?>{
      'request': <String, Object?>{'echo': true},
      'search': <String, Object?>{
        'items': [
          <String, Object?>{'id': '1', 'title': '晴天'},
        ],
        'total': 1,
      },
      'songs': [
        <String, Object?>{'id': '1', 'title': '晴天'},
      ],
      'detail': [
        <String, Object?>{'id': '1', 'title': '晴天', 'kind': 'song'},
        [
          <String, Object?>{'id': '2', 'title': '七里香'},
        ],
        <String, Object?>{},
      ],
      'artistAlbums': <String, Object?>{
        'items': [
          <String, Object?>{'id': 'a1', 'title': '叶惠美'},
        ],
        'rawCount': 1,
      },
      'wiki': '歌曲百科',
      'account': ['42', '测试用户'],
      'userPlaylists': <String, Object?>{
        'items': [
          <String, Object?>{'id': 'p1', 'title': '我喜欢的音乐'},
        ],
      },
      'likedIDs': ['1', '2'],
      'likedSongs': <String, Object?>{
        'items': [
          <String, Object?>{'id': '1', 'title': '晴天'},
        ],
        'total': 1,
      },
      'likedAlbums': <String, Object?>{
        'items': [
          <String, Object?>{'id': 'al1', 'title': '叶惠美'},
        ],
      },
      'playback': <String, Object?>{'url': 'https://example.com/a.mp3', 'br': 320},
      'preview': <String, Object?>{'url': 'https://example.com/a.mp3', 'br': 128},
      'trackPage': <String, Object?>{
        'items': [
          <String, Object?>{'id': '1', 'title': '晴天'},
        ],
        'more': true,
      },
      'catalog': <String, Object?>{
        // 塞壬适配层返回双泳道，不是 items 包装。
        'songs': [
          <String, Object?>{'provider': 'siren', 'kind': 'song', 'id': 's1', 'title': '塞壬歌曲'},
        ],
        'albums': [
          <String, Object?>{'provider': 'siren', 'kind': 'album', 'id': 'al1', 'title': '塞壬专辑'},
        ],
      },
      'discover': <String, Object?>{
        'items': [
          <String, Object?>{'id': 'd1', 'title': '推荐歌单'},
        ],
        'areas': [
          <String, Object?>{'id': '5', 'name': '内地'},
        ],
      },
      'categories': [
        <String, Object?>{'id': '1', 'name': '流行'},
      ],
      'lyrics': <String, Object?>{
        'version': 1,
        'source': 'netease',
        'timing': 'line',
        'lines': [
          <String, Object?>{'startMs': 0, 'endMs': 1000, 'text': '词'},
        ],
      },
      'mutate': <String, Object?>{'ok': true},
      'subscriptionStatus': 'subscribed',
      'capabilities': <String, Object?>{'vip': true},
      'vip': <String, Object?>{'isVip': true, 'vipLevel': 'vip'},
    };
    channel.onSend = (request, fake) {
      final route = request['route']! as String;
      final operation = route.split('/').last;
      fake.respondValue(request['id']! as int, values[operation]);
    };
    gateway = MusicGateway(
      channel: channel,
      // 网易云的 discover/categories 走原始路由，typed 封装用 QQ 验证。
      provider: MusicProvider.qq,
      log: (message) {},
      clock: () => DateTime(2026, 1, 1),
    );
  });

  tearDown(() async {
    await gateway.dispose();
  });

  Future<void> check(
    String operation,
    Future<Object?> Function() call, {
    String? params,
  }) async {
    await call();
    expect(channel.lastRoute, '/native/qq/' + operation);
    if (params != null) {
      expect(channel.lastRequest['params'].toString(), contains(params));
    }
  }

  test('22 个 operation 全部类型化封装且可解析', () async {
    const track = Track(
      provider: 'netease',
      id: '1',
      title: '晴天',
    );
    final album = Album(provider: 'netease', id: 'al1', title: '叶惠美');

    await check('request', () => gateway.requestOperation('/song/detail', {'id': '1'}));
    final page = await gateway.search('晴天');
    expect(page.items.single.title, '晴天');
    await check('songs', () => gateway.songs(const ['1']));
    await check('detail', () => gateway.detail(track));
    await check('artistAlbums', () => gateway.artistAlbums('ar1'));
    await check('wiki', () => gateway.wiki('1'));
    await check('account', () => gateway.account());
    await check('userPlaylists', () => gateway.userPlaylists('42'));
    await check('likedIDs', () => gateway.likedIDs('42'));
    await check('likedSongs', () => gateway.likedSongs());
    await check('likedAlbums', () => gateway.likedAlbums());
    await check('playback', () => gateway.playback(track));
    await check('preview', () => gateway.preview(track));
    await check('trackPage', () => gateway.trackPage(album, 0));
    await check('catalog', () async {
      final catalog = await gateway.catalog();
      expect(catalog.items.map((item) => item.kind).toList(), [MediaKind.song, MediaKind.album]);
      expect(catalog.items.first.provider, 'siren');
      expect(catalog.items.last.title, '塞壬专辑');
    });
    await check('discover', () => gateway.discover('playlists'));
    await check('categories', () => gateway.categories());
    await check('lyrics', () => gateway.lyrics(track));
    await check('mutate', () => gateway.mutate('/like', {'id': '1'}));
    await check('subscriptionStatus', () => gateway.subscriptionStatus('song', '1'));
    await check('capabilities', () => gateway.capabilities());
    await check('vip', () => gateway.vip());
  });

  test('search 传 kind 与 offset，discover 按榜单传 category/newSongArea', () async {
    await gateway.search('a', kind: MediaKind.album, offset: 30);
    expect(channel.lastRequest['params'], {
      'args': ['a', 'album', 30],
    });
    channel.onSend!(channel.lastRequest, channel);
    await gateway.discover('new-songs', offset: 10);
    expect(channel.lastRequest['params'], {
      'args': ['new-songs', 10, '5'],
    });
    await gateway.discover('new-songs', offset: 10, newSongArea: '内地');
    expect(channel.lastRequest['params'], {
      'args': ['new-songs', 10, '内地'],
    });
    await gateway.discover('playlists', offset: 10, category: '华语');
    expect(channel.lastRequest['params'], {
      'args': ['playlists', 10, '华语'],
    });
  });
}
