import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';

import 'package:rhine_music_database/features/content/detail/content_detail_controller.dart';
import 'package:rhine_music_database/features/content/detail/content_detail_page.dart';
import 'package:rhine_music_database/features/content/detail/detail_sort.dart';

import 'detail_test_support.dart';

Future<void> _pump(WidgetTester tester, ContentDetailController controller,
    {VoidCallback? onBack, VoidCallback? onOpenCover, void Function(Album)? onOpenAlbum}) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: ContentDetailPage(
        controller: controller,
        onBack: onBack,
        onOpenCover: onOpenCover,
        onOpenAlbum: onOpenAlbum,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('歌曲三 tab 与专辑信息文案', (tester) async {
    final controller = ContentDetailController(
      item: buildTrack(
        id: 's',
        title: '夜航',
        wiki: '百科正文',
        album: '专辑名',
        artist: '歌手名',
        date: '2024-01-02',
        description: '介绍正文',
      ),
    );
    await _pump(tester, controller);
    expect(find.text('歌曲百科'), findsOneWidget);
    expect(find.text('专辑信息'), findsOneWidget);
    expect(find.text('同专辑曲目'), findsOneWidget);
    expect(find.text('百科正文'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail-tab-notes')));
    await tester.pumpAndSettle();
    expect(find.textContaining('专辑：专辑名'), findsOneWidget);
    expect(find.textContaining('介绍正文'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail-tab-history')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('detail-history-empty')), findsOneWidget);
    expect(find.text('暂无曲目信息'), findsOneWidget);
  });

  testWidgets('同专辑曲目最多 6 行视口并可排序', (tester) async {
    final controller = ContentDetailController(
      item: buildTrack(id: 's'),
      albumTracks: <Track>[
        for (var index = 0; index < 8; index += 1)
          buildTrack(id: 'a' + index.toString(), title: '曲目' + index.toString()),
      ],
      albumTrackCount: 8,
    );
    await _pump(tester, controller);
    await tester.tap(find.byKey(const ValueKey('detail-tab-history')));
    await tester.pumpAndSettle();
    final viewport = tester.getSize(find.byKey(const ValueKey('detail-history-viewport')));
    expect(viewport.height, 6 * 56);
    expect(find.text('滚轮浏览曲目 · 点击查看歌曲'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail-sort')));
    await tester.pumpAndSettle();
    expect(find.text('排序方式'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('detail-sort-title')));
    await tester.pumpAndSettle();
    expect(controller.sortField, DetailSortField.title);
    expect(find.byKey(const ValueKey('detail-sort-hint')), findsOneWidget);
  });

  testWidgets('歌单详情显示简介、编号、曲目与更多', (tester) async {
    var loaded = 0;
    final controller = ContentDetailController(
      item: buildPlaylist(id: 'p', title: '歌单名', trackCount: 3),
      tracks: <Track>[
        buildTrack(id: 'a', title: 'A'),
        buildTrack(id: 'b', title: 'B'),
      ],
      loadMoreTracks: (offset) async {
        loaded += 1;
        return <Track>[buildTrack(id: 'c', title: 'C')];
      },
    );
    await _pump(tester, controller);
    expect(find.byKey(const ValueKey('detail-description')), findsOneWidget);
    expect(find.text('暂无简介'), findsOneWidget);
    expect(find.text('NETEASE ID / p'), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-load-more')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail-load-more')));
    await tester.pumpAndSettle();
    expect(loaded, 1);
    expect(controller.tracks.length, 3);
  });

  testWidgets('点击曲目高亮并注入队列', (tester) async {
    final actions = RecordingDetailActions();
    final controller = ContentDetailController(
      item: buildPlaylist(id: 'p', trackCount: 2),
      tracks: <Track>[
        buildTrack(id: 'a', title: 'A'),
        buildTrack(id: 'b', title: 'B'),
      ],
      actions: actions,
    );
    await _pump(tester, controller);
    await tester.tap(find.byKey(const ValueKey('detail-track-netease:song:b')));
    await tester.pumpAndSettle();
    expect(controller.currentKey, 'netease:song:b');
    expect(actions.playedTrack?.id, 'b');
    expect(actions.playedQueue?.length, 2);
  });

  testWidgets('QQ 未知收藏态显示核实文案', (tester) async {
    final controller = ContentDetailController(
      item: buildItem(kind: MediaKind.album, id: 'al', provider: 'qq', title: 'QQ 专辑'),
    );
    await _pump(tester, controller);
    expect(find.text('＋ 收藏专辑 / 核实'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-subscribe')), findsOneWidget);
  });

  testWidgets('歌手页切换热门歌曲与发行专辑', (tester) async {
    final albums = <Album>[
      Album(provider: 'netease', id: 'al1', title: '第一张', date: '2020'),
      Album(provider: 'netease', id: 'al2', title: '第二张'),
    ];
    Album? opened;
    final controller = ContentDetailController(
      item: buildItem(kind: MediaKind.artist, id: 'ar', title: '歌手页'),
      albums: albums,
      tracks: <Track>[buildTrack(id: 'a', title: '热门')],
    );
    await _pump(tester, controller, onOpenAlbum: (album) => opened = album);
    expect(find.text('热门歌曲'), findsOneWidget);
    expect(find.text('热门'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('detail-tab-albums')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('detail-album-netease:album:al1')), findsOneWidget);
    expect(find.text('专辑'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('detail-album-netease:album:al1')));
    expect(opened?.id, 'al1');
  });

  testWidgets('动作失败显示状态条并可关闭', (tester) async {
    final actions = RecordingDetailActions()..failure = MusicFailure.network('网络错误');
    final controller = ContentDetailController(
      item: buildTrack(id: 's'),
      actions: actions,
    );
    await _pump(tester, controller);
    await tester.tap(find.byKey(const ValueKey('detail-like')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('detail-status')), findsOneWidget);
    expect(find.text('喜欢失败：网络错误'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('detail-status-dismiss')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('detail-status')), findsNothing);
  });

  testWidgets('返回与封面点击回调', (tester) async {
    var back = 0;
    var cover = 0;
    final controller = ContentDetailController(item: buildTrack(id: 's'));
    await _pump(tester, controller, onBack: () => back += 1, onOpenCover: () => cover += 1);
    await tester.tap(find.byKey(const ValueKey('detail-back')));
    await tester.tap(find.byKey(const ValueKey('detail-cover')));
    expect(back, 1);
    expect(cover, 1);
  });

  testWidgets('试听与音质提示', (tester) async {
    final controller = ContentDetailController(
      item: buildTrack(id: 's'),
      qualityLabel: '标准',
      previewOnly: true,
    );
    await _pump(tester, controller);
    expect(find.byKey(const ValueKey('detail-quality')), findsOneWidget);
    expect(find.text('试听片段'), findsOneWidget);
  });
}
