import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/discover/discover_controller.dart';
import 'package:rhine_music_database/features/discover/discover_route.dart';
import 'package:rhine_music_database/features/discover/discover_routes.dart';
import 'package:rhine_music_database/features/discover/discover_tab.dart';

void main() {
  group('DiscoverRouteSeam.of', () {
    test('按来源选择接缝', () {
      expect(DiscoverRouteSeam.of(MusicProvider.netease), isA<NeteaseDiscoverRouteSeam>());
      expect(DiscoverRouteSeam.of(MusicProvider.qq), isA<ApiDiscoverRouteSeam>());
      expect(DiscoverRouteSeam.of(MusicProvider.kugou), isA<ApiDiscoverRouteSeam>());
      expect(DiscoverRouteSeam.of(MusicProvider.siren), isA<ApiDiscoverRouteSeam>());
      expect(DiscoverRouteSeam.of(MusicProvider.local), isA<LocalDiscoverRouteSeam>());
      expect(DiscoverRouteSeam.of(MusicProvider.qq).provider, MusicProvider.qq);
    });

    test('接缝声明自己支持的 tab 与可见栏位', () {
      final netease = DiscoverRouteSeam.of(MusicProvider.netease);
      expect(netease.supports(DiscoverTab.guess), isFalse);
      expect(netease.supports(DiscoverTab.newSongs), isFalse);
      expect(netease.tabs, <DiscoverTab>[
        DiscoverTab.playlists,
        DiscoverTab.daily,
        DiscoverTab.charts,
        DiscoverTab.albums,
        DiscoverTab.categories,
        DiscoverTab.artists,
        DiscoverTab.history,
      ]);

      final qq = DiscoverRouteSeam.of(MusicProvider.qq);
      expect(qq.supports(DiscoverTab.artists), isFalse);
      expect(qq.supports(DiscoverTab.guess), isTrue);
      expect(qq.tabs, <DiscoverTab>[
        DiscoverTab.playlists,
        DiscoverTab.daily,
        DiscoverTab.guess,
        DiscoverTab.newSongs,
        DiscoverTab.charts,
        DiscoverTab.albums,
        DiscoverTab.categories,
        DiscoverTab.history,
      ]);

      final kugou = DiscoverRouteSeam.of(MusicProvider.kugou);
      expect(kugou.supports(DiscoverTab.guess), isFalse);
      expect(kugou.supports(DiscoverTab.newSongs), isFalse);
      expect(kugou.tabs.contains(DiscoverTab.guess), isFalse);

      expect(DiscoverRouteSeam.of(MusicProvider.local).tabs, <DiscoverTab>[DiscoverTab.history]);
    });
  });

  group('NeteaseDiscoverRouteSeam', () {
    const seam = NeteaseDiscoverRouteSeam();

    DiscoverRequest page(DiscoverTab tab, {int offset = 0, String category = discoverAllCategory}) =>
        seam.page(tab, offset: offset, category: category, area: discoverDefaultArea);

    test('推荐歌单命中 /personalized', () {
      final request = page(DiscoverTab.playlists);
      expect(request.mode, DiscoverRouteMode.raw);
      expect(request.route, '/personalized');
      expect(request.params, <String, Object?>{'limit': 30});
      expect(request.field, 'result');
      expect(request.kind, MediaKind.playlist);
    });

    test('每日推荐带备用字段', () {
      final request = page(DiscoverTab.daily);
      expect(request.route, '/recommend/songs');
      expect(request.field, 'data.dailySongs');
      expect(request.fallbackField, 'recommend');
      expect(request.kind, MediaKind.song);
    });

    test('排行榜与新碟字段', () {
      final charts = page(DiscoverTab.charts);
      expect(charts.route, '/toplist');
      expect(charts.field, 'list');
      expect(charts.kind, MediaKind.playlist);

      final albums = page(DiscoverTab.albums);
      expect(albums.route, '/album/newest');
      expect(albums.field, 'albums');
      expect(albums.kind, MediaKind.album);
    });

    test('分类歌单携带 cat/limit/offset 与 more 字段', () {
      final request = page(DiscoverTab.categories, offset: 60, category: '华语');
      expect(request.route, '/top/playlist');
      expect(request.params, <String, Object?>{'cat': '华语', 'limit': 30, 'offset': 60});
      expect(request.field, 'playlists');
      expect(request.moreField, 'more');
    });

    test('收藏歌手使用 /artist/sublist 与 hasMore', () {
      final request = page(DiscoverTab.artists, offset: 30);
      expect(request.route, '/artist/sublist');
      expect(request.params, <String, Object?>{'limit': 30, 'offset': 30});
      expect(request.field, 'data');
      expect(request.moreField, 'hasMore');
      expect(request.kind, MediaKind.artist);
    });

    test('最近播放走本地请求', () {
      final request = page(DiscoverTab.history);
      expect(request.mode, DiscoverRouteMode.local);
      expect(request.isLocal, isTrue);
    });

    test('不支持的 tab 抛参数错误', () {
      expect(() => page(DiscoverTab.guess), throwsArgumentError);
      expect(() => page(DiscoverTab.newSongs), throwsArgumentError);
    });

    test('分类列表命中 /playlist/catlist', () {
      final request = seam.categories();
      expect(request.route, '/playlist/catlist');
      expect(request.field, 'sub');
      expect(request.mode, DiscoverRouteMode.raw);
    });
  });

  group('ApiDiscoverRouteSeam', () {
    const seam = ApiDiscoverRouteSeam(MusicProvider.qq);

    test('普通 tab 使用 discover 操作与位置参数', () {
      final request = seam.page(
        DiscoverTab.playlists,
        offset: 30,
        category: '华语',
        area: discoverDefaultArea,
      );
      expect(request.mode, DiscoverRouteMode.api);
      expect(request.operation, 'discover');
      expect(request.args, <Object?>['playlists', 30, '华语']);
    });

    test('新歌速递把地区作为第三个参数', () {
      final request = seam.page(
        DiscoverTab.newSongs,
        offset: 0,
        category: discoverAllCategory,
        area: '3',
      );
      expect(request.args, <Object?>['new-songs', 0, '3']);
    });

    test('最近播放不发网络请求', () {
      final request = seam.page(
        DiscoverTab.history,
        offset: 0,
        category: discoverAllCategory,
        area: discoverDefaultArea,
      );
      expect(request.isLocal, isTrue);
      expect(request.operation, isNull);
    });

    test('分类列表使用 categories 操作', () {
      final request = seam.categories();
      expect(request.operation, 'categories');
      expect(request.tab, DiscoverTab.categories);
    });
  });
}