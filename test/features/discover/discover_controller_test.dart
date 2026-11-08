import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/discover/discover_controller.dart';
import 'package:rhine_music_database/features/discover/discover_tab.dart';

import 'discover_test_support.dart';

void main() {
  group('DiscoverController 加载与分页', () {
    test('首次进入推荐歌单并记录偏移', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a'), buildDiscoverItem(id: 'b')]),
      ]);
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.playlists);

      expect(gateway.requests, hasLength(1));
      expect(gateway.requests.single.tab, DiscoverTab.playlists);
      expect(gateway.requests.single.offset, 0);
      expect(controller.items.map((item) => item.id), <String>['a', 'b']);
      expect(controller.offset, 2);
      expect(controller.status, '已载入 2 条');
      expect(controller.loading, isFalse);
    });

    test('加载更多按 rawCount 推进并按键去重', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a'), buildDiscoverItem(id: 'b')], more: true),
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b'), buildDiscoverItem(id: 'c')]),
      ]);
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.playlists);
      expect(controller.canLoadMore, isTrue);
      await controller.loadMore();

      expect(gateway.requests.map((request) => request.offset), <int>[0, 2]);
      expect(controller.items.map((item) => item.id), <String>['a', 'b', 'c']);
      expect(controller.offset, 4);
      expect(controller.canLoadMore, isFalse);
    });

    test('切换 tab 清空内容并重新请求', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'chart', kind: MediaKind.playlist)]),
      ]);
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.playlists);
      await controller.selectTab(DiscoverTab.charts);

      expect(gateway.requests.map((request) => request.tab), <DiscoverTab>[
        DiscoverTab.playlists,
        DiscoverTab.charts,
      ]);
      expect(controller.items.single.id, 'chart');
    });

    test('重复点击当前 tab 会刷新（与 Qt 点击即刷新一致）', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b')]),
      ]);
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.playlists);
      await controller.selectTab(DiscoverTab.playlists);

      expect(gateway.requests, hasLength(2));
      expect(controller.items.single.id, 'b');
    });

    test('空页不再提供加载更多', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(more: true, rawCount: 0),
      ]);
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.playlists);

      expect(controller.items, isEmpty);
      expect(controller.isEmpty, isTrue);
      expect(controller.canLoadMore, isFalse);
      expect(controller.status, '暂无内容');
    });
  });

  group('DiscoverController 登录与来源能力', () {
    test('未登录时每日推荐只提示不请求', () async {
      final gateway = FakeDiscoverGateway();
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.daily);

      expect(gateway.requests, isEmpty);
      expect(controller.isGated, isTrue);
      expect(controller.status, '登录后查看每日推荐');
    });

    test('登录后可读取每日推荐', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'daily', kind: MediaKind.song)]),
      ]);
      final controller = buildDiscoverController(gateway: gateway, signedIn: true);

      await controller.selectTab(DiscoverTab.daily);

      expect(controller.isGated, isFalse);
      expect(gateway.requests.single.tab, DiscoverTab.daily);
      expect(controller.items.single.kind, MediaKind.song);
    });

    test('收藏歌手未登录只提示', () async {
      final gateway = FakeDiscoverGateway();
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.artists);

      expect(gateway.requests, isEmpty);
      expect(controller.status, '登录后查看收藏歌手');
    });

    test('initialize 选中首个可见 tab 并按需加载', () async {
      final controller = buildDiscoverController(
        provider: MusicProvider.local,
        history: () async => <MediaItem>[
          buildDiscoverItem(id: 'h1', kind: MediaKind.song, provider: 'local'),
        ],
      );

      await controller.initialize();

      expect(controller.tab, DiscoverTab.history);
      expect(controller.items.single.id, 'h1');
      expect(controller.status, '已载入 1 条');
    });

    test('initialize 已有内容时不重复请求', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
      ]);
      final controller = buildDiscoverController(gateway: gateway);
      await controller.selectTab(DiscoverTab.playlists);

      await controller.initialize();

      expect(gateway.requests, hasLength(1));
    });

    test('退出登录按 Qt 语义复位发现页', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
      ]);
      final controller = buildDiscoverController(gateway: gateway, signedIn: true);
      await controller.selectTab(DiscoverTab.daily);

      controller.setSignedIn(false);

      expect(controller.signedIn, isFalse);
      expect(controller.tab, DiscoverTab.playlists);
      expect(controller.category, discoverAllCategory);
      expect(controller.area, discoverDefaultArea);
      expect(controller.items, isEmpty);
      expect(controller.status, isNull);
    });

    test('登录状态变化会通知但不自动请求', () async {
      final gateway = FakeDiscoverGateway();
      final controller = buildDiscoverController(gateway: gateway);
      var notified = 0;
      controller.addListener(() => notified++);

      controller.setSignedIn(true);
      controller.setSignedIn(true);

      expect(notified, 1);
      expect(gateway.requests, isEmpty);
    });

    test('来源不支持的 tab 只提示', () async {
      final gateway = FakeDiscoverGateway();
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.guess);
      await controller.selectTab(DiscoverTab.newSongs);

      expect(gateway.requests, isEmpty);
      expect(controller.status, '不支持的发现类别');
    });

    test('最近播放读取本地历史并按 key 去重', () async {
      final history = <MediaItem>[
        buildDiscoverItem(id: 'h1', kind: MediaKind.song),
        buildDiscoverItem(id: 'h1', kind: MediaKind.song),
        buildDiscoverItem(id: 'h2', kind: MediaKind.song),
      ];
      final gateway = FakeDiscoverGateway();
      final controller = buildDiscoverController(
        gateway: gateway,
        history: () async => history,
      );

      await controller.selectTab(DiscoverTab.history);

      expect(gateway.requests, isEmpty);
      expect(controller.items.map((item) => item.id), <String>['h1', 'h2']);
      expect(controller.more, isFalse);
      expect(controller.status, '已载入 2 条');
    });

    test('本地来源只暴露最近播放', () {
      final controller = buildDiscoverController(provider: MusicProvider.local);

      expect(controller.tabs, <DiscoverTab>[DiscoverTab.history]);
    });
  });

  group('DiscoverController 失败与竞态', () {
    test('失败保留错误信息且可重试', () async {
      final gateway = FakeDiscoverGateway(
        failures: <Object>[MusicFailure.network('网络不可用')],
        pages: <PageResult<MediaItem>>[
          buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
        ],
      );
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.playlists);
      expect(controller.failure?.kind, MusicFailureKind.network);
      expect(controller.status, '网络不可用');
      expect(controller.items, isEmpty);

      await controller.retry();
      expect(controller.items.single.id, 'a');
      expect(controller.failure, isNull);
    });

    test('加载更多失败后重试保留已有内容并从当前偏移继续', () async {
      final gateway = FakeDiscoverGateway(
        pages: <PageResult<MediaItem>>[
          buildPage(
            items: <MediaItem>[buildDiscoverItem(id: 'a')],
            more: true,
          ),
          buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b')]),
          buildPage(items: <MediaItem>[buildDiscoverItem(id: 'c')]),
        ],
        failures: <Object>[MusicFailure.network('分页失败')],
      );
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.playlists);
      await controller.loadMore();
      expect(controller.failure?.kind, MusicFailureKind.network);

      await controller.retry();

      expect(gateway.requests.map((request) => request.offset), <int>[0, 1, 1]);
      expect(controller.items.map((item) => item.id), <String>['a', 'b']);
      expect(controller.failure, isNull);
    });

    test('非 MusicFailure 错误归一为运行时不可用', () async {
      final gateway = FakeDiscoverGateway(failures: <Object>[StateError('boom')]);
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.playlists);

      expect(controller.failure?.kind, MusicFailureKind.runtimeUnavailable);
      expect(controller.status, contains('发现页读取失败'));
    });

    test('过期响应被丢弃', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.qq,
        loadPage: gateway.load,
      );
      final first = controller.selectTab(DiscoverTab.playlists);
      final second = controller.selectTab(DiscoverTab.charts);

      gateway.complete(1, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'chart')]));
      await second;
      gateway.complete(0, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'stale')]));
      await first;

      expect(controller.items.single.id, 'chart');
      expect(controller.loading, isFalse);
    });

    test('忙碌时忽略加载更多', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
      );
      final pending = controller.selectTab(DiscoverTab.playlists);

      await controller.loadMore();
      expect(gateway.requests, hasLength(1));

      gateway.complete(0, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')], more: true));
      await pending;
      expect(controller.canLoadMore, isTrue);
    });
  });

  group('DiscoverController 筛选', () {
    test('分类切换重置偏移并携带 cat', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b')]),
      ]);
      final controller = buildDiscoverController(gateway: gateway);

      await controller.selectTab(DiscoverTab.categories);
      await controller.selectCategory('华语');

      expect(gateway.requests.last.offset, 0);
      expect(gateway.requests.last.params['cat'], '华语');
      expect(controller.category, '华语');
    });

    test('非分类 tab 忽略分类切换', () async {
      final gateway = FakeDiscoverGateway();
      final controller = buildDiscoverController(gateway: gateway);
      await controller.selectTab(DiscoverTab.playlists);

      await controller.selectCategory('华语');

      expect(controller.category, discoverAllCategory);
      expect(gateway.requests, hasLength(1));
    });

    test('新歌地区作为第三个参数并保留 areas', () async {
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(
          items: <MediaItem>[buildDiscoverItem(id: 'a', kind: MediaKind.song)],
          areas: const <DiscoverArea>[DiscoverArea(id: '3', name: '欧美')],
        ),
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b', kind: MediaKind.song)]),
      ]);
      final controller = buildDiscoverController(provider: MusicProvider.qq, gateway: gateway);

      await controller.selectTab(DiscoverTab.newSongs);
      expect(controller.areas.single.name, '欧美');
      expect(gateway.requests.last.args, <Object?>['new-songs', 0, '5']);

      await controller.selectArea('3');
      expect(gateway.requests.last.args, <Object?>['new-songs', 0, '3']);
      expect(controller.area, '3');
    });

    test('分类列表只读取一次并提供全部选项', () async {
      final categories = FakeCategoryGateway(values: const <MediaCategory>[
        MediaCategory(id: '华语', name: '华语'),
        MediaCategory(id: '欧美', name: '欧美'),
      ]);
      final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
      ]);
      final controller = buildDiscoverController(gateway: gateway, categories: categories);

      await controller.selectTab(DiscoverTab.categories);
      await controller.ensureCategories();

      expect(categories.requests, hasLength(1));
      expect(controller.categories, hasLength(2));
      expect(controller.categoryChoices.map((entry) => entry.name), <String>['全部', '华语', '欧美']);
    });

    test('分类读取失败只提示状态', () async {
      final categories = FakeCategoryGateway(failure: MusicFailure.network('分类读取失败'));
      final controller = buildDiscoverController(
        gateway: FakeDiscoverGateway(),
        categories: categories,
      );

      await controller.ensureCategories();

      expect(controller.status, '分类读取失败');
      expect(controller.categoriesLoading, isFalse);
    });
  });
}