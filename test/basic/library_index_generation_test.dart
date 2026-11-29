// 资料库 generation 索引（主库计划 Task 1/2/3 的 controller 侧契约）。
//
// 这一组测试只钉三件事：
//  1. 索引只随**源身份**（source key）变化重建：重复 publish、播放器 tick、
//     目录 index/anchor 的 copyWith 不得再提交 lane job；
//  2. 同长度替换也是新源（不能按 length 判等），乱序/过期结果不覆盖新结果，
//     一次失败不逐帧重试；
//  3. 安装后的行投影、`(kind,id)` 身份查行与搜索投影缓存，都从同一份快照读。

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_index_worker.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/basic/platform_playback.dart';
import 'package:rhine_music_database/basic/siren_controller.dart';
import 'package:rhine_music_database/basic/siren_repository.dart';
import 'package:rhine_music_database/domain/search/catalog_search.dart';

Future<void> _settle() async {
  for (int i = 0; i < 16; i += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}

SirenHttpResult _json(Object? body) =>
    SirenHttpResult(statusCode: 200, bytes: utf8.encode(jsonEncode(body)));

/// 不出声的音频端口（只有 ticker/publish 链路）。
class _SilentAudio implements BasicAudioPort {
  final List<void Function(BasicAudioState)> _listeners =
      <void Function(BasicAudioState)>[];
  final BasicAudioState _state = const BasicAudioState();

  @override
  BasicAudioState get state => _state;

  @override
  void addListener(void Function(BasicAudioState) listener) =>
      _listeners.add(listener);

  @override
  void removeListener(void Function(BasicAudioState) listener) =>
      _listeners.remove(listener);

  @override
  Future<void> prepare(String url, {required int generation}) async {}

  @override
  Future<void> play({required int generation}) async {}

  @override
  Future<void> pause({required int generation}) async {}

  @override
  Future<void> seekTo(double positionMs, {required int generation}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

/// 可变的假曲库：`songs` 换一份同长度列表 = 同长度源替换。
class _CatalogServer {
  _CatalogServer(this.songs);

  List<String> songs;

  SirenRepository repository() {
    return SirenRepository(
      baseUri: Uri.parse('https://example.test'),
      get: (Uri uri) async {
        if (uri.path == '/api/songs') {
          return _json(<String, Object?>{
            'code': 0,
            'data': <Object?>[
              for (final String id in songs)
                <String, Object?>{
                  'cid': id,
                  'name': 'Song $id',
                  'albumCid': 'a1',
                  'artists': <Object?>['A'],
                },
            ],
          });
        }
        if (uri.path == '/api/albums') {
          return _json(<String, Object?>{
            'code': 0,
            'data': <Object?>[
              <String, Object?>{
                'cid': 'a1',
                'name': 'Album One',
                'artistes': <Object?>['A'],
                'coverUrl': 'https://cover.test/a1.jpg',
              },
            ],
          });
        }
        if (uri.path.startsWith('/api/song/')) {
          final String id = uri.path.substring('/api/song/'.length);
          return _json(<String, Object?>{
            'code': 0,
            'data': <String, Object?>{
              'name': 'Song $id',
              'sourceUrl': 'https://file.test/$id.flac',
              'lyricUrl': '',
            },
          });
        }
        return _json(<String, Object?>{'code': 0, 'data': <Object?>[]});
      },
    );
  }
}

/// 可变的本机集合端口：模拟 Qt `reloadSirenCollections()` 中途换一份**等长**歌单。
///
/// 长度不变，只有内容与列表实例变了——这正是旧 `_collectionsDigest()` 要覆盖的
/// 场景，也是「按长度判等」会静默漏掉的场景。
class _LocalCollections implements BasicLocalCollections {
  _LocalCollections({this.rows = const <BasicLocalPlaylist>[]});

  List<BasicLocalPlaylist> rows;

  @override
  List<String> likedIds() => const <String>[];

  @override
  List<BasicLocalPlaylist> playlists() => rows;
}

/// 闸门式测试池：每个 (generation, ordinal) 都留一个由测试自己放行的 completer。
///
/// `maxWorkers` 故意大于 lane 数，让两代次的 lane 能同时在飞——乱序完成才有意义。
final class _IndexGate {
  _IndexGate() {
    pool = BasicLibraryIndexPool.test(maxWorkers: 16, executor: _execute);
  }

  late final BasicLibraryIndexPool pool;

  final List<int> generations = <int>[];
  final Map<int, Map<int, BasicLaneIndexRequest>> requests =
      <int, Map<int, BasicLaneIndexRequest>>{};
  final Map<int, Map<int, Completer<BasicLaneIndex>>> _pending =
      <int, Map<int, Completer<BasicLaneIndex>>>{};

  /// 下一次执行的 job 直接抛错（验证失败不逐帧重试）。
  bool failNext = false;

  int get buildCount => generations.length;

  Future<BasicLaneIndex> _execute(BasicLaneIndexRequest request) {
    if (!generations.contains(request.generation)) {
      generations.add(request.generation);
    }
    requests.putIfAbsent(request.generation,
        () => <int, BasicLaneIndexRequest>{})[request.ordinal] = request;
    if (failNext) {
      failNext = false;
      return Future<BasicLaneIndex>.error(StateError('index worker down'));
    }
    final Completer<BasicLaneIndex> completer = Completer<BasicLaneIndex>();
    _pending.putIfAbsent(request.generation,
        () => <int, Completer<BasicLaneIndex>>{})[request.ordinal] = completer;
    return completer.future;
  }

  /// 放行某个代次的全部 lane（结果按请求自己的 `.build()` 计算）。
  ///
  /// `failNext` 置位时，本次放行的 job 以**错误**收尾（等价于真实 executor 抛错）。
  /// 必须在 `release` 里生效：boot 时 lane 已经全部分派出去，再改 `_execute` 里的
  /// 开关不会影响这些在飞的 job。
  void release(int generation) {
    final Map<int, Completer<BasicLaneIndex>>? lanes = _pending[generation];
    if (lanes == null) {
      return;
    }
    final bool fail = failNext;
    if (fail) {
      failNext = false;
    }
    for (final int ordinal in List<int>.of(lanes.keys)) {
      final Completer<BasicLaneIndex> completer = lanes[ordinal]!;
      if (completer.isCompleted) {
        continue;
      }
      if (fail) {
        completer.completeError(StateError('index worker down'));
        continue;
      }
      completer.complete(requests[generation]![ordinal]!.build());
    }
  }

  BasicLibraryLaneState laneState(int generation, int ordinal) =>
      requests[generation]![ordinal]!.state;
}

/// 放行式测试 executor：每个 job 由测试自己放行，用来观察派发顺序与「是否重提」。
final class _GateExecutor {
  final List<BasicLaneIndexRequest> requests = <BasicLaneIndexRequest>[];
  final List<Completer<void>> _gates = <Completer<void>>[];
  int completed = 0;

  Future<BasicLaneIndex> execute(BasicLaneIndexRequest request) {
    final int index = requests.length;
    requests.add(request);
    _gates.add(Completer<void>());
    return _gates[index].future.then((_) {
      completed += 1;
      return request.build();
    });
  }

  /// 放行所有已派发与随后派发的 job，直到没有排队任务为止。
  Future<void> drain({String hint = ''}) async {
    for (int spin = 0; spin < 4000; spin += 1) {
      bool pending = false;
      for (int i = 0; i < _gates.length; i += 1) {
        if (!_gates[i].isCompleted) {
          _gates[i].complete();
          pending = true;
        }
      }
      if (!pending && completed >= requests.length) {
        return;
      }
      await Future<void>.delayed(Duration.zero);
    }
    fail('drain 超时：完成 $completed / ${requests.length} 个 lane job $hint');
  }
}

/// 容量顶满用的空 lane（不参与任何投影断言）。
BasicLibraryLaneState _emptyLane() => const BasicLibraryLaneState(
      phase: BasicPhase.library,
      selectedLane: 0,
      query: '',
      songs: <SirenSong>[],
      albums: <SirenAlbum>[],
      album: null,
      directory: null,
      searchRemote: false,
      localCollectionsAvailable: false,
      localPlaylists: <BasicLocalPlaylist>[],
      serverPlaylists: <BasicLocalPlaylist>[],
      serverCollectedPlaylists: <BasicLocalPlaylist>[],
      serverAlbums: <SirenAlbum>[],
    );

/// 源身份直接单测用的键构造器（默认值只覆盖被测字段）。
BasicLibrarySourceKey _key({
  int catalogGeneration = 1,
  List<SirenSong> catalogSongs = const <SirenSong>[],
  List<SirenAlbum> catalogAlbums = const <SirenAlbum>[],
  String query = '',
  String searchKind = 'song',
  BasicPhase phase = BasicPhase.library,
  bool searchRemote = false,
  BasicDirectory? directory,
  SirenAlbum? album,
  List<SirenSong> likedSongs = const <SirenSong>[],
  List<BasicLocalPlaylist> localPlaylists = const <BasicLocalPlaylist>[],
  List<BasicLocalPlaylist> serverPlaylists = const <BasicLocalPlaylist>[],
  List<BasicLocalPlaylist> serverCollectedPlaylists =
      const <BasicLocalPlaylist>[],
  List<SirenAlbum> serverAlbums = const <SirenAlbum>[],
  List<SirenSong> serverLikedSongs = const <SirenSong>[],
  bool localCollectionsAvailable = false,
}) {
  return BasicLibrarySourceKey(
    catalogGeneration: catalogGeneration,
    catalogSongs: catalogSongs,
    catalogAlbums: catalogAlbums,
    query: query,
    searchKind: searchKind,
    phase: phase,
    searchRemote: searchRemote,
    directoryId: directory?.id,
    directoryKey: directory?.key,
    directorySongs: directory?.songs,
    albumId: album?.id,
    albumSongs: album?.songs,
    remoteProvider: searchRemote ? 'gateway' : null,
    remoteProviderId: searchRemote ? 'provider-1' : '',
    likedSongs: likedSongs,
    localPlaylists: localPlaylists,
    serverPlaylists: serverPlaylists,
    serverCollectedPlaylists: serverCollectedPlaylists,
    serverAlbums: serverAlbums,
    serverLikedSongs: serverLikedSongs,
    localCollectionsAvailable: localCollectionsAvailable,
  );
}

SirenSong _song(String id) => SirenSong(
      id: id,
      title: 'Song $id',
      artist: 'A',
      album: 'Album One',
      albumId: 'a1',
      cover: '',
      sourceUrl: 'https://file.test/$id.flac',
      lyricUrl: '',
      durationMs: 0,
    );

SirenAlbum _album(String id, List<SirenSong> songs) => SirenAlbum(
      id: id,
      name: 'Album $id',
      artist: 'A',
      cover: '',
      songCount: songs.length,
      songs: songs,
    );

BasicDirectory _directory({int index = 0, int anchor = 0}) => BasicDirectory(
      provider: 'siren',
      kind: 'playlist',
      id: 'siren-all',
      key: 'siren:playlist:all',
      title: '全部歌曲',
      artist: '塞壬唱片',
      cover: '',
      description: '塞壬唱片全部歌曲',
      trackCount: 2,
      songs: <SirenSong>[_song('s1'), _song('s2')],
      ids: const <String>['s1', 's2'],
      cursor: 2,
      index: index,
      anchor: anchor,
    );

void main() {
  group('BasicLibrarySourceKey：只认源身份，不认目录 index/anchor', () {
    test('目录 index/anchor 的 copyWith 不改变源身份；songs 换实例才改变', () {
      final BasicDirectory base = _directory(index: 0, anchor: 8);
      final BasicDirectory scrolled = base.copyWith(index: 1, anchor: 16);
      expect(identical(base.songs, scrolled.songs), isTrue);

      final BasicLibrarySourceKey a = _key(directory: base);
      final BasicLibrarySourceKey b = _key(directory: scrolled);
      expect(a.sameAs(b), isTrue, reason: 'index/anchor 是滚动/选中状态，不是源');

      final BasicDirectory replaced = base.copyWith(
        songs: <SirenSong>[_song('x1'), _song('x2')],
      );
      expect(_key(directory: base).sameAs(_key(directory: replaced)), isFalse,
          reason: '同长度的新 songs 列表也是新源');
    });

    test('集合列表按实例身份比较：复用同一实例相等，换等长新实例不等', () {
      final List<SirenSong> liked = <SirenSong>[_song('s1')];
      final List<BasicLocalPlaylist> playlists = <BasicLocalPlaylist>[
        const BasicLocalPlaylist(id: 'p1', title: 'P1'),
      ];
      final List<SirenAlbum> serverAlbums = <SirenAlbum>[_album('a1', <SirenSong>[_song('s1')])];

      final BasicLibrarySourceKey first = _key(
        likedSongs: liked,
        localPlaylists: playlists,
        serverAlbums: serverAlbums,
        localCollectionsAvailable: true,
      );
      final BasicLibrarySourceKey same = _key(
        likedSongs: liked,
        localPlaylists: playlists,
        serverAlbums: serverAlbums,
        localCollectionsAvailable: true,
      );
      expect(first.sameAs(same), isTrue);

      final BasicLibrarySourceKey replaced = _key(
        likedSongs: <SirenSong>[_song('s1')],
        localPlaylists: playlists,
        serverAlbums: serverAlbums,
        localCollectionsAvailable: true,
      );
      expect(first.sameAs(replaced), isFalse, reason: '等长新实例 = 新源');
    });

    test('album 详情按 id + songs 身份；同名不同曲目表不相等', () {
      final List<SirenSong> tracks = <SirenSong>[_song('s1'), _song('s2')];
      final SirenAlbum album = _album('a1', tracks);
      final BasicLibrarySourceKey first = _key(album: album);
      final BasicLibrarySourceKey same =
          _key(album: _album('a1', tracks));
      expect(first.sameAs(same), isTrue);
      final BasicLibrarySourceKey replaced =
          _key(album: _album('a1', <SirenSong>[_song('s1')]));
      expect(first.sameAs(replaced), isFalse);
    });
  });

  group('BasicViewState：legacy 手建状态仍走旧 fallback', () {
    test('默认 ready=true / selectedLaneIndex=-1，currentLaneItems 走 laneItems', () {
      final List<BasicListItem> lane = <BasicListItem>[
        const BasicListItem(title: 'Song One', kind: 'song', index: 0, id: 's1'),
        const BasicListItem(title: 'Song Two', kind: 'song', index: 1, id: 's2'),
      ];
      final BasicViewState state = BasicViewState(
        phase: BasicPhase.library,
        songs: <SirenSong>[_song('s1'), _song('s2')],
        selectedLane: 3,
        laneItems: <List<BasicListItem>>[
          const <BasicListItem>[],
          const <BasicListItem>[],
          const <BasicListItem>[],
          lane,
          const <BasicListItem>[],
        ],
      );
      expect(state.laneIndexReady, isTrue);
      expect(state.selectedLaneIndex, -1);
      expect(state.laneItemsGeneration, 0);
      expect(identical(state.currentLaneItems, lane), isTrue);
      expect(basicSelectedItemIndex(state, lane), 0,
          reason: '没有安装索引时 HUD/场景仍用旧扫描得到行号');
    });

    test('pending（ready=false）时 currentLaneItems 为空，不暴露旧行', () {
      final List<BasicListItem> lane = <BasicListItem>[
        const BasicListItem(title: 'Song One', kind: 'song', index: 0, id: 's1'),
      ];
      final BasicViewState state = BasicViewState(
        phase: BasicPhase.library,
        songs: <SirenSong>[_song('s1')],
        selectedLane: 3,
        laneItems: <List<BasicListItem>>[const <BasicListItem>[], const <BasicListItem>[],
          const <BasicListItem>[], lane, const <BasicListItem>[]],
        laneIndexReady: false,
      );
      expect(state.currentLaneItems, isEmpty);
    });

    test('copyWith 只改新元数据时不丢 laneItems', () {
      final List<BasicListItem> lane = <BasicListItem>[
        const BasicListItem(title: 'Song One', kind: 'song', index: 0, id: 's1'),
      ];
      final BasicViewState state = BasicViewState(
        phase: BasicPhase.library,
        selectedLane: 3,
        laneItems: <List<BasicListItem>>[const <BasicListItem>[], const <BasicListItem>[],
          const <BasicListItem>[], lane, const <BasicListItem>[]],
      );
      final BasicViewState copy = state.copyWith(
        laneIndexReady: false,
        laneItemsGeneration: 7,
        selectedLaneIndex: 0,
      );
      expect(copy.laneIndexReady, isFalse);
      expect(copy.laneItemsGeneration, 7);
      expect(copy.selectedLaneIndex, 0);
      expect(identical(copy.currentLaneItems, lane), isFalse,
          reason: 'ready=false 时不得暴露行');
    });
  });

/// 行投影逐字段相等（`BasicListItem` 没有 `==`，只能比字段）。
bool sameItems(List<BasicListItem> a, List<BasicListItem> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i += 1) {
    final BasicListItem x = a[i];
    final BasicListItem y = b[i];
    if (x.title != y.title ||
        x.kind != y.kind ||
        x.index != y.index ||
        x.id != y.id ||
        x.cover != y.cover ||
        x.artist != y.artist ||
        x.album != y.album ||
        x.albumId != y.albumId) {
      return false;
    }
  }
  return true;
}

  group('controller：generation 调度', () {
    late _CatalogServer server;
    late _SilentAudio audio;
    late _IndexGate gate;
    late BasicController controller;

    setUp(() {
      server = _CatalogServer(<String>['s1', 's2']);
      audio = _SilentAudio();
      gate = _IndexGate();
      controller = BasicController(
        audio: audio,
        repository: server.repository(),
        indexPool: gate.pool,
      );
    });

    tearDown(() async {
      controller.dispose();
      await gate.pool.close();
    });

    test('首份索引未装好时重复 publish/播放器 tick 不再提交新 build', () async {
      await controller.boot();
      await _settle();
      expect(gate.buildCount, 1, reason: '曲库到位只该提交一份索引');
      expect(controller.state.laneIndexReady, isFalse);
      // pending 且从未装过快照：发布形状仍是固定五列空表（不能是零列，
      // 否则 laneItems[3] 之类的下标会直接越界）。
      expect(controller.state.laneItems.length, 5,
          reason: 'pending 也要固定五列，形状是 HUD 5×8 的几何契约');
      expect(
          controller.state.laneItems.every(
              (List<BasicListItem> lane) => lane.isEmpty),
          isTrue,
          reason: '首份 generation 还没装：只保证列数，不造行');

      // 播放器 tick / 远端状态回调都会 _publish：不得再排队。
      controller.pumpForTest(0.2);
      controller.pumpForTest(0.4);
      await _settle();
      expect(gate.buildCount, 1);

      gate.release(gate.generations.single);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      expect(controller.state.laneItems.length, 5);
      expect(controller.state.laneItems[3].map((BasicListItem i) => i.id),
          <String>['s1', 's2']);
      expect(controller.state.selection?.id, 's1',
          reason: '首个 generation 安装后才做冷启动默认选中');

      // 装好后的 tick 继续复用同一份快照。
      controller.pumpForTest(0.6);
      await _settle();
      expect(gate.buildCount, 1);
    });

    test('目录 index/anchor 的 copyWith 不提交新 build，选中行仍随 index', () async {
      await controller.boot();
      await _settle();
      gate.release(gate.generations.single);
      await _settle();

      await controller.openAllSirenSongs();
      await _settle();
      expect(gate.buildCount, 2, reason: '目录是新源（phase/directory 变了）');
      gate.release(gate.generations.last);
      await _settle();
      final int readyBuilds = gate.buildCount;

      await controller.stepLibrarySelection(1);
      await _settle();
      expect(gate.buildCount, readyBuilds,
          reason: '目录 index 变化只是滚动/选中状态，不得重建索引');
      expect(controller.state.laneIndexReady, isTrue);
      expect(controller.state.selectedLaneIndex, 1,
          reason: '目录选中行来自 directory.index');
      expect(controller.state.selection?.id, 's2');
    });

    test('同长度替换是新源；乱序完成只发布最新代次', () async {
      await controller.boot();
      await _settle();
      final int firstGeneration = gate.generations.single;

      // 同长度（2 → 2）换源，但列表实例与内容都变了。
      server.songs = <String>['x1', 'x2'];
      await controller.retry();
      await _settle();
      expect(gate.buildCount, 2, reason: '同长度替换不得因长度相等而跳过');
      final int secondGeneration = gate.generations.last;

      // 再来一份新源（第三份），让第二份成为过期结果。
      server.songs = <String>['y1', 'y2'];
      await controller.retry();
      await _settle();
      expect(gate.buildCount, 3);
      final int thirdGeneration = gate.generations.last;

      // 乱序：先放行旧代次，再放行最新代次。
      gate.release(secondGeneration);
      await _settle();
      // 未就绪时形状仍是五列；如果留着旧源快照就继续发布旧源完整行表，
      // 既不能变零列，也不能把新源（x*/y*）的行提前暴露出去。
      expect(controller.state.laneItems.length, 5,
          reason: '任一 generation 在途都必须保持五列形状');
      expect(gate.buildCount, 3, reason: '发布旧行表不得重新提交 build');
      final List<List<BasicListItem>> inFlight = controller.state.laneItems;
      final List<String> inFlightSongs = inFlight[3]
          .map((BasicListItem i) => i.id)
          .toList(growable: false);
      expect(inFlightSongs, isNot(<String>['x1', 'x2']),
          reason: '过期结果不得安装');
      expect(inFlightSongs, isNot(<String>['y1', 'y2']),
          reason: '新源在途时不得提前暴露新行');
      expect(controller.state.laneIndexReady, isFalse);

      gate.release(thirdGeneration);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      expect(controller.state.laneItems[3].map((BasicListItem i) => i.id),
          <String>['y1', 'y2']);
      expect(controller.state.laneItemsGeneration, thirdGeneration);
      expect(controller.state.songs.map((SirenSong s) => s.id),
          <String>['y1', 'y2']);
      expect(firstGeneration, lessThan(secondGeneration));
    });

    test('一次失败不逐帧重试；换源后才重新提交', () async {
      await controller.boot();
      await _settle();
      gate.failNext = true;
      gate.release(gate.generations.single);
      await _settle();
      expect(controller.state.laneIndexReady, isFalse);
      final int afterFailure = gate.buildCount;

      for (int i = 0; i < 5; i += 1) {
        controller.pumpForTest(0.1);
      }
      await _settle();
      expect(gate.buildCount, afterFailure, reason: '失败 key 不得每帧重试');

      server.songs = <String>['z1', 'z2'];
      await controller.retry();
      await _settle();
      expect(gate.buildCount, afterFailure + 1, reason: '换源才允许再提交');
      gate.release(gate.generations.last);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
    });

    test('lane 输入按分支收窄：与分支无关的集合不下发', () async {
      await controller.boot();
      await _settle();
      final int generation = gate.generations.single;

      final BasicLibraryLaneState songsLane = gate.laneState(generation, 3);
      expect(songsLane.songs.map((SirenSong s) => s.id), <String>['s1', 's2']);
      expect(songsLane.albums, isEmpty, reason: '全部歌曲列不读 albums');
      expect(songsLane.localPlaylists, isEmpty);
      expect(songsLane.serverAlbums, isEmpty);

      final BasicLibraryLaneState albumsLane = gate.laneState(generation, 4);
      expect(albumsLane.songs, isEmpty, reason: '全部专辑列不读 songs');
      expect(albumsLane.albums.length, 1);

      BasicLibraryLaneState searchLane = gate.laneState(generation, 0);
      // 空关键词：`basicLibraryItems` 对搜索结果列直接早退成空表，所以这一列
      // 连输入都不该带列表（否则整库曲目会被白拷进 isolate 算一份没人用的行）。
      expect(searchLane.query, isEmpty);
      expect(searchLane.songs, isEmpty);
      expect(searchLane.albums, isEmpty);
      expect(searchLane.localPlaylists, isEmpty);

      gate.release(generation);
      await _settle();

      // 检索词是源身份的一部分：非空关键词 = 新代次，lane 0 只投**当前分类**
      // 的命中项（Qt `lists[0]` 只承载一类条目）。
      await controller.setQuery('Album');
      await _settle();
      expect(gate.buildCount, 2, reason: '检索词是源变化，必须重建索引');
      searchLane = gate.laneState(gate.generations.last, 0);
      expect(searchLane.query, 'Album');
      expect(searchLane.songs, isNotEmpty, reason: '曲目分类投命中的曲目行');
      expect(searchLane.albums, isEmpty, reason: '曲目分类不投专辑行');
      gate.release(gate.generations.last);
      await _settle();

      // 切到专辑分类后同样是新源（searchKind 进 source key）：新代次 lane 0
      // 只投专辑行、不再投曲目行。
      controller.setSearchKind('album');
      await _settle();
      expect(gate.buildCount, 3, reason: '切分类是源变化，必须重建索引');
      final BasicLibraryLaneState albumSearchLane =
          gate.laneState(gate.generations.last, 0);
      expect(albumSearchLane.albums, isNotEmpty);
      expect(albumSearchLane.songs, isEmpty, reason: '专辑分类不投曲目行');
      gate.release(gate.generations.last);
      await _settle();
    });

    test('每个 lane 的 worker 行投影与 basicLibraryItems(state) 等价', () async {
      await controller.boot();
      await _settle();
      gate.release(gate.generations.single);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      final int rootGeneration = controller.state.laneItemsGeneration;

      // 根页：换列不重建索引（selectedLane 不进 source key），但快照里那一列必须
      // 与同源 `basicLibraryItems(state)` 逐字段一致——worker 只中了该分支的列表，
      // 少投一份（或投错一份）行数/行序就会分叉。
      for (final int lane in <int>[3, 4, 1, 2, 0]) {
        await controller.selectLane(lane);
        await _settle();
        expect(controller.state.laneItemsGeneration, rootGeneration,
            reason: '换列不是源变化，不得重建索引');
        expect(sameItems(controller.state.laneItems[lane],
            basicLibraryItems(controller.state)), isTrue,
            reason: 'lane $lane 的行必须与模型投影一致');
      }

      // 目录分支优先于列分支：五列都必须是同一份 directory.songs 的行。
      await controller.openAllSirenSongs();
      await _settle();
      gate.release(gate.generations.last);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      final List<BasicListItem> expectedDir =
          basicLibraryItems(controller.state);
      for (final List<BasicListItem> lane in controller.state.laneItems) {
        expect(sameItems(lane, expectedDir), isTrue,
            reason: '目录打开时五列都只列目录曲目');
      }

      // 专辑分类：结果列只投专辑行，且与模型投影一致。
      // 先检索一次把目录收起来（`setQuery` 会 leaveDirectory），再切分类；
      // 切分类带非空关键词会立即重搜，是新源。
      await controller.setQuery('Album');
      await _settle();
      gate.release(gate.generations.last);
      await _settle();
      expect(controller.state.directory, isNull);
      controller.setSearchKind('album');
      await _settle();
      gate.release(gate.generations.last);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      await controller.selectLane(0);
      await _settle();
      expect(sameItems(controller.state.laneItems[0],
          basicLibraryItems(controller.state)), isTrue,
          reason: '专辑分类的结果列只列专辑行');
      expect(controller.state.albums, isNotEmpty);
      expect(controller.state.songs, isEmpty);
    });

    test('searchOutcome 缓存按源身份比较：同源复用，同长度新 list 必重算', () async {
      await controller.boot();
      await _settle();
      gate.release(gate.generations.single);
      await _settle();

      await controller.setQuery('s1');
      await _settle();
      final SearchOutcome first = controller.searchOutcome();
      expect(first.total, 1, reason: '曲库只有 s1/s2，命中 1 首');
      expect(identical(controller.searchOutcome(), first), isTrue,
          reason: '同一源身份必须命中缓存，不重算');

      // 滚动/播放器 tick 都不改源身份。
      controller.updateLibraryScroll(0.4);
      controller.pumpForTest(0.2);
      await _settle();
      expect(identical(controller.searchOutcome(), first), isTrue);

      // 同长度（2 → 2）换源：列表是新实例、内容也变了。
      server.songs = <String>['x1', 'x2'];
      await controller.retry();
      await _settle();
      final SearchOutcome afterCatalog = controller.searchOutcome();
      expect(identical(afterCatalog, first), isFalse,
          reason: '同长度新 list 是新源，必须按引用身份重算而不是复用缓存');
      expect(afterCatalog.total, 0, reason: '新曲库里已经没有 s1');

      // 分类切换也是源身份的一部分（同一份列表、不同结果页）。
      controller.setSearchKind('album');
      await _settle();
      final SearchOutcome albums = controller.searchOutcome();
      expect(albums.kind, 'album');
      expect(identical(albums, controller.searchOutcome()), isTrue,
          reason: '同源同分类仍需命中缓存');
      gate.release(gate.generations.last);
      await _settle();
    });

    test('搜索列的行表在滚动/播放器 publish 间保持同一实例', () async {
      await controller.boot();
      await _settle();
      gate.release(gate.generations.single);
      await _settle();

      await controller.setQuery('Song');
      await _settle();
      final int searchGeneration = gate.generations.last;
      gate.release(searchGeneration);
      await _settle();

      final List<SirenSong> firstSongs = controller.state.songs;
      final List<SirenAlbum> firstAlbums = controller.state.albums;
      expect(firstSongs.length, 2);
      controller.updateLibraryScroll(0.8);
      controller.pumpForTest(0.3);
      await _settle();

      expect(identical(firstSongs, controller.state.songs), isTrue,
          reason: '同一 source key 内搜索投影必须复用同一实例');
      expect(identical(firstAlbums, controller.state.albums), isTrue);
      expect(gate.buildCount, 2, reason: '滚动与 tick 不得触发搜索重建');

      // 搜索身份查行：命中同一 (kind,id)，与标题是否重复无关。
      expect(controller.state.selectedLaneIndex, greaterThanOrEqualTo(0));
      expect(controller.state.selection?.kind, 'song');
    });

    test('容量拒绝（null）同源不重提；换源后仍能重新排队并安装', () async {
      // controller 层唯一能造出「非错误 null」的就是容量闸门：5 lane 永远塞不满
      // 32 格，所以另开一个 1-worker 池先把队列顶到 31/32，让 boot 的首份索引
      // 正好被拒。池层容量语义另有 `basic_index_worker_test.dart` 的单测。
      final _GateExecutor executor = _GateExecutor();
      final BasicLibraryIndexPool pool =
          BasicLibraryIndexPool.test(maxWorkers: 1, executor: executor.execute);
      final _CatalogServer local = _CatalogServer(<String>['q1', 'q2']);
      final BasicController localController = BasicController(
        audio: _SilentAudio(),
        repository: local.repository(),
        indexPool: pool,
      );
      addTearDown(() async {
        localController.dispose();
        await pool.close();
      });

      // 1 个在跑 + 31 个排队 = 容量 32 顶满；这 32 个 lane 与 controller 同代次，
      // 因此不会被代次闸门取消，只会被容量闸门拒绝。
      unawaited(pool.build(
        BasicLibraryIndexInput(
          generation: 1,
          lanes: <BasicLibraryLaneState>[
            for (int i = 0; i < 32; i += 1) _emptyLane(),
          ],
        ),
      ));
      await _settle();
      expect(pool.queuedJobs, 31, reason: '1 个在跑 + 31 个排队，把容量顶满');
      final int dispatchedBeforeBoot = executor.requests.length;
      expect(dispatchedBeforeBoot, 1, reason: '1 worker 只该分派 1 个 lane');

      await localController.boot();
      await _settle();
      expect(executor.requests.length, dispatchedBeforeBoot,
          reason: '容量闸门拒绝时不得把 controller 的 lane 排进队列');
      expect(localController.state.laneIndexReady, isFalse,
          reason: '被容量拒绝等于没有快照，不得假装就绪');
      expect(localController.state.laneItems.length, 5,
          reason: '被拒绝时仍是固定五列空表');

      // 同一份源：多帧 publish 不得再提交（null 收尾会 `_publish()`，没有
      // `_rejectedLaneKey` 闸门时这里会变成微任务级自激重提）。
      for (int i = 0; i < 8; i += 1) {
        localController.pumpForTest(0.1);
      }
      await _settle();
      expect(executor.requests.length, dispatchedBeforeBoot,
          reason: '同一份源被拒绝后不得自动重提');
      expect(pool.queuedJobs, 31, reason: '被拒绝不得污染队列');

      // 腾空队列后换源：新源身份不在「被拒绝」的记账里，必须能重新排队并安装。
      await executor.drain();
      await _settle();
      expect(pool.queuedJobs, 0);
      local.songs = <String>['w1', 'w2'];
      await localController.retry();
      await _settle();
      expect(executor.requests.length, greaterThan(dispatchedBeforeBoot),
          reason: '换源必须能重新提交索引');
      await executor.drain();
      await _settle();
      expect(localController.state.laneIndexReady, isTrue);
      expect(
          localController.state.laneItems[3].map((BasicListItem i) => i.id),
          <String>['w1', 'w2']);
    });
  });
  group('本机歌单：等长替换是新源（行为回归）', () {
    // 旧实现靠 `_collectionsDigest()` 逐项摘要识别「同长度替换」；现在源身份按
    // 列表引用身份比较。这里用真实 controller 路径（同一份曲库、同一份 lane
    // 输入）验证契约本身没退化：等长换一份歌单必须重新提交索引并换掉行投影。
    late _CatalogServer server;
    late _SilentAudio audio;
    late _IndexGate gate;
    late _LocalCollections collections;
    late BasicController controller;

    setUp(() {
      server = _CatalogServer(<String>['s1', 's2']);
      audio = _SilentAudio();
      gate = _IndexGate();
      collections = _LocalCollections(
        rows: <BasicLocalPlaylist>[
          const BasicLocalPlaylist(id: 'p1', title: 'Playlist One'),
        ],
      );
      controller = BasicController(
        audio: audio,
        repository: server.repository(),
        collections: collections,
        indexPool: gate.pool,
      );
    });

    tearDown(() async {
      controller.dispose();
      await gate.pool.close();
    });

    test('同长度本机歌单替换后重新查询：重新提交索引且行投影换源', () async {
      await controller.boot();
      await _settle();
      expect(controller.state.localCollectionsAvailable, isTrue,
          reason: '端口查得动就该是「可用」，不是空库');
      gate.release(gate.generations.single);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      expect(controller.state.laneItems[2].map((BasicListItem i) => i.id),
          <String>['p1'],
          reason: '首份快照的「我的歌单」列来自本机端口');
      final int buildsAfterFirst = gate.buildCount;

      // 等长（1 → 1）替换：长度不变，内容与列表实例都变了。
      collections.rows = <BasicLocalPlaylist>[
        const BasicLocalPlaylist(id: 'p2', title: 'Playlist Two'),
      ];
      controller.refreshLocalCollections();
      await _settle();

      expect(gate.buildCount, greaterThan(buildsAfterFirst),
          reason: '等长替换是新源：不得因长度相等而跳过重建');
      gate.release(gate.generations.last);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      expect(controller.state.laneItems[2].map((BasicListItem i) => i.id),
          <String>['p2'],
          reason: '缓存若按长度或旧摘要判等，这里会留着 p1');
      expect(controller.state.localPlaylists.single.id, 'p2');
    });
  });
}
