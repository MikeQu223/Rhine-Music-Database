import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/models/page_result.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/search/application/search_controller.dart';

import 'support/fakes.dart';

Future<void> flush() => Future<void>.delayed(Duration.zero);

SearchController makeController(FakeSearchGateway gateway) {
  final controller = SearchController(gateway: gateway);
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  test('只在提交时请求，并规范化首尾空白', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[searchItem(MediaKind.song, '1', title: '晴天')],
      ),
    );
    final controller = makeController(gateway);

    controller.updateDraft('  周杰伦  ');
    await flush();
    expect(gateway.requests, isEmpty);

    await controller.search();
    expect(gateway.requests.single.query, '周杰伦');
    expect(gateway.requests.single.offset, 0);
    expect(controller.state.draft, '周杰伦');
    expect(controller.state.keyword, '周杰伦');
    expect(controller.state.items.single.title, '晴天');
    expect(controller.state.searched, isTrue);
    expect(controller.state.loading, isFalse);
  });

  test('关键词按 Unicode 码点限制：QQ 60、其他 100', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(const <MediaItem>[]),
    );
    final controller = makeController(gateway);

    await controller.search('   ');
    expect(gateway.requests, isEmpty);
    expect(controller.state.validationError, contains('请输入 1–100 字关键词'));

    final accepted = List<String>.filled(100, 'a').join();
    await controller.search(accepted);
    expect(gateway.requests, hasLength(1));
    expect(controller.state.validationError, isEmpty);

    final tooLong = List<String>.filled(101, 'a').join();
    await controller.search(tooLong);
    expect(controller.state.validationError, contains('1–100'));
    expect(gateway.requests, hasLength(1));

    controller.setProvider(MusicProvider.qq);
    expect(controller.maxQueryLength, 60);
    final qqAccepted = List<String>.filled(60, 'b').join();
    await controller.search(qqAccepted);
    expect(gateway.requests, hasLength(2));
    expect(controller.state.validationError, isEmpty);

    final emoji = List<String>.filled(60, '🎵').join();
    await controller.search(emoji);
    expect(emoji.runes.length, 60);
    expect(controller.state.validationError, isEmpty);
    expect(gateway.requests, hasLength(3));

    final qqTooLong = List<String>.filled(61, 'c').join();
    await controller.search(qqTooLong);
    expect(controller.state.validationError, contains('1–60'));
    expect(gateway.requests, hasLength(3));
  });

  test('四类结果传递给网关，切换分类保留已提交关键词', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[
          searchItem(request.kind, request.kind.wire + '-1'),
        ],
      ),
    );
    final controller = makeController(gateway);

    await controller.search('周');
    expect(gateway.requests.single.kind, MediaKind.song);

    controller.selectKind(MediaKind.album);
    await flush();
    expect(gateway.requests, hasLength(2));
    expect(gateway.requests.last.kind, MediaKind.album);
    expect(controller.state.kind, MediaKind.album);
    expect(controller.state.items.single.kind, MediaKind.album);

    // 草稿与已提交关键词不同，切分类不应偷跑请求。
    controller.updateDraft('林');
    controller.selectKind(MediaKind.playlist);
    await flush();
    expect(gateway.requests, hasLength(2));
    expect(controller.state.searched, isFalse);

    await controller.search();
    expect(gateway.requests.last.kind, MediaKind.playlist);
    expect(gateway.requests.last.query, '林');
  });

  test('三页分页按 rawCount 推进游标并到底停止', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async {
        switch (request.offset) {
          case 0:
            return searchPage(
              <MediaItem>[
                searchItem(MediaKind.song, 'a'),
                searchItem(MediaKind.song, 'b'),
              ],
              total: 5,
              rawCount: 2,
              more: true,
            );
          case 2:
            return searchPage(
              <MediaItem>[
                searchItem(MediaKind.song, 'c'),
                searchItem(MediaKind.song, 'd'),
              ],
              total: 5,
              rawCount: 2,
              more: true,
            );
          case 4:
            return searchPage(
              <MediaItem>[searchItem(MediaKind.song, 'e')],
              total: 5,
              rawCount: 1,
            );
        }
        return searchPage(const <MediaItem>[]);
      },
    );
    final controller = makeController(gateway);

    await controller.search('x');
    await controller.loadMore();
    await controller.loadMore();

    expect(gateway.requests.map((entry) => entry.offset), <int>[0, 2, 4]);
    expect(controller.state.items.map((entry) => entry.id), <String>[
      'a',
      'b',
      'c',
      'd',
      'e',
    ]);
    expect(controller.state.more, isFalse);
    expect(controller.state.cursor, 5);
    expect(controller.state.pageCount, 3);
    expect(controller.state.resultCount, 5);

    await controller.loadMore();
    expect(gateway.requests, hasLength(3));
  });

  test('跨页去重但游标仍按上游 rawCount 前进', () async {
    final a = searchItem(MediaKind.song, 'a');
    final b = searchItem(MediaKind.song, 'b');
    final c = searchItem(MediaKind.song, 'c');
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (request.offset == 0) {
          return searchPage(<MediaItem>[a, b], total: 4, rawCount: 2, more: true);
        }
        return searchPage(<MediaItem>[b, c], total: 4, rawCount: 2);
      },
    );
    final controller = makeController(gateway);

    await controller.search('x');
    await controller.loadMore();

    expect(controller.state.items.map((entry) => entry.id), <String>[
      'a',
      'b',
      'c',
    ]);
    expect(controller.state.cursor, 4);
    expect(controller.state.pageCount, 2);
  });

  test('乱序返回的旧搜索不会覆盖新搜索', () async {
    final first = Completer<PageResult<MediaItem>>();
    final second = Completer<PageResult<MediaItem>>();
    final gateway = FakeSearchGateway(
      handler: (request) =>
          request.query == 'old' ? first.future : second.future,
    );
    final controller = makeController(gateway);

    final oldCall = controller.search('old');
    await flush();
    expect(controller.state.loading, isTrue);

    controller.updateDraft('new');
    final newCall = controller.search('new');
    await flush();

    second.complete(
      searchPage(<MediaItem>[searchItem(MediaKind.song, 'new-item')]),
    );
    await newCall;
    expect(controller.state.items.single.id, 'new-item');

    first.complete(
      searchPage(<MediaItem>[searchItem(MediaKind.song, 'old-item')]),
    );
    await oldCall;

    expect(controller.state.items.single.id, 'new-item');
    expect(controller.state.keyword, 'new');
    expect(controller.state.loading, isFalse);
  });

  test('新搜索会使旧的加载更多结果失效', () async {
    final pendingMore = Completer<PageResult<MediaItem>>();
    final gateway = FakeSearchGateway(
      handler: (request) {
        if (request.query == 'first' && request.offset == 0) {
          return Future<PageResult<MediaItem>>.value(
            searchPage(
              <MediaItem>[
                searchItem(MediaKind.song, 'a'),
                searchItem(MediaKind.song, 'b'),
              ],
              total: 10,
              rawCount: 2,
              more: true,
            ),
          );
        }
        if (request.query == 'first' && request.offset == 2) {
          return pendingMore.future;
        }
        return Future<PageResult<MediaItem>>.value(
          searchPage(<MediaItem>[searchItem(MediaKind.song, 'fresh')]),
        );
      },
    );
    final controller = makeController(gateway);

    await controller.search('first');
    final moreCall = controller.loadMore();
    await flush();
    expect(controller.state.loadingMore, isTrue);

    controller.updateDraft('second');
    final freshCall = controller.search('second');
    await flush();

    pendingMore.complete(
      searchPage(<MediaItem>[searchItem(MediaKind.song, 'stale')]),
    );
    await moreCall;
    await freshCall;

    expect(controller.state.items.single.id, 'fresh');
    expect(controller.state.loadingMore, isFalse);
    expect(controller.state.pageCount, 1);
  });

  test('首屏断网保留错误与重试入口，重试成功后恢复', () async {
    var fail = true;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (fail) {
          throw searchFailure(
            MusicFailureKind.network,
            message: '网络连接失败，请检查网络后重试',
          );
        }
        return searchPage(<MediaItem>[searchItem(MediaKind.song, 'a')]);
      },
    );
    final controller = makeController(gateway);

    await controller.search('x');
    expect(controller.state.items, isEmpty);
    expect(controller.state.error, contains('检索失败'));
    expect(controller.state.error, contains('网络连接失败'));
    expect(controller.state.retryAvailable, isTrue);
    expect(controller.state.loading, isFalse);

    fail = false;
    await controller.retry();
    expect(controller.state.items.single.id, 'a');
    expect(controller.state.error, isEmpty);
    expect(controller.state.retryAvailable, isFalse);
  });

  test('加载更多失败保留已有结果，重试只补下一页', () async {
    var failMore = true;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (request.offset == 0) {
          return searchPage(
            <MediaItem>[searchItem(MediaKind.song, 'a')],
            total: 2,
            rawCount: 1,
            more: true,
          );
        }
        if (failMore) {
          throw searchFailure(MusicFailureKind.network, message: '断网');
        }
        return searchPage(
          <MediaItem>[searchItem(MediaKind.song, 'b')],
          total: 2,
          rawCount: 1,
        );
      },
    );
    final controller = makeController(gateway);

    await controller.search('x');
    await controller.loadMore();
    expect(controller.state.items.single.id, 'a');
    expect(controller.state.error, contains('断网'));
    expect(controller.state.retryAvailable, isTrue);
    expect(controller.state.more, isTrue);

    failMore = false;
    await controller.retry();
    expect(controller.state.items.map((entry) => entry.id), <String>['a', 'b']);
    expect(controller.state.error, isEmpty);
    expect(controller.state.more, isFalse);
    expect(controller.state.pageCount, 2);
  });

  test('空页即使上游声称 more 也停止，避免无限翻页', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        const <MediaItem>[],
        total: 0,
        rawCount: 0,
        more: true,
      ),
    );
    final controller = makeController(gateway);

    await controller.search('x');
    expect(controller.state.more, isFalse);
    await controller.loadMore();
    expect(gateway.requests, hasLength(1));
  });

  test('登录失效映射为提示并通知会话层', () async {
    var expired = 0;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        throw searchFailure(
          MusicFailureKind.authExpired,
          message: '登录已过期',
        );
      },
    );
    final controller = SearchController(
      gateway: gateway,
      onAuthExpired: () => expired++,
    );
    addTearDown(controller.dispose);

    await controller.search('x');
    expect(expired, 1);
    expect(controller.state.error, '登录已失效，请重新登录');
    expect(controller.state.retryAvailable, isTrue);
  });

  test('切换平台清空旧结果并使用新平台上限', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[searchItem(MediaKind.song, request.provider.wire)],
      ),
    );
    final controller = makeController(gateway);

    await controller.search('a');
    expect(controller.state.items.single.id, 'netease');

    controller.setProvider(MusicProvider.qq);
    expect(controller.state.provider, MusicProvider.qq);
    expect(controller.state.items, isEmpty);
    expect(controller.state.draft, isEmpty);
    expect(controller.maxQueryLength, 60);

    await controller.search('b');
    expect(gateway.requests.last.provider, MusicProvider.qq);
    expect(controller.state.items.single.id, 'qq');

    controller.setProvider(MusicProvider.qq);
    expect(gateway.requests, hasLength(2));
  });

  test('同一关键词加载中不重复请求', () async {
    final pending = Completer<PageResult<MediaItem>>();
    final gateway = FakeSearchGateway(handler: (request) => pending.future);
    final controller = makeController(gateway);

    final firstCall = controller.search('x');
    await flush();
    final secondCall = controller.search('x');
    await flush();
    expect(gateway.requests, hasLength(1));

    pending.complete(searchPage(<MediaItem>[searchItem(MediaKind.song, 'a')]));
    await firstCall;
    await secondCall;
    expect(controller.state.items.single.id, 'a');
  });

  test('清空会取消进行中的请求并回到初始状态', () async {
    final pending = Completer<PageResult<MediaItem>>();
    final gateway = FakeSearchGateway(handler: (request) => pending.future);
    final controller = makeController(gateway);

    final call = controller.search('x');
    await flush();
    controller.clear();
    expect(controller.state.items, isEmpty);
    expect(controller.state.keyword, isEmpty);
    expect(controller.state.draft, isEmpty);
    expect(controller.state.searched, isFalse);

    pending.complete(searchPage(<MediaItem>[searchItem(MediaKind.song, 'a')]));
    await call;
    expect(controller.state.items, isEmpty);
  });

  test('非法关键词保留已有结果，只显示独立校验提示', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async => searchPage(
        <MediaItem>[searchItem(MediaKind.song, 'kept')],
      ),
    );
    final controller = makeController(gateway);
    await controller.search('正常');

    await controller.search('   ');

    expect(controller.state.items.single.id, 'kept');
    expect(controller.state.keyword, '正常');
    expect(controller.state.searched, isTrue);
    expect(controller.state.validationError, contains('请输入 1–100 字关键词'));
    expect(controller.state.error, isEmpty);
    expect(controller.state.retryAvailable, isFalse);
    expect(gateway.requests, hasLength(1));
  });

  test('加载更多失败后输入草稿仍保留错误与重试入口', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (request.offset == 0) {
          return searchPage(
            <MediaItem>[searchItem(MediaKind.song, 'a')],
            total: 2,
            rawCount: 1,
            more: true,
          );
        }
        throw searchFailure(MusicFailureKind.network, message: '断网');
      },
    );
    final controller = makeController(gateway);
    await controller.search('x');
    await controller.loadMore();

    controller.updateDraft('新草稿');

    expect(controller.state.error, contains('断网'));
    expect(controller.state.retryAvailable, isTrue);
    expect(controller.state.items, hasLength(1));
    expect(controller.state.draft, '新草稿');
  });

  test('取消首屏不是错误或假空态，之后仍可重新搜索', () async {
    var cancel = true;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (cancel) {
          throw searchFailure(MusicFailureKind.cancelled);
        }
        return searchPage(<MediaItem>[searchItem(MediaKind.song, 'a')]);
      },
    );
    final controller = makeController(gateway);

    await controller.search('x');

    expect(controller.state.cancelled, isTrue);
    expect(controller.state.error, isEmpty);
    expect(controller.state.searched, isFalse);
    expect(controller.state.isEmptyResult, isFalse);
    expect(controller.state.retryAvailable, isFalse);
    expect(controller.state.failure, isNull);
    expect(controller.state.summary, '检索已取消');

    cancel = false;
    await controller.search('x');
    expect(controller.state.cancelled, isFalse);
    expect(controller.state.items.single.id, 'a');
    expect(controller.state.summary, '找到 1 条结果');
  });

  test('取消加载更多保留已加载结果并可再次补页', () async {
    var cancelMore = true;
    final gateway = FakeSearchGateway(
      handler: (request) async {
        if (request.offset == 0) {
          return searchPage(
            <MediaItem>[searchItem(MediaKind.song, 'a')],
            total: 2,
            rawCount: 1,
            more: true,
          );
        }
        if (cancelMore) {
          throw searchFailure(MusicFailureKind.cancelled);
        }
        return searchPage(
          <MediaItem>[searchItem(MediaKind.song, 'b')],
          total: 2,
          rawCount: 1,
        );
      },
    );
    final controller = makeController(gateway);

    await controller.search('x');
    await controller.loadMore();

    expect(controller.state.items.single.id, 'a');
    expect(controller.state.cancelled, isTrue);
    expect(controller.state.error, isEmpty);
    expect(controller.state.more, isTrue);
    expect(controller.canLoadMore, isTrue);

    cancelMore = false;
    await controller.loadMore();
    expect(controller.state.items.map((entry) => entry.id), <String>['a', 'b']);
    expect(controller.state.cancelled, isFalse);
    expect(controller.state.more, isFalse);
  });

  test('限流失败保留分类且不提供无意义重试', () async {
    final gateway = FakeSearchGateway(
      handler: (request) async {
        throw searchFailure(
          MusicFailureKind.rateLimited,
          message: '请求过于频繁',
          retryAfter: const Duration(seconds: 30),
        );
      },
    );
    final controller = makeController(gateway);

    await controller.search('x');

    expect(controller.state.failure?.kind, MusicFailureKind.rateLimited);
    expect(controller.state.failure?.retryAfter, const Duration(seconds: 30));
    expect(controller.state.retryAvailable, isFalse);
    expect(controller.state.error, contains('请求过于频繁'));
  });
}
