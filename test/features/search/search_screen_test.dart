import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/features/search/application/search_controller.dart';
import 'package:rhine_music_database/features/search/presentation/search_screen.dart';

import 'support/fakes.dart';

Future<SearchController> pumpScreen(
  WidgetTester tester,
  FakeSearchGateway gateway, {
  ValueChanged<MediaItem>? onOpen,
  ValueChanged<MediaItem>? onPlay,
  ValueChanged<MediaItem>? onPlayNext,
  ValueChanged<MediaItem>? onEnqueue,
  ValueChanged<MediaItem>? onAddToPlaylist,
  VoidCallback? onLogin,
}) async {
  final controller = SearchController(gateway: gateway);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: SearchScreen(
        controller: controller,
        onOpen: onOpen,
        onPlay: onPlay,
        onPlayNext: onPlayNext,
        onEnqueue: onEnqueue,
        onAddToPlaylist: onAddToPlaylist,
        onLogin: onLogin,
      ),
    ),
  );
  return controller;
}

void main() {
  testWidgets('输入中文不搜索，提交后才请求并显示结果', (tester) async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[searchItem(MediaKind.song, '1', title: '晴天')],
      ),
    );
    final controller = await pumpScreen(tester, gateway);

    expect(find.byKey(const Key('search.hint')), findsOneWidget);
    for (final kind in MediaKind.values) {
      expect(find.byKey(Key('search.kind.' + kind.wire)), findsOneWidget);
    }

    await tester.enterText(find.byKey(const Key('search.field')), '周杰伦');
    await tester.pump();
    expect(gateway.requests, isEmpty);
    expect(controller.state.draft, '周杰伦');

    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();

    expect(gateway.requests.single.query, '周杰伦');
    expect(find.text('晴天'), findsOneWidget);
    expect(find.byKey(const Key('search.item.netease:song:1')), findsOneWidget);
    expect(find.text('找到 1 条结果'), findsOneWidget);
  });

  testWidgets('IME 组合期间不请求，提交时才带上完整文本', (tester) async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[searchItem(MediaKind.song, '1')],
      ),
    );
    await pumpScreen(tester, gateway);

    final field = find.byKey(const Key('search.field'));
    await tester.tap(field);
    await tester.pump();

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '周杰',
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    expect(gateway.requests, isEmpty);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '周杰伦',
        selection: TextSelection.collapsed(offset: 3),
      ),
    );
    await tester.pump();
    expect(gateway.requests, isEmpty);

    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(gateway.requests.single.query, '周杰伦');
    expect(gateway.requests.single.offset, 0);
  });

  testWidgets('切换专辑分类自动重查当前已提交关键词', (tester) async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[
          searchItem(request.kind, request.kind.wire + '-1'),
        ],
      ),
    );
    final controller = await pumpScreen(tester, gateway);

    await tester.enterText(find.byKey(const Key('search.field')), '周杰伦');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();
    expect(gateway.requests.single.kind, MediaKind.song);

    await tester.tap(find.byKey(const Key('search.kind.album')));
    await tester.pumpAndSettle();

    expect(gateway.requests, hasLength(2));
    expect(gateway.requests.last.kind, MediaKind.album);
    expect(controller.state.kind, MediaKind.album);
    expect(find.byKey(const Key('search.item.netease:album:album-1')), findsOneWidget);
  });

  testWidgets('滚动到底加载下一页并去重后继续展示', (tester) async {
    final gateway = FakeSearchGateway(
      handler: (request) async {
        final items = List<MediaItem>.generate(
          20,
          (index) => searchItem(
            MediaKind.song,
            request.offset.toString() + '-' + index.toString(),
            title: '歌曲 ' + (request.offset + index).toString(),
          ),
        );
        return searchPage(
          items,
          total: 40,
          rawCount: 20,
          more: request.offset == 0,
        );
      },
    );
    final controller = await pumpScreen(tester, gateway);

    await tester.enterText(find.byKey(const Key('search.field')), 'x');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();
    expect(controller.state.items, hasLength(20));
    expect(gateway.requests, hasLength(1));

    await tester.drag(
      find.byKey(const Key('search.results')),
      const Offset(0, -1200),
    );
    await tester.pumpAndSettle();

    expect(gateway.requests, hasLength(2));
    expect(gateway.requests.last.offset, 20);
    expect(controller.state.items, hasLength(40));
    expect(controller.state.more, isFalse);
  });

  testWidgets('首屏失败显示错误与重试，重试成功恢复列表', (tester) async {
    var fail = true;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (fail) {
          throw searchFailure(MusicFailureKind.network, message: '断网');
        }
        return searchPage(
          <MediaItem>[searchItem(MediaKind.song, '1', title: '恢复')],
        );
      },
    );
    await pumpScreen(tester, gateway);

    await tester.enterText(find.byKey(const Key('search.field')), 'x');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search.error')), findsOneWidget);
    expect(find.textContaining('检索失败'), findsWidgets);
    expect(find.byKey(const Key('search.retry')), findsOneWidget);

    fail = false;
    await tester.tap(find.byKey(const Key('search.retry')));
    await tester.pumpAndSettle();
    expect(find.text('恢复'), findsOneWidget);
    expect(find.byKey(const Key('search.error')), findsNothing);
  });

  testWidgets('空结果显示空态文案', (tester) async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(const <MediaItem>[]),
    );
    await pumpScreen(tester, gateway);

    await tester.enterText(find.byKey(const Key('search.field')), '不存在');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search.empty')), findsOneWidget);
    expect(find.text('没有匹配的音乐'), findsWidgets);
  });

  testWidgets('结果行菜单的下一首、详情与加歌单回调可用', (tester) async {
    final opened = <String>[];
    final next = <String>[];
    final added = <String>[];
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[searchItem(MediaKind.song, '1', title: '晴天')],
      ),
    );
    await pumpScreen(
      tester,
      gateway,
      onOpen: (item) => opened.add(item.id),
      onPlayNext: (item) => next.add(item.id),
      onAddToPlaylist: (item) => added.add(item.id),
    );

    await tester.enterText(find.byKey(const Key('search.field')), 'x');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('search.item.menu.netease:song:1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一首'));
    await tester.pumpAndSettle();
    expect(next, <String>['1']);

    await tester.tap(find.byKey(const Key('search.item.menu.netease:song:1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加到歌单'));
    await tester.pumpAndSettle();
    expect(added, <String>['1']);

    await tester.tap(find.byKey(const Key('search.item.menu.netease:song:1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    expect(opened, <String>['1']);
  });

  testWidgets('清空按钮清除输入与结果', (tester) async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[searchItem(MediaKind.song, '1', title: '晴天')],
      ),
    );
    final controller = await pumpScreen(tester, gateway);

    await tester.enterText(find.byKey(const Key('search.field')), 'x');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();
    expect(controller.state.items, hasLength(1));

    await tester.tap(find.byKey(const Key('search.clear')));
    await tester.pumpAndSettle();

    expect(controller.state.items, isEmpty);
    expect(controller.state.draft, isEmpty);
    expect(
      tester.widget<TextField>(find.byKey(const Key('search.field'))).controller?.text,
      isEmpty,
    );
    expect(find.byKey(const Key('search.hint')), findsOneWidget);
  });

  testWidgets('IME 组合期间点击搜索会提交当前文本而不丢字', (tester) async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[searchItem(MediaKind.song, '1')],
      ),
    );
    await pumpScreen(tester, gateway);

    final field = find.byKey(const Key('search.field'));
    await tester.tap(field);
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '周杰',
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();

    expect(gateway.requests.single.query, '周杰');
  });

  testWidgets('加载更多失败时底部按钮可重试下一页', (tester) async {
    var failMore = true;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (request.offset == 20 && failMore) {
          throw searchFailure(MusicFailureKind.network, message: '断网');
        }
        final items = List<MediaItem>.generate(
          20,
          (index) => searchItem(
            MediaKind.song,
            request.offset.toString() + '-' + index.toString(),
          ),
        );
        return searchPage(
          items,
          total: 40,
          rawCount: 20,
          more: request.offset == 0,
        );
      },
    );
    final controller = await pumpScreen(tester, gateway);

    await tester.enterText(find.byKey(const Key('search.field')), 'x');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const Key('search.results')),
      const Offset(0, -1200),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search.retry.loadMore')), findsOneWidget);
    expect(controller.state.items, hasLength(20));

    failMore = false;
    await tester.tap(find.byKey(const Key('search.retry.loadMore')));
    await tester.pumpAndSettle();

    expect(controller.state.items, hasLength(40));
    expect(controller.state.error, isEmpty);
  });

  testWidgets('首屏取消显示取消态而不是错误或假空态', (tester) async {
    var cancel = true;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (cancel) {
          throw searchFailure(MusicFailureKind.cancelled);
        }
        return searchPage(
          <MediaItem>[searchItem(MediaKind.song, '1', title: '恢复')],
        );
      },
    );
    await pumpScreen(tester, gateway);

    await tester.enterText(find.byKey(const Key('search.field')), 'x');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search.cancelled')), findsOneWidget);
    expect(find.byKey(const Key('search.empty')), findsNothing);
    expect(find.byKey(const Key('search.error')), findsNothing);

    cancel = false;
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();
    expect(find.text('恢复'), findsOneWidget);
    expect(find.byKey(const Key('search.cancelled')), findsNothing);
  });

  testWidgets('登录失效显示去登录入口并回调会话层', (tester) async {
    var logins = 0;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        throw searchFailure(
          MusicFailureKind.authExpired,
          message: '登录已过期',
        );
      },
    );
    await pumpScreen(tester, gateway, onLogin: () => logins++);

    await tester.enterText(find.byKey(const Key('search.field')), 'x');
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('search.error')), findsOneWidget);
    expect(find.byKey(const Key('search.retry')), findsNothing);
    await tester.tap(find.byKey(const Key('search.login')));
    await tester.pump();
    expect(logins, 1);
  });

  testWidgets('超长关键词在输入框下显示校验提示且不请求', (tester) async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(const <MediaItem>[]),
    );
    await pumpScreen(tester, gateway);

    await tester.enterText(
      find.byKey(const Key('search.field')),
      List<String>.filled(101, 'a').join(),
    );
    await tester.tap(find.byKey(const Key('search.submit')));
    await tester.pumpAndSettle();

    expect(find.textContaining('请输入 1–100 字关键词'), findsWidgets);
    expect(gateway.requests, isEmpty);
    expect(find.byKey(const Key('search.hint')), findsOneWidget);
  });
}
