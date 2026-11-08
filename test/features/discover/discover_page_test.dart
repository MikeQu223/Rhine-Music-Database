import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/discover/discover_controller.dart';
import 'package:rhine_music_database/features/discover/discover_page.dart';
import 'package:rhine_music_database/features/discover/discover_tab.dart';

import 'discover_test_support.dart';

Future<void> pumpDiscover(
  WidgetTester tester,
  DiscoverController controller, {
  void Function(MediaItem item)? onOpenItem,
}) async {
  tester.view.physicalSize = const Size(1600, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: DiscoverPage(controller: controller, onOpenItem: onOpenItem),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('按来源能力渲染 tab 与列表', (tester) async {
    final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
      buildPage(
        items: <MediaItem>[
          buildDiscoverItem(id: 'a', title: '推荐歌单甲', trackCount: 12),
        ],
      ),
    ]);
    final controller = buildDiscoverController(gateway: gateway);
    await controller.selectTab(DiscoverTab.playlists);

    await pumpDiscover(tester, controller);

    expect(find.byKey(const ValueKey('discover-tab-playlists')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-tab-artists')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-tab-guess')), findsNothing);
    expect(find.byKey(const ValueKey('discover-tab-new-songs')), findsNothing);
    expect(find.byKey(const ValueKey('discover-item-netease:playlist:a')), findsOneWidget);
    expect(find.text('推荐歌单甲'), findsOneWidget);
    expect(find.text('歌手 · 12 首'), findsOneWidget);
  });

  testWidgets('页面首次挂载自动读取默认 tab', (tester) async {
    final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'auto')]),
    ]);
    final controller = buildDiscoverController(gateway: gateway);

    await pumpDiscover(tester, controller);

    expect(gateway.requests, hasLength(1));
    expect(find.byKey(const ValueKey('discover-item-netease:playlist:auto')), findsOneWidget);
  });

  testWidgets('来源为 QQ 时按 Qt 顺序渲染 guess 与 new-songs', (tester) async {
    final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a', provider: 'qq')]),
    ]);
    final controller = buildDiscoverController(provider: MusicProvider.qq, gateway: gateway);

    await pumpDiscover(tester, controller);

    expect(find.byKey(const ValueKey('discover-tab-guess')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-tab-new-songs')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-tab-artists')), findsNothing);
    final guessX = tester.getCenter(find.byKey(const ValueKey('discover-tab-guess'))).dx;
    final newSongsX = tester.getCenter(find.byKey(const ValueKey('discover-tab-new-songs'))).dx;
    final chartsX = tester.getCenter(find.byKey(const ValueKey('discover-tab-charts'))).dx;
    expect(guessX, lessThan(newSongsX));
    expect(newSongsX, lessThan(chartsX));
  });

  testWidgets('点击 tab 切换并按 tab 请求', (tester) async {
    final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'chart')]),
    ]);
    final controller = buildDiscoverController(gateway: gateway);
    await controller.selectTab(DiscoverTab.playlists);
    await pumpDiscover(tester, controller);

    await tester.tap(find.byKey(const ValueKey('discover-tab-charts')));
    await tester.pumpAndSettle();

    expect(gateway.requests.last.tab, DiscoverTab.charts);
    expect(find.byKey(const ValueKey('discover-item-netease:playlist:chart')), findsOneWidget);
  });

  testWidgets('点击条目把条目交给宿主', (tester) async {
    final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
    ]);
    final controller = buildDiscoverController(gateway: gateway);
    await controller.selectTab(DiscoverTab.playlists);
    final opened = <MediaItem>[];

    await pumpDiscover(tester, controller, onOpenItem: opened.add);
    await tester.tap(find.byKey(const ValueKey('discover-item-netease:playlist:a')));
    await tester.pumpAndSettle();

    expect(opened.single.id, 'a');
  });

  testWidgets('本地来源只渲染最近播放并读取历史', (tester) async {
    final controller = buildDiscoverController(
      provider: MusicProvider.local,
      history: () async => <MediaItem>[
        buildDiscoverItem(id: 'h1', kind: MediaKind.song, title: '昨天听的歌', provider: 'local'),
      ],
    );

    await pumpDiscover(tester, controller);
    expect(find.byKey(const ValueKey('discover-tab-playlists')), findsNothing);
    expect(find.byKey(const ValueKey('discover-tab-history')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discover-tab-history')));
    await tester.pumpAndSettle();

    expect(find.text('昨天听的歌'), findsOneWidget);
  });

  testWidgets('分类栏展示全部与来源分类并可切换', (tester) async {
    final categories = FakeCategoryGateway(values: const <MediaCategory>[
      MediaCategory(id: '华语', name: '华语'),
    ]);
    final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b')]),
    ]);
    final controller = buildDiscoverController(gateway: gateway, categories: categories);
    await controller.selectTab(DiscoverTab.categories);

    await pumpDiscover(tester, controller);

    expect(find.byKey(const ValueKey('discover-category-全部')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-category-华语')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discover-category-华语')));
    await tester.pumpAndSettle();

    expect(gateway.requests.last.params['cat'], '华语');
    expect(find.byKey(const ValueKey('discover-item-netease:playlist:b')), findsOneWidget);
  });

  testWidgets('失败显示状态与重试按钮', (tester) async {
    final gateway = FakeDiscoverGateway(
      failures: <Object>[MusicFailure.network('网络不可用')],
      pages: <PageResult<MediaItem>>[
        buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')]),
      ],
    );
    final controller = buildDiscoverController(gateway: gateway);
    await controller.selectTab(DiscoverTab.playlists);

    await pumpDiscover(tester, controller);
    expect(find.text('网络不可用'), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-empty')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discover-retry')));
    await tester.pumpAndSettle();

    expect(gateway.requests, hasLength(2));
    expect(find.byKey(const ValueKey('discover-item-netease:playlist:a')), findsOneWidget);
  });

  testWidgets('加载更多追加下一页', (tester) async {
    final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'a')], more: true),
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b')]),
    ]);
    final controller = buildDiscoverController(gateway: gateway);
    await controller.selectTab(DiscoverTab.playlists);

    await pumpDiscover(tester, controller);
    await tester.tap(find.byKey(const ValueKey('discover-load-more')));
    await tester.pumpAndSettle();

    expect(gateway.requests.map((request) => request.offset), <int>[0, 1]);
    expect(find.byKey(const ValueKey('discover-item-netease:playlist:b')), findsOneWidget);
  });

  testWidgets('新歌地区栏来自响应并可切换', (tester) async {
    final gateway = FakeDiscoverGateway(pages: <PageResult<MediaItem>>[
      buildPage(
        items: <MediaItem>[buildDiscoverItem(id: 'a', kind: MediaKind.song, provider: 'qq')],
        areas: const <DiscoverArea>[
          DiscoverArea(id: '5', name: '全部'),
          DiscoverArea(id: '3', name: '欧美'),
        ],
      ),
      buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b', kind: MediaKind.song, provider: 'qq')]),
    ]);
    final controller = buildDiscoverController(provider: MusicProvider.qq, gateway: gateway);
    await controller.selectTab(DiscoverTab.newSongs);

    await pumpDiscover(tester, controller);
    expect(find.byKey(const ValueKey('discover-area-3')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discover-area-3')));
    await tester.pumpAndSettle();

    expect(gateway.requests.last.args, <Object?>['new-songs', 0, '3']);
    expect(find.byKey(const ValueKey('discover-item-qq:song:b')), findsOneWidget);
    // 第二次响应没有 areas，地区栏仍可切回默认地区。
    expect(find.byKey(const ValueKey('discover-area-5')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discover-area-5')));
    await tester.pumpAndSettle();
    expect(gateway.requests.last.args, <Object?>['new-songs', 0, '5']);
  });
}