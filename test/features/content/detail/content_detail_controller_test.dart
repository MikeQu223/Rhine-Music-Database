import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';

import 'package:rhine_music_database/features/content/detail/content_detail_controller.dart';
import 'package:rhine_music_database/features/content/detail/detail_sort.dart';

import 'detail_test_support.dart';

void main() {
  group('歌曲详情文案', () {
    test('百科优先，空时按载入状态提示', () {
      final withWiki = ContentDetailController(
        item: buildTrack(id: 'w', wiki: '百科正文'),
      );
      expect(withWiki.songOverview, '百科正文');
      expect(withWiki.songOverview, isNot(contains('暂无')));

      final empty = ContentDetailController(item: buildTrack(id: 'e'));
      expect(empty.songOverview, '暂无歌曲百科');

      final loading = ContentDetailController(
        item: buildTrack(id: 'l'),
        wikiLoading: true,
      );
      expect(loading.songOverview, '正在读取歌曲百科…');
    });

    test('专辑信息 tab 四行，空值使用暂无', () {
      final filled = ContentDetailController(
        item: buildTrack(
          album: '专辑名',
          artist: '歌手名',
          date: '2024-01-02',
          description: '介绍正文',
        ),
      );
      expect(
        filled.songNotes,
        '专辑：专辑名\n歌手：歌手名\n发行日期：2024-01-02\n介绍正文',
      );
      final empty = ContentDetailController(item: buildTrack(album: '', artist: ''));
      expect(empty.songNotes, '专辑：暂无\n歌手：暂无\n发行日期：暂无\n暂无专辑介绍');
    });

    test('archiveId 前缀按平台', () {
      expect(
        ContentDetailController(item: buildTrack(id: '1', provider: 'qq')).archiveLabel,
        'QQ MID / 1',
      );
      expect(
        ContentDetailController(item: buildTrack(id: '2', provider: 'kugou')).archiveLabel,
        'KUGOU ID / 2',
      );
      expect(
        ContentDetailController(item: buildTrack(id: '3', provider: 'netease')).archiveLabel,
        'NETEASE ID / 3',
      );
      expect(
        ContentDetailController(item: buildTrack(id: '4', provider: 'siren')).archiveLabel,
        '4',
      );
    });

    test('facts 与同专辑 tab 标签', () {
      final controller = ContentDetailController(
        item: buildTrack(id: 'x'),
        albumTracks: <Track>[buildTrack(id: 'a')],
        trackCount: 3,
      );
      expect(controller.facts.length, 2);
      expect(controller.facts[0].label, 'RELEASE / 发行日期');
      expect(controller.facts[1].value, '3 TRACKS / 曲目');
      expect(controller.historyTabLabel, '同专辑曲目 · 1 首');
    });
  });

  group('排序与补齐', () {
    test('setSort 先排序已载入内容，再补齐全量并去重', () async {
      var calls = 0;
      final controller = ContentDetailController(
        item: buildTrack(id: 's'),
        albumTracks: <Track>[
          buildTrack(id: 'b', title: 'B'),
          buildTrack(id: 'a', title: 'A'),
        ],
        albumTrackCount: 3,
        loadAllAlbumTracks: () async {
          calls += 1;
          return <Track>[
            buildTrack(id: 'c', title: 'C'),
            buildTrack(id: 'b', title: 'B'),
            buildTrack(id: 'a', title: 'A'),
          ];
        },
      );
      await controller.setSort(DetailSortField.title);
      expect(calls, 1);
      expect(controller.sortField, DetailSortField.title);
      expect(controller.albumTracks.map((e) => e.id).toList(), <String>['a', 'b', 'c']);
      expect(controller.sortNotice, isNull);
    });

    test('补齐失败仅排序已载入内容并给出提示', () async {
      final controller = ContentDetailController(
        item: buildPlaylist(id: 'p', trackCount: 3),
        tracks: <Track>[
          buildTrack(id: 'b', title: 'B'),
          buildTrack(id: 'a', title: 'A'),
        ],
        loadAllTracks: () async => throw MusicFailure.network('离线'),
      );
      await controller.setSort(DetailSortField.title);
      expect(controller.tracks.map((e) => e.id).toList(), <String>['a', 'b']);
      expect(controller.sortNotice, '未能补齐曲目，当前仅排序已载入内容，可加载更多后重试');
      expect(controller.sortLoading, isFalse);
      controller.clearSortNotice();
      expect(controller.sortNotice, isNull);
    });

    test('默认排序不触发补齐', () async {
      var calls = 0;
      final controller = ContentDetailController(
        item: buildPlaylist(id: 'p', trackCount: 2),
        loadAllTracks: () async {
          calls += 1;
          return <Track>[];
        },
      );
      await controller.setSort(DetailSortField.none);
      expect(calls, 0);
      expect(controller.sortField, DetailSortField.none);
    });

    test('canSort 仅歌单与歌曲', () {
      expect(ContentDetailController(item: buildPlaylist(id: 'p')).canSort, isTrue);
      expect(ContentDetailController(item: buildTrack(id: 's')).canSort, isTrue);
      expect(
        ContentDetailController(item: buildItem(kind: MediaKind.album, id: 'a')).canSort,
        isFalse,
      );
      expect(
        ContentDetailController(item: buildItem(kind: MediaKind.artist, id: 'ar')).canSort,
        isFalse,
      );
    });
  });

  group('载入更多', () {
    test('loadMoreTracks 合并去重并更新状态', () async {
      final controller = ContentDetailController(
        item: buildPlaylist(id: 'p', trackCount: 3),
        tracks: <Track>[
          buildTrack(id: 'a', title: 'A'),
          buildTrack(id: 'b', title: 'B'),
        ],
        fetchMoreTracks: (offset) async {
          expect(offset, 2);
          return <Track>[
            buildTrack(id: 'b', title: 'B'),
            buildTrack(id: 'c', title: 'C'),
          ];
        },
      );
      await controller.loadMoreTracks();
      expect(controller.tracks.map((e) => e.id).toList(), <String>['a', 'b', 'c']);
      expect(controller.loadingMore, isFalse);
      expect(controller.hasMoreTracks, isFalse);
    });

    test('loadMoreTracks 失败写入 status', () async {
      final controller = ContentDetailController(
        item: buildPlaylist(id: 'p', trackCount: 3),
        tracks: <Track>[buildTrack(id: 'a')],
        fetchMoreTracks: (offset) async => throw MusicFailure.network('断网'),
      );
      await controller.loadMoreTracks();
      expect(controller.status, '加载曲目失败：断网');
    });
  });

  group('专辑分页', () {
    test('歌手专辑按显式 more 标志分页', () async {
      var calls = 0;
      final controller = ContentDetailController(
        item: buildItem(kind: MediaKind.artist, id: 'ar', trackCount: 99),
        albums: <Album>[
          Album(provider: 'netease', id: 'al1', title: '第一张'),
        ],
        albumsMore: true,
        fetchMoreAlbums: (offset) async {
          calls += 1;
          expect(offset, calls);
          return calls == 1
              ? <Album>[Album(provider: 'netease', id: 'al2', title: '第二张')]
              : <Album>[];
        },
      );
      expect(controller.hasMoreAlbums, isTrue);
      await controller.loadMoreAlbums();
      expect(controller.albums.length, 2);
      expect(controller.hasMoreAlbums, isTrue);
      await controller.loadMoreAlbums();
      expect(controller.albums.length, 2);
      expect(controller.hasMoreAlbums, isFalse);
    });

    test('没有 more 标志时不显示更多专辑（歌手曲目数不作为专辑数）', () {
      final controller = ContentDetailController(
        item: buildItem(kind: MediaKind.artist, id: 'ar', trackCount: 99),
        albums: <Album>[
          Album(provider: 'netease', id: 'al1', title: '第一张'),
        ],
      );
      expect(controller.hasMoreAlbums, isFalse);
    });

    test('预载的 moreAlbums 消费后隐藏更多', () async {
      final controller = ContentDetailController(
        item: buildItem(kind: MediaKind.artist, id: 'ar'),
        moreAlbums: <Album>[
          Album(provider: 'netease', id: 'al2', title: '第二张'),
        ],
      );
      expect(controller.hasMoreAlbums, isTrue);
      await controller.loadMoreAlbums();
      expect(controller.albums.length, 1);
      expect(controller.hasMoreAlbums, isFalse);
    });
  });

  group('详情动作', () {
    test('playAll 与 openTrack 传递注入回调', () async {
      final actions = RecordingDetailActions();
      final controller = ContentDetailController(
        item: buildPlaylist(id: 'p', trackCount: 2),
        tracks: <Track>[
          buildTrack(id: 'a'),
          buildTrack(id: 'b'),
        ],
        actions: actions,
      );
      await controller.playAll(replaceQueue: false);
      expect(actions.calls, contains('play'));
      expect(actions.playedItem?.id, 'p');
      expect(actions.replaceQueue, isFalse);

      await controller.openTrack(controller.tracks[1]);
      expect(controller.currentKey, 'netease:song:b');
      expect(actions.playedTrack?.id, 'b');
      expect(actions.playedQueue?.length, 2);
    });

    test('openTrack 失败回滚高亮', () async {
      final actions = RecordingDetailActions()..failure = MusicFailure.network();
      final controller = ContentDetailController(
        item: buildPlaylist(id: 'p', trackCount: 2),
        tracks: <Track>[buildTrack(id: 'a'), buildTrack(id: 'b')],
        actions: actions,
      );
      await controller.openTrack(controller.tracks.first);
      expect(controller.currentKey, isNull);
      expect(controller.status, startsWith('播放失败'));
    });

    test('非歌曲项目不可喜欢', () {
      final album = ContentDetailController(
        item: buildItem(kind: MediaKind.album, id: 'al'),
      );
      expect(album.canLike, isFalse);
      final song = ContentDetailController(item: buildTrack(id: 's'));
      expect(song.canLike, isTrue);
    });

    test('toggleLike 乐观更新，失败回滚并提示', () async {
      final actions = RecordingDetailActions();
      final controller = ContentDetailController(
        item: buildTrack(id: 's'),
        actions: actions,
      );
      await controller.toggleLike();
      expect(controller.liked, isTrue);
      expect(actions.likedValue, isTrue);

      actions.failure = MusicFailure.network('网络错误');
      await controller.toggleLike();
      expect(controller.liked, isTrue);
      expect(controller.status, '喜欢失败：网络错误');
      controller.acknowledgeStatus();
      expect(controller.status, isNull);
    });

    test('toggleSubscribe 失败回滚到未知态', () async {
      final actions = RecordingDetailActions();
      final controller = ContentDetailController(
        item: buildItem(kind: MediaKind.album, id: 'al'),
        actions: actions,
      );
      expect(controller.subscribed, isNull);
      await controller.toggleSubscribe();
      expect(controller.subscribed, isTrue);
      expect(actions.subscribedValue, isTrue);

      actions.failure = MusicFailure.network();
      final previous = controller.subscribed;
      await controller.toggleSubscribe();
      expect(controller.subscribed, previous);
      expect(controller.status, startsWith('收藏失败'));
    });

    test('更多动作透传且失败有前缀', () async {
      final actions = RecordingDetailActions();
      final controller = ContentDetailController(
        item: buildPlaylist(id: 'p', trackCount: 1),
        editablePlaylist: true,
        actions: actions,
      );
      await controller.addToQueue();
      await controller.playNext();
      await controller.copyLink();
      await controller.renamePlaylist();
      await controller.deletePlaylist();
      await controller.removeFromPlaylist();
      expect(
        actions.calls,
        <String>[
          'addToQueue',
          'playNext',
          'copyLink',
          'renamePlaylist',
          'deletePlaylist',
          'removeFromPlaylist',
        ],
      );

      actions.failure = MusicFailure.unsupported('不支持');
      await controller.copyLink();
      expect(controller.status, contains('不支持'));
    });

    test('歌手页订阅对象与按钮文案', () {
      final artist = ContentDetailController(
        item: buildItem(kind: MediaKind.artist, id: 'ar'),
      );
      expect(artist.subscribeSubject, '歌手');
      expect(artist.subscribeLabel, '＋ 收藏歌手');
      final playlist = ContentDetailController(item: buildPlaylist(id: 'p'));
      expect(playlist.subscribeLabel, '＋ 收藏歌单');
      final album = ContentDetailController(
        item: buildItem(kind: MediaKind.album, id: 'al'),
        subscribed: true,
      );
      expect(album.subscribeLabel, '✓ 已收藏专辑');
    });
  });
}