import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/basic/qt_scene_view.dart';

/// Qt 场景视图的契约测试：快照词表、身份键、通道下发与去重、动作按 viewId 分发。
SirenSong _song(String id, {String title = ''}) => SirenSong(
      id: id,
      title: title.isEmpty ? 'song-$id' : title,
      artist: 'artist',
      album: 'album',
      albumId: 'album-$id',
      cover: '',
      sourceUrl: '',
      lyricUrl: '',
      durationMs: 0,
    );

SirenAlbum _album(String id) => SirenAlbum(
      id: id,
      name: 'album-$id',
      artist: 'artist',
      cover: '',
      songCount: 0,
      songs: const <SirenSong>[],
    );

/// 只为身份签名服务的目录替身（真实字段全给，避免测试构造半真对象）。
BasicDirectory _directory(String id, {int index = 0}) => BasicDirectory(
      provider: 'siren',
      kind: 'playlist',
      id: id,
      key: 'siren:playlist:$id',
      title: 'dir-$id',
      artist: '',
      cover: '',
      description: '',
      trackCount: 0,
      songs: const <SirenSong>[],
      ids: const <String>[],
      cursor: 0,
      index: index,
    );

BasicViewState _state({
  BasicPhase phase = BasicPhase.library,
  SirenSong? song,
  BasicSelection? selection,
  int selectedLane = basicDefaultLane,
  List<SirenSong> songs = const <SirenSong>[],
  List<SirenAlbum> albums = const <SirenAlbum>[],
  bool dark = true,
  bool playing = false,
  List<List<BasicListItem>> laneItems = const <List<BasicListItem>>[],
  bool laneIndexReady = true,
  int selectedLaneIndex = -1,
  double? listPosition,
  BasicDirectory? directory,
}) =>
    BasicViewState(
      phase: phase,
      song: song,
      selection: selection,
      selectedLane: selectedLane,
      songs: songs,
      albums: albums,
      dark: dark,
      playing: playing,
      laneItems: laneItems,
      laneIndexReady: laneIndexReady,
      selectedLaneIndex: selectedLaneIndex,
      listPosition: listPosition,
      directory: directory,
    );

/// 计数列表桩：证明「已装索引 ready」的选中路径不再全量重建/重扫源列表。
///
/// 只数 `operator []`（元素读取）；`length` 读取不算扫描，否则任何有界实现都要被它拖死。
class _CountingList<T> extends ListBase<T> {
  _CountingList(this.inner);

  final List<T> inner;

  int reads = 0;

  @override
  int get length => inner.length;

  @override
  set length(int value) => inner.length = value;

  @override
  T operator [](int index) {
    reads += 1;
    return inner[index];
  }

  @override
  void operator []=(int index, T value) => inner[index] = value;
}

/// 歌曲行（歌曲列/资料库列的行投影形状）。
BasicListItem _songRow(String id, int index, {String albumId = '', String cover = ''}) =>
    BasicListItem(
      title: 'song-$id',
      kind: 'song',
      index: index,
      id: id,
      cover: cover,
      albumId: albumId,
    );

/// 不带封面的歌曲（塞壬 `/api/songs` 的真实形状：专辑封面上才在 `/api/albums` 上）。
SirenSong _bareSong(String id, {String albumId = ''}) => SirenSong(
      id: id,
      title: 'song-$id',
      artist: 'artist',
      album: 'album',
      albumId: albumId,
      cover: '',
      sourceUrl: '',
      lyricUrl: '',
      durationMs: 0,
    );

SirenAlbum _albumWith(String id, String cover) => SirenAlbum(
      id: id,
      name: 'album-$id',
      artist: 'artist',
      cover: cover,
      songCount: 0,
      songs: const <SirenSong>[],
    );

/// 五列里只有 [lane] 有内容（空列就是空槽，不造占位）。
List<List<BasicListItem>> _lanesWith(int lane, List<BasicListItem> items) =>
    <List<BasicListItem>>[
      for (int i = 0; i < qtSceneLaneCount; i++)
        if (i == lane) items else const <BasicListItem>[],
    ];

Map<String, Object?> _decode(String snapshot) =>
    jsonDecode(snapshot) as Map<String, Object?>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('qtSceneModeOf', () {
    test('library/boot → archive, detail/lyrics → detail', () {
      expect(qtSceneModeOf(_state()), 'archive');
      expect(qtSceneModeOf(_state(phase: BasicPhase.boot)), 'archive');
      expect(qtSceneModeOf(_state(phase: BasicPhase.detail)), 'detail');
      expect(qtSceneModeOf(_state(phase: BasicPhase.lyrics)), 'detail');
    });
  });

  group('qtSceneSelectedIndexOf', () {
    test('选中曲目在可见列表里的行号', () {
      final SirenSong a = _song('a');
      final SirenSong b = _song('b');
      expect(
        qtSceneSelectedIndexOf(_state(song: b, songs: <SirenSong>[a, b])),
        1,
      );
    });

    test('专辑行（全部专辑列）返回列表行号，不再恒为 -1', () {
      // 回归：state.song 在专辑列被清空（选中的是专辑行），旧实现只查
      // state.songs ⇒ 恒 -1 ⇒ Qt 侧不 select（滚动只有镜头动、高亮不换）。
      final List<SirenAlbum> albums = <SirenAlbum>[
        _album('a1'),
        _album('a2'),
        _album('a3'),
      ];
      expect(
        qtSceneSelectedIndexOf(_state(
          selectedLane: 4,
          albums: albums,
          selection: const BasicSelection(kind: 'album', id: 'a2'),
        )),
        1,
      );
    });

    test('没有选中 / 选中不在列表里 → -1', () {
      expect(qtSceneSelectedIndexOf(_state()), -1);
      expect(
        qtSceneSelectedIndexOf(_state(song: _song('x'), songs: <SirenSong>[_song('a')])),
        -1,
      );
    });
  });

  group('qtSceneSelectedIndexOf：已装索引 ready 的常数路径', () {
    test('ready 且 selectedLaneIndex 有效：直接返回该下标，不重建/重扫源列表', () {
      // 已装列顺序与 state.songs **不同**（收藏列/搜索列的真实形状）：旧实现走
      // basicLibraryItems 重建、按 state.songs 的顺序找，会给出错误行号。
      final _CountingList<SirenSong> songs =
          _CountingList<SirenSong>(<SirenSong>[_song('a'), _song('b')]);
      final _CountingList<BasicListItem> lane = _CountingList<BasicListItem>(
        <BasicListItem>[
          _songRow('b', 1),
          for (int i = 0; i < 400; i++) _songRow('x$i', 0),
          _songRow('a', 0),
        ],
      );
      final BasicViewState state = _state(
        songs: songs,
        selection: const BasicSelection(kind: 'song', id: 'b'),
        laneItems: _lanesWith(3, lane),
        selectedLaneIndex: 0,
      );
      expect(qtSceneSelectedIndexOf(state), 0,
          reason: '已装索引里 b 是第 0 行；不能再用 state.songs 的重建顺序冒充');
      // 只读被校验的那一行（O(1)）：400 条的长列也不许因此多读一次。旧实现要逐条
      // 重建 + 扫描，读数与列长成正比（401 条就是 401 次起步）。
      expect(lane.reads, lessThanOrEqualTo(2),
          reason: 'ready 快路径只校验一行，读数与列长无关');
      expect(songs.reads, 0, reason: 'ready 快路径不许回源列表扫身份');
    });

    test('laneIndexReady=false：pending 不暴露上一代次的行，恒 -1', () {
      // 控制器在新 generation 在飞时发布 laneIndexReady=false + 上一份五列（旧几何）。
      // 旧实现照样按旧 selection 在旧行里找到行号 ⇒ Qt 选中已经不存在的行。
      final _CountingList<BasicListItem> staleLane = _CountingList<BasicListItem>(
        <BasicListItem>[_songRow('a', 0), _songRow('b', 1)],
      );
      final BasicViewState pending = _state(
        songs: <SirenSong>[_song('a'), _song('b')],
        selection: const BasicSelection(kind: 'song', id: 'b'),
        laneItems: _lanesWith(3, staleLane),
        laneIndexReady: false,
        selectedLaneIndex: 1,
      );
      expect(qtSceneSelectedIndexOf(pending), -1,
          reason: '行还不可信时不许拿旧 snapshot 的选中行喂给 Qt');
      expect(staleLane.reads, 0, reason: 'pending 连旧行都不该读');
    });

    test('已装索引但 selectedLaneIndex 无效：按身份回落到真实行，重复帧不再扫列', () {
      final _CountingList<BasicListItem> lane = _CountingList<BasicListItem>(
        <BasicListItem>[_songRow('b', 1), _songRow('a', 0)],
      );
      final BasicViewState state = _state(
        songs: <SirenSong>[_song('a'), _song('b')],
        selection: const BasicSelection(kind: 'song', id: 'a'),
        laneItems: _lanesWith(3, lane),
        // 控制器可能给 0/album fallback 这类"没身份"的下标，或 -1 越界。
        selectedLaneIndex: 5,
      );
      expect(qtSceneSelectedIndexOf(state), 1,
          reason: '索引不可信时必须按 (kind,id) 找出真实行，而不是相信任意下标');
      final int firstFrameReads = lane.reads;
      expect(firstFrameReads, greaterThan(0), reason: '首次回落需要一次有界扫描');
      // 拖动中同一状态每帧重算：有界缓存命中，不再整列重扫。
      expect(qtSceneSelectedIndexOf(state), 1);
      expect(lane.reads, firstFrameReads,
          reason: '同一状态的重复帧不许逐帧全列扫描（滚动时会退化成 O(n)/帧）');
    });

    test('安装下标与身份矛盾时以身份为准（目录 index 语义除外）', () {
      final List<BasicListItem> lane = <BasicListItem>[
        _songRow('x', 0),
        _songRow('y', 1),
      ];
      final BasicViewState state = _state(
        songs: <SirenSong>[_song('x'), _song('y')],
        selection: const BasicSelection(kind: 'song', id: 'y'),
        laneItems: _lanesWith(3, lane),
        selectedLaneIndex: 0,
      );
      expect(qtSceneSelectedIndexOf(state), 1,
          reason: '下标指向 x 但身份是 y：行号必须是 y 的真实行，不能选中别人的行');
    });

    test('legacy 手建状态（laneItems 空）仍按 basicLibraryItems 的身份扫描', () {
      final _CountingList<SirenSong> songs =
          _CountingList<SirenSong>(<SirenSong>[_song('a'), _song('b')]);
      expect(
        qtSceneSelectedIndexOf(_state(song: _song('b'), songs: songs)),
        1,
        reason: '没有语义表时不许改语义：旧扫描给出 state.songs 顺序里的行号',
      );
    });

    test('身份缺失（无 selection、无 song）绝不按目录位置虚构选中', () {
      // 旧实现此时恒 -1（两条身份扫描都不成立）。目录只是「列表被换成了谁」，
      // 不是「本地已经选中了哪一行」；拿 directory.index 当行号等于凭空选中。
      final BasicViewState state = _state(
        songs: <SirenSong>[_song('a'), _song('b'), _song('c')],
        // 目录位置 2 指向 c：没有本地选中身份时它也不能被当成选中。
        directory: _directory('dir-1', index: 2),
        laneItems: _lanesWith(3, <BasicListItem>[
          _songRow('a', 0),
          _songRow('b', 1),
          _songRow('c', 2),
        ]),
        selectedLaneIndex: 2,
      );
      expect(qtSceneSelectedIndexOf(state), -1,
          reason: '没有本地选中身份时目录位置不算选中（原生不许拿它 select）');
    });

    test('显式 selection 在已装列里找不到：仍回退 state.song 的行（不越权改优先级）', () {
      // 旧顺序：先 selection，找不到再 song。快路径不能因为"有 selection"就
      // 直接返回 -1 把 song 那条真实选中丢掉。
      final BasicViewState state = _state(
        song: _song('c'),
        songs: <SirenSong>[_song('a'), _song('b'), _song('c')],
        selection: const BasicSelection(kind: 'song', id: 'gone'),
        laneItems: _lanesWith(3, <BasicListItem>[
          _songRow('a', 0),
          _songRow('b', 1),
          _songRow('c', 2),
        ]),
        selectedLaneIndex: -1,
      );
      expect(qtSceneSelectedIndexOf(state), 2,
          reason: 'selection 不在行里时必须退到 state.song，与旧实现同一条退让链');
    });

    test('selection 与 song 各指一行：selection 优先（song 不许抢行）', () {
      // 「收藏专辑」列：选中是专辑行 al2，而 state.song 仍是早先播放的 a（曲目身份
      // 在这一列根本不存在）。控制器给的下标 0 指向 al1（song 折出来的位置）。
      final BasicViewState state = _state(
        song: _song('a'),
        songs: <SirenSong>[_song('a')],
        selection: const BasicSelection(kind: 'album', id: 'al2'),
        selectedLane: 4,
        albums: <SirenAlbum>[_albumWith('al1', ''), _albumWith('al2', '')],
        laneItems: _lanesWith(4, <BasicListItem>[
          const BasicListItem(title: 'al1', kind: 'album', index: 0, id: 'al1'),
          const BasicListItem(title: 'al2', kind: 'album', index: 1, id: 'al2'),
        ]),
        selectedLaneIndex: 0,
      );
      expect(qtSceneSelectedIndexOf(state), 1,
          reason: '专辑行的 selection 是这一列的选中；不能被 state.song 顶掉');
    });
  });

  group('封面 fallback：同一专辑列表不再逐格线性扫', () {
    test('一次快照 + 全格只按专辑数读一次，第二次调用不再读', () {
      final _CountingList<SirenAlbum> albums = _CountingList<SirenAlbum>(
        <SirenAlbum>[
          _albumWith('album-1', 'https://cover/1.jpg'),
          _albumWith('album-2', 'https://cover/2.jpg'),
          _albumWith('album-x', 'https://cover/x.jpg'),
        ],
      );
      final List<BasicListItem> lane = <BasicListItem>[
        for (int i = 0; i < qtScenePhysicalRows; i++)
          _songRow('s$i', i, albumId: 'album-x'),
      ];
      final BasicViewState state = _state(
        song: _bareSong('s0', albumId: 'album-x'),
        songs: <SirenSong>[_bareSong('s0', albumId: 'album-x')],
        albums: albums,
        laneItems: _lanesWith(3, lane),
      );
      final Map<String, Object?> first = _decode(qtSceneStateSnapshot(state));
      final Map<String, Object?> current =
          (first['current']! as Map<Object?, Object?>).cast<String, Object?>();
      expect(current['cover'], 'https://cover/x.jpg');
      final List<Object?> cells = first['cells']! as List<Object?>;
      expect(cells, isNotEmpty);
      expect(
        (cells.first! as Map<Object?, Object?>)['c'],
        'https://cover/x.jpg',
        reason: '每格封面仍必须来自同一张专辑的真实封面',
      );
      expect(albums.reads, lessThanOrEqualTo(albums.length),
          reason: '一次快照 + 8 格最多只该扫一遍专辑列表（旧实现是 9 次线性扫）');

      final int readsAfterFirst = albums.reads;
      _decode(qtSceneStateSnapshot(state));
      expect(albums.reads, readsAfterFirst, reason: '同一份专辑列表的下一帧不许再扫');
    });

    test('重复 id 取第一条（与旧线性扫同义），换列表实例即失效', () {
      final SirenSong bare = _bareSong('s', albumId: 'dup');
      final List<BasicListItem> lane = <BasicListItem>[_songRow('s', 0, albumId: 'dup')];
      final _CountingList<SirenAlbum> first = _CountingList<SirenAlbum>(
        <SirenAlbum>[
          _albumWith('dup', 'https://cover/first.jpg'),
          _albumWith('dup', 'https://cover/second.jpg'),
        ],
      );
      final BasicViewState withFirst = _state(
        song: bare,
        songs: <SirenSong>[bare],
        albums: first,
        laneItems: _lanesWith(3, lane),
      );
      Map<String, Object?> coverOf(BasicViewState state) {
        final Map<String, Object?> payload = _decode(qtSceneStateSnapshot(state));
        return (payload['current']! as Map<Object?, Object?>).cast<String, Object?>();
      }

      expect(coverOf(withFirst)['cover'], 'https://cover/first.jpg',
          reason: '同 id 时第一条胜出，与旧 indexWhere 首匹配一致');

      // 新的列表实例（曲库换份/刷新）必须让缓存失效，不能把旧封面贴上去。
      final BasicViewState refreshed = _state(
        song: bare,
        songs: <SirenSong>[bare],
        albums: <SirenAlbum>[
          _albumWith('dup', 'https://cover/fresh.jpg'),
        ],
        laneItems: _lanesWith(3, lane),
      );
      expect(coverOf(refreshed)['cover'], 'https://cover/fresh.jpg');
    });
  });

  group('qtSceneRowOfCell：pending 不挑行', () {
    const BasicListItem a = BasicListItem(title: 'a', kind: 'song', index: 0, id: 'a');
    final List<BasicListItem> stale = <BasicListItem>[a];

    test('ready：身份/几何都折得出行', () {
      final BasicViewState state = _state(
        laneItems: _lanesWith(3, stale),
        listPosition: 0,
      );
      expect(qtSceneRowOfCell(state, const QtSceneCellRef(3, 12)), 0);
      expect(
        qtSceneRowOfCell(state, const QtSceneCellRef(3, 12, kind: 'song', id: 'a')),
        0,
      );
    });

    test('laneIndexReady=false：行不可信，点选一律折不出行（不选中旧快照的歌）', () {
      final BasicViewState pending = _state(
        laneItems: _lanesWith(3, stale),
        laneIndexReady: false,
        listPosition: 0,
      );
      expect(qtSceneRowOfCell(pending, const QtSceneCellRef(3, 12)), isNull);
      expect(
        qtSceneRowOfCell(pending, const QtSceneCellRef(3, 12, kind: 'song', id: 'a')),
        isNull,
        reason: '原生带着上一代次的身份回来时，也不能折成那一行去换歌',
      );
    });
  });

  group('origin：输入/动作按 (viewId, ctx) 校验', () {
    test('ctx 不匹配 / 缺 ctx / 未登记的动作为一律不交给页面', () async {
      final List<String> delivered = <String>[];
      QtSceneActions.resetForTest();
      QtSceneActions.register(7, delivered.add);
      QtSceneActions.setContext(7, 3);

      // 旧代次（换目录前）的迟到动作：丢弃。
      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': 7, 'ctx': 2, 'action': 'archive-select:1|2|song|x'},
      ));
      expect(delivered, isEmpty);

      // 当前代次：正常送达。
      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': 7, 'ctx': 3, 'action': 'archive-scroll:commit:1.0'},
      ));
      expect(delivered, <String>['archive-scroll:commit:1.0']);

      // 不带 ctx 的动作：没有归属可比对，丢弃。旧实现在这里 fail-open（"原生的老调用点
      // 放行"），等于让没带代次的动作穿透全部门禁——这正是 153 要根除的那一类。
      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': 7, 'action': 'archive-select:0:0'},
      ));
      expect(delivered, hasLength(1));

      // 没有 origin（viewId<0）的动作：丢弃。
      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': -1, 'ctx': 3, 'action': 'archive-select:0:0'},
      ));
      expect(delivered, hasLength(1));

      // 未注册的 viewId 不抛、不下发。
      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': 99, 'ctx': 3, 'action': 'archive-select:0:0'},
      ));
      expect(delivered, hasLength(1));

      // 已注销视图：登记表里没有它，同样丢弃。
      QtSceneActions.unregister(7);
      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': 7, 'ctx': 3, 'action': 'archive-select:0:0'},
      ));
      expect(delivered, hasLength(1));

      QtSceneActions.resetForTest();
    });
  });

  group('qtSceneIdentitySignature：只在集合身份变化时换代', () {
    test('拖动/惯性/选中变化不换代，换目录才换代', () {
      const BasicListItem item = BasicListItem(
        title: 'a',
        kind: 'song',
        index: 0,
        id: 'a',
        cover: 'https://cover/a.jpg',
      );
      final BasicViewState base = _state(
        songs: <SirenSong>[_song('a')],
        laneItems: const <List<BasicListItem>>[
          <BasicListItem>[item],
        ],
      );
      final BasicViewState scrolled = _state(
        song: _song('a'),
        songs: <SirenSong>[_song('a')],
        listPosition: 12.5,
        laneItems: const <List<BasicListItem>>[
          <BasicListItem>[item],
        ],
      );
      expect(qtSceneIdentitySignature(base), qtSceneIdentitySignature(scrolled));

      final BasicViewState otherDirectory = BasicViewState(
        phase: base.phase,
        songs: base.songs,
        laneItems: base.laneItems,
        directory: _directory('dir-1'),
      );
      expect(
        qtSceneIdentitySignature(otherDirectory),
        isNot(qtSceneIdentitySignature(base)),
      );
    });

    test('中间条目对调（条数、首末都不变）必须换代', () {
      const BasicListItem a = BasicListItem(title: 'a', kind: 'song', index: 0, id: 'a');
      const BasicListItem b = BasicListItem(title: 'b', kind: 'song', index: 1, id: 'b');
      const BasicListItem c = BasicListItem(title: 'c', kind: 'song', index: 2, id: 'c');
      final BasicViewState before = _state(
        laneItems: const <List<BasicListItem>>[
          <BasicListItem>[a, b, c],
        ],
      );
      final BasicViewState after = _state(
        laneItems: const <List<BasicListItem>>[
          <BasicListItem>[a, c, b],
        ],
      );
      // 旧实现只写 length:first:last → 这份集合变化完全不可见，代次不递增，Qt 侧仍把
      // 迟到输入当成"同一份上下文"，画面已被换成新顺序。
      expect(
        qtSceneIdentitySignature(before),
        isNot(qtSceneIdentitySignature(after)),
      );
      expect(qtSceneLaneIdentity(const <BasicListItem>[a, b, c]),
          isNot(qtSceneLaneIdentity(const <BasicListItem>[a, c, b])));
      // 首末也真的换了位置的相邻对调同样要变。
      expect(
        qtSceneLaneIdentity(const <BasicListItem>[a, b, c]),
        isNot(qtSceneLaneIdentity(const <BasicListItem>[b, a, c])),
      );
    });

    test('位置/播放/封面补全不换代：合法惯性不被自己的代次掐死', () {
      const BasicListItem a = BasicListItem(title: 'a', kind: 'song', index: 0, id: 'a');
      final BasicViewState base = _state(
        song: _song('a'),
        songs: <SirenSong>[_song('a')],
        laneItems: const <List<BasicListItem>>[
          <BasicListItem>[a],
        ],
      );
      final BasicViewState moved = _state(
        song: _song('a'),
        songs: <SirenSong>[_song('a')],
        playing: true,
        listPosition: 37.5,
        laneItems: base.laneItems,
      );
      expect(qtSceneIdentitySignature(base), qtSceneIdentitySignature(moved));
    });

    test('列表实例不同但内容相同 → 身份相同（重建列表不等于换集合）', () {
      const BasicListItem a = BasicListItem(title: 'a', kind: 'song', index: 0, id: 'a');
      const BasicListItem b = BasicListItem(title: 'b', kind: 'song', index: 1, id: 'b');
      final BasicViewState first = _state(
        laneItems: <List<BasicListItem>>[
          <BasicListItem>[a, b],
        ],
      );
      final BasicViewState rebuilt = _state(
        laneItems: <List<BasicListItem>>[
          <BasicListItem>[a, b],
        ],
      );
      expect(identical(first.laneItems.first, rebuilt.laneItems.first), isFalse);
      expect(qtSceneIdentitySignature(first), qtSceneIdentitySignature(rebuilt));
      final QtSceneIdentityTracker tracker = QtSceneIdentityTracker();
      expect(tracker.signature(first), qtSceneIdentitySignature(first));
      expect(tracker.signature(rebuilt), qtSceneIdentitySignature(rebuilt));
    });

    test('tracker 命中缓存后仍与纯函数一致（同一实例重复调用）', () {
      const BasicListItem a = BasicListItem(title: 'a', kind: 'song', index: 0, id: 'a');
      final List<BasicListItem> lane = <BasicListItem>[a];
      final BasicViewState state = _state(
        laneItems: <List<BasicListItem>>[lane],
      );
      final QtSceneIdentityTracker tracker = QtSceneIdentityTracker();
      final String firstCall = tracker.signature(state);
      final String secondCall = tracker.signature(state);
      expect(secondCall, firstCall);
      expect(secondCall, qtSceneIdentitySignature(state));
      tracker.reset();
      expect(tracker.signature(state), firstCall);
    });
  });

  group('qtSceneCellsOf：每格带自己的真实 metadata', () {
    test('c/a/b 来自本格源条目，不是选中项；空封面不带键', () {
      const BasicListItem withArt = BasicListItem(
        title: 'Song A',
        kind: 'song',
        index: 0,
        id: 'a',
        cover: 'https://cover/a.jpg',
        artist: 'Artist A',
        album: 'Album A',
        albumId: 'album-a',
      );
      const BasicListItem bare = BasicListItem(
        title: 'Song B',
        kind: 'song',
        index: 1,
        id: 'b',
      );
      final BasicViewState state = _state(
        laneItems: const <List<BasicListItem>>[
          <BasicListItem>[withArt, bare],
        ],
      );
      final List<Map<String, Object?>> cells = qtSceneCellsOf(state);
      expect(cells, isNotEmpty);
      final Map<String, Object?> first = cells.first;
      expect(first['k'], 'song');
      expect(first['i'], 'a');
      expect(first['c'], 'https://cover/a.jpg');
      expect(first['a'], 'Artist A');
      expect(first['b'], 'Album A');
      expect(first['r'], 0, reason: '绝对行：窗口基址 + 行');
      // 第 2 行是 bare：没有任何 metadata 键。
      final Map<String, Object?> second = cells[1];
      expect(second['i'], 'b');
      expect(second.containsKey('c'), isFalse);
      expect(second.containsKey('a'), isFalse);
      expect(second.containsKey('b'), isFalse);
    });
  });

  group('qtSceneStateSnapshot', () {
    test('有选中：带 index 与身份键，mode/dark 来自状态', () {
      final SirenSong a = _song('a');
      final Map<String, Object?> payload = _decode(qtSceneStateSnapshot(
        _state(phase: BasicPhase.detail, song: a, songs: <SirenSong>[a], dark: false),
      ));
      // v4：在 v3 的连续窗口（pos/lane）与 40 格语义槽位之上，加了
      // origin（view/ctx）与每格真实 metadata（c/a/b）。
      expect(payload['v'], 4);
      expect(payload['dark'], isFalse);
      expect(payload['mode'], 'detail');
      expect(payload['index'], 0);
      expect(payload['key'], 'siren:song:a');
      expect(payload['count'], 1);
    });

    test('无选中：不带 key（Qt 侧据此清掉旧封面），index=-1', () {
      final Map<String, Object?> payload =
          _decode(qtSceneStateSnapshot(_state(songs: <SirenSong>[_song('a')])));
      expect(payload.containsKey('key'), isFalse);
      expect(payload['index'], -1);
      expect(payload['mode'], 'archive');
    });

    test('封面走选中身份的 URL，没有选中就没有 current（Qt 据此清旧图）', () {
      final SirenSong withCover = SirenSong(
        id: 'c',
        title: 'song-c',
        artist: 'artist',
        album: 'album',
        albumId: 'album-c',
        cover: 'https://hycdn.cn/cover/c.jpg',
        sourceUrl: '',
        lyricUrl: '',
        durationMs: 0,
      );
      final Map<String, Object?> payload = _decode(qtSceneStateSnapshot(
        _state(song: withCover, songs: <SirenSong>[withCover]),
      ));
      final Map<String, Object?> current =
          (payload['current']! as Map<Object?, Object?>).cast<String, Object?>();
      expect(current['kind'], 'song');
      expect(current['id'], 'c');
      expect(current['cover'], 'https://hycdn.cn/cover/c.jpg');

      final Map<String, Object?> none =
          _decode(qtSceneStateSnapshot(_state(songs: <SirenSong>[withCover])));
      expect(none.containsKey('current'), isFalse,
          reason: '没有选中时不能带上一个 current，否则 Qt 会继续显示上一首的封面');
    });

    test('歌曲自身没有封面时用同一张专辑的真实封面，取不到就诚实留空', () {
      SirenSong bare = SirenSong(
        id: 'n1',
        title: 'song-n1',
        artist: 'artist',
        album: 'album-n1',
        albumId: 'album-n1',
        cover: '',
        sourceUrl: '',
        lyricUrl: '',
        durationMs: 0,
      );
      SirenAlbum album = SirenAlbum(
        id: 'album-n1',
        name: 'album-n1',
        artist: 'artist',
        cover: 'https://hycdn.cn/cover/n1.jpg',
        songCount: 1,
        songs: const <SirenSong>[],
      );
      Map<String, Object?> payload = _decode(qtSceneStateSnapshot(
        _state(song: bare, songs: <SirenSong>[bare], albums: <SirenAlbum>[album]),
      ));
      Map<String, Object?> current =
          (payload['current']! as Map<Object?, Object?>).cast<String, Object?>();
      expect(current['cover'], 'https://hycdn.cn/cover/n1.jpg',
          reason: '塞壬 /api/songs 不保证带封面，专辑封面上是真实数据，不能因此留白');

      Map<String, Object?> miss =
          _decode(qtSceneStateSnapshot(_state(song: bare, songs: <SirenSong>[bare])));
      Map<String, Object?> missCurrent =
          (miss['current']! as Map<Object?, Object?>).cast<String, Object?>();
      expect(missCurrent['cover'], '',
          reason: '找不到专辑就只能空字符串：Qt 据此显示占位盘面，不能编一个 URL');
    });

    test('播放状态只投影到 current.playing，不改选中/窗口（不冒充播放、不推播放指令）', () {
      // 48d93a0 起 `current.playing` 是**有意**投影的：内嵌 render-only 下 Qt 没有自己的
      // 播放器（NativeApplication.cpp:166-177 只投影 current），唱片旋转只能读这份真值。
      // 所以契约不是"payload 完全不变"，而是"只有 current.playing 变"。
      final SirenSong a = _song('a');
      Map<String, Object?> snap(bool playingState) =>
          _decode(qtSceneStateSnapshot(
              _state(song: a, songs: <SirenSong>[a], playing: playingState)));
      final Map<String, Object?> idle = snap(false);
      final Map<String, Object?> playing = snap(true);
      expect((playing['current']! as Map<Object?, Object?>)['playing'], true);
      expect((idle['current']! as Map<Object?, Object?>)['playing'], false);
      idle.remove('current');
      playing.remove('current');
      expect(playing, idle, reason: '除 current.playing 外，播放状态不许进快照');
    });
  });

  group('QtSceneStateSender', () {
    late List<MethodCall> calls;
    late QtSceneStateSender sender;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(qtSceneChannelName), (MethodCall call) async {
        calls.add(call);
        return null;
      });
      sender = QtSceneStateSender();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(qtSceneChannelName), null);
    });

    test('下发 state：带 viewId 与 json', () async {
      final bool sent = await sender.push(7, '{"v":1}');
      expect(sent, isTrue);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'state');
      // ctx 与写入快照的 ctx 是同一个值：原生用它给每个视图登记 origin。
      expect(
        calls.single.arguments,
        <String, Object?>{'viewId': 7, 'ctx': 0, 'json': '{"v":1}'},
      );
    });

    test('同一份快照不重复发；内容变了再发', () async {
      expect(await sender.push(7, '{"v":1}'), isTrue);
      expect(await sender.push(7, '{"v":1}'), isFalse);
      expect(await sender.push(7, '{"v":2}'), isTrue);
      expect(calls, hasLength(2));
    });

    test('forget 之后同一份快照会重发（重进页面时 Qt 侧需要重新拿到状态）', () async {
      expect(await sender.push(3, '{"v":1}'), isTrue);
      sender.forget(3);
      expect(await sender.push(3, '{"v":1}'), isTrue);
      expect(calls, hasLength(2));
    });

    test('原生回 false（未受理）时清掉去重，下一份同样的快照还会重发', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(qtSceneChannelName), (MethodCall call) async {
        calls.add(call);
        return false;
      });

      expect(await sender.push(9, '{"v":1}'), isFalse);
      expect(await sender.push(9, '{"v":1}'), isFalse);
      // 两次都真的发出去了：第一次被拒后记录已清，同一份快照不会被永久吞掉。
      expect(calls, hasLength(2));
    });
  });

  group('QtSceneActions', () {
    tearDown(QtSceneActions.resetForTest);

    test('原生 action 按 viewId 分发给对应回调', () async {
      final List<String> got = <String>[];
      QtSceneActions.register(11, got.add);
      QtSceneActions.register(12, (String action) => got.add('12:$action'));
      // 每个视图先登记自己的代次：动作必须带上它，未登记的动作一律丢弃（见上一条 group）。
      QtSceneActions.setContext(11, 4);
      QtSceneActions.setContext(12, 5);

      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': 12, 'ctx': 5, 'action': 'select:3'},
      ));
      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': 11, 'ctx': 4, 'action': 'viewer:open'},
      ));
      expect(got, <String>['12:select:3', 'viewer:open']);
    });

    test('未知 viewId / 未注册回调不抛异常', () async {
      final List<String> got = <String>[];
      QtSceneActions.register(11, got.add);
      QtSceneActions.setContext(11, 4);
      await QtSceneActions.handleNativeCall(const MethodCall(
        'action',
        <String, Object?>{'viewId': 99, 'ctx': 1, 'action': 'select:1'},
      ));
      expect(got, isEmpty);
      QtSceneActions.unregister(99);
    });
  });

  group('QtSceneView', () {
    test('QtSceneView 构造契约：state 必填，onAction/onCreated 可选', () {
      final QtSceneView view = QtSceneView(state: _state());
      expect(view.state.phase, BasicPhase.library);
      expect(view.onAction, isNull);
      expect(view.onCreated, isNull);
    });

    testWidgets('非 Android 平台渲染显式占位，不伪造 3D', (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await tester.pumpWidget(MaterialApp(
          home: Builder(builder: (BuildContext context) {
            return QtSceneView(state: _state(), onAction: (String _) {});
          }),
        ));
        expect(find.byType(QtSceneUnsupported), findsOneWidget);
        expect(find.textContaining('3D 场景预览仅在 Android 可用'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
