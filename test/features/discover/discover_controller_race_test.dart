import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/discover/discover_controller.dart';
import 'package:rhine_music_database/features/discover/discover_tab.dart';

import 'discover_test_support.dart';

/// 代际作废的确定性竞态测试。
///
/// 全部用手动 completer 控制完成顺序，不依赖真实网络与时间，
/// 因此每次运行都走同一条时序：先发生状态变化，再让旧请求迟到完成。
void main() {
  group('DiscoverController 状态变化作废在途请求', () {
    test('注销作废在途首页请求，迟到成功不写回旧账号内容', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
        signedIn: true,
      );
      final pending = controller.selectTab(DiscoverTab.playlists);
      expect(gateway.requests, hasLength(1));
      expect(controller.loading, isTrue);

      controller.setSignedIn(false);

      // 复位同步生效：内容清空、状态清空，加载标志立即收敛。
      expect(controller.signedIn, isFalse);
      expect(controller.tab, DiscoverTab.playlists);
      expect(controller.items, isEmpty);
      expect(controller.offset, 0);
      expect(controller.more, isFalse);
      expect(controller.status, isNull);
      expect(controller.loading, isFalse);
      expect(controller.busy, isFalse);

      gateway.complete(0, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'stale')]));
      await pending;

      expect(controller.items, isEmpty);
      expect(controller.offset, 0);
      expect(controller.more, isFalse);
      expect(controller.status, isNull);
      expect(controller.failure, isNull);
      expect(controller.loading, isFalse);
    });

    test('注销作废在途 loadMore，迟到追加不污染复位后的列表', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
        signedIn: true,
      );
      final first = controller.selectTab(DiscoverTab.playlists);
      gateway.complete(0, buildPage(
        items: <MediaItem>[buildDiscoverItem(id: 'a')],
        more: true,
      ));
      await first;
      expect(controller.canLoadMore, isTrue);

      final more = controller.loadMore();
      expect(gateway.requests, hasLength(2));
      expect(controller.loadingMore, isTrue);

      controller.setSignedIn(false);
      expect(controller.loadingMore, isFalse);
      expect(controller.items, isEmpty);

      gateway.complete(1, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'b')]));
      await more;

      expect(controller.items, isEmpty);
      expect(controller.offset, 0);
      expect(controller.more, isFalse);
      expect(controller.loadingMore, isFalse);
      expect(controller.status, isNull);
    });

    test('注销作废在途本地历史读取', () async {
      final history = Completer<List<MediaItem>>();
      final controller = DiscoverController(
        provider: MusicProvider.local,
        loadPage: (request) async => const PageResult<MediaItem>(),
        loadHistory: () => history.future,
        signedIn: true,
      );
      final pending = controller.selectTab(DiscoverTab.history);
      expect(controller.loading, isTrue);

      controller.setSignedIn(false);
      expect(controller.loading, isFalse);

      history.complete(<MediaItem>[
        buildDiscoverItem(id: 'h1', kind: MediaKind.song, provider: 'local'),
      ]);
      await pending;

      expect(controller.items, isEmpty);
      expect(controller.status, isNull);
      expect(controller.loading, isFalse);
    });

    test('切到不支持 tab 的早退会作废旧 tab 在途响应', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
      );
      final pending = controller.selectTab(DiscoverTab.playlists);
      expect(gateway.requests, hasLength(1));
      expect(controller.loading, isTrue);

      await controller.selectTab(DiscoverTab.newSongs);

      expect(controller.tab, DiscoverTab.newSongs);
      expect(controller.status, '不支持的发现类别');
      expect(controller.loading, isFalse);
      expect(controller.busy, isFalse);

      gateway.complete(0, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'stale')]));
      await pending;

      expect(controller.items, isEmpty);
      expect(controller.status, '不支持的发现类别');
      expect(controller.loading, isFalse);
    });

    test('切到需登录 tab 的早退会作废旧 tab 在途响应', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
      );
      final pending = controller.selectTab(DiscoverTab.charts);
      expect(gateway.requests, hasLength(1));
      expect(controller.loading, isTrue);

      await controller.selectTab(DiscoverTab.daily);

      expect(controller.tab, DiscoverTab.daily);
      expect(controller.isGated, isTrue);
      expect(controller.status, '登录后查看每日推荐');
      expect(controller.loading, isFalse);

      gateway.complete(0, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'stale')]));
      await pending;

      expect(controller.items, isEmpty);
      expect(controller.status, '登录后查看每日推荐');
      expect(controller.loading, isFalse);
    });

    test('注销后迟到的失败不改写失败态与状态文本', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
        signedIn: true,
      );
      final pending = controller.selectTab(DiscoverTab.daily);
      expect(gateway.requests.single.tab, DiscoverTab.daily);

      controller.setSignedIn(false);
      gateway.fail(0, MusicFailure.network('网络不可用'));
      await pending;

      expect(controller.failure, isNull);
      expect(controller.status, isNull);
      expect(controller.loading, isFalse);
    });

    test('旧请求的 finally 不清除新请求的加载态', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
        signedIn: true,
      );
      final stale = controller.selectTab(DiscoverTab.playlists);
      controller.setSignedIn(false);
      final fresh = controller.selectTab(DiscoverTab.playlists);
      expect(gateway.requests, hasLength(2));
      expect(controller.loading, isTrue);
      expect(controller.status, '正在读取…');

      gateway.complete(0, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'stale')]));
      await stale;

      expect(controller.loading, isTrue);
      expect(controller.status, '正在读取…');
      expect(controller.items, isEmpty);

      gateway.complete(1, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'fresh')]));
      await fresh;

      expect(controller.loading, isFalse);
      expect(controller.items.single.id, 'fresh');
      expect(controller.status, '已载入 1 条');
    });

    test('迟到的 loadMore 不追加也不清除新请求加载态', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
        signedIn: true,
      );
      final first = controller.selectTab(DiscoverTab.playlists);
      gateway.complete(0, buildPage(
        items: <MediaItem>[buildDiscoverItem(id: 'a')],
        more: true,
      ));
      await first;

      final late = controller.loadMore();
      controller.setSignedIn(false);
      final fresh = controller.selectTab(DiscoverTab.playlists);
      expect(gateway.requests, hasLength(3));
      expect(controller.loading, isTrue);

      gateway.complete(1, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'late')]));
      await late;

      expect(controller.items, isEmpty);
      expect(controller.loading, isTrue);
      expect(controller.status, '正在读取…');

      gateway.complete(2, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'fresh')]));
      await fresh;

      expect(controller.items.single.id, 'fresh');
      expect(controller.loading, isFalse);
      expect(controller.status, '已载入 1 条');
    });

    test('切换 tab 后迟到的 loadMore 不追加到新 tab', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
      );
      final first = controller.selectTab(DiscoverTab.playlists);
      gateway.complete(0, buildPage(
        items: <MediaItem>[buildDiscoverItem(id: 'a')],
        more: true,
      ));
      await first;

      final late = controller.loadMore();
      expect(controller.loadingMore, isTrue);

      final second = controller.selectTab(DiscoverTab.charts);
      gateway.complete(2, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'chart')]));
      await second;
      expect(controller.items.single.id, 'chart');

      gateway.complete(1, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'late')]));
      await late;

      expect(controller.items.map((item) => item.id), <String>['chart']);
      expect(controller.offset, 1);
      expect(controller.loadingMore, isFalse);
    });

    test('注销后重新登录，受保护 tab 仍正常加载', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
        signedIn: true,
      );
      final stale = controller.selectTab(DiscoverTab.playlists);
      controller.setSignedIn(false);
      gateway.complete(0, buildPage(items: <MediaItem>[buildDiscoverItem(id: 'stale')]));
      await stale;
      expect(controller.items, isEmpty);

      controller.setSignedIn(true);
      final daily = controller.selectTab(DiscoverTab.daily);
      expect(gateway.requests.last.tab, DiscoverTab.daily);
      expect(controller.loading, isTrue);

      gateway.complete(1, buildPage(
        items: <MediaItem>[buildDiscoverItem(id: 'd1', kind: MediaKind.song)],
      ));
      await daily;

      expect(controller.items.single.id, 'd1');
      expect(controller.isGated, isFalse);
      expect(controller.loading, isFalse);
      expect(controller.status, '已载入 1 条');
    });

    test('无在途请求时注销只复位并通知一次，不发请求', () async {
      final gateway = ManualDiscoverGateway();
      final controller = DiscoverController(
        provider: MusicProvider.netease,
        loadPage: gateway.load,
        signedIn: true,
      );
      var notified = 0;
      controller.addListener(() => notified++);

      controller.setSignedIn(false);

      expect(notified, 1);
      expect(gateway.requests, isEmpty);
      expect(controller.loading, isFalse);
      expect(controller.loadingMore, isFalse);
      expect(controller.status, isNull);
    });
  });
}
