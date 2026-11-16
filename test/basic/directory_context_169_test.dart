// 目录物理折列 ≠ 根资料库所属列（DIRECTORY-CONTEXT-169）。
//
// 静态反例（代码链，不是实机日志）：siren_controller 的 _observeWindow 在普通拖动/惯性中
// 把最近行落成选中（_selectRow → _syncDirectoryIndex），目录里的 selectedLane 就是
// `laneAt(index)`：anchor 24 时 index 7→8 会让 3→4 地变，但目录身份、内容、顺序、根所属
// 列都没变。旧签名把 selectedLane 当上下文身份，于是这份合法滚动在 8 行边界被 Qt 的
// planApply 判成 Replacement：停 ticker、清 pending/回声，手势自己把自己掐死
// （Qt/src/EmbeddedSceneOrigin.h:349-380、EmbeddedSceneHost.cpp:412-433）。
//
// 本文件只钉 Dart 侧能静态证明的判据：
//   * 纯签名与增量缓存签名在“同目录 + 同有序集合 + 同来源列”下跨物理列/跨 40 窗口都不换代；
//   * 根换列 / 搜索词 / 真换目录 / 同长度中段换序 仍然换代；
//   * 生产 controller 路径：普通滚动不换代（小数位置、惯性回执保留），旧手势期间的显式
//     选行/±8 才换一代并收掉旧连续窗口起点（否则 Qt 把它当手势回声压住）。
//
// 169 只写测试、不运行（focused / 全部 basic / native 由后续唯一 runner 执行）；这里不
// 声称红绿，也不声称实机已修。真实 replacement 先退旧 timer 等原生语义已有 153 的测试。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/basic/platform_playback.dart';
import 'package:rhine_music_database/basic/qt_scene_view.dart';
import 'package:rhine_music_database/basic/siren_controller.dart';
import 'package:rhine_music_database/basic/siren_repository.dart';

/// 只记录调用、不出声的音频端口（与 library_scroll_sync_141_test 同款）。
class _RecordingAudio implements BasicAudioPort {
  final List<String> calls = <String>[];
  final List<void Function(BasicAudioState)> _listeners =
      <void Function(BasicAudioState)>[];
  final BasicAudioState _state = BasicAudioState.idle;

  @override
  BasicAudioState get state => _state;

  @override
  void addListener(void Function(BasicAudioState) listener) =>
      _listeners.add(listener);

  @override
  void removeListener(void Function(BasicAudioState) listener) =>
      _listeners.remove(listener);

  @override
  Future<void> prepare(String url, {required int generation}) async {
    calls.add('prepare:$url:$generation');
  }

  @override
  Future<void> play({required int generation}) async {
    calls.add('play:$generation');
  }

  @override
  Future<void> pause({required int generation}) async {
    calls.add('pause:$generation');
  }

  @override
  Future<void> seekTo(double positionMs, {required int generation}) async {
    calls.add('seek:$positionMs:$generation');
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
  }
}

SirenHttpResult _json(Object? body) {
  return SirenHttpResult(statusCode: 200, bytes: utf8.encode(jsonEncode(body)));
}

/// 真实 wire 形状的曲库（/api/songs + /api/albums + /api/song），不发网络请求。
SirenRepository _repository(List<String> songs) {
  return SirenRepository(
    get: (Uri uri) async {
      switch (uri.path) {
        case '/api/songs':
          return _json(<String, Object?>{
            'code': 0,
            'data': <Object?>[
              for (final String id in songs)
                <String, Object?>{
                  'cid': id,
                  'name': 'Song $id',
                  'albumCid': 'a1',
                  'artists': <Object?>['歌手甲'],
                },
            ],
          });
        case '/api/albums':
          return _json(<String, Object?>{
            'code': 0,
            'data': <Object?>[
              <String, Object?>{
                'cid': 'a1',
                'name': 'Album One',
                'coverUrl': 'https://cover.test/a1.jpg',
                'artistes': <Object?>['歌手甲'],
              },
            ],
          });
        case '/api/song':
          return _json(<String, Object?>{
            'code': 200,
            'value': <String, Object?>{
              'cid': uri.queryParameters['cid'],
              'name': 'Song',
              'albumCid': 'a1',
              'sourceUrl': 'https://file.test/song.flac',
              'lyricUrl': '',
              'artists': <Object?>['歌手甲'],
            },
          });
        default:
          return _json(<String, Object?>{'code': 0, 'data': const <Object?>[]});
      }
    },
  );
}

List<String> _ids(int count) => <String>[for (int i = 1; i <= count; i++) 's$i'];

/// 只为签名/来源列服务的目录替身（真实字段全给，避免测试构造半真对象）。
BasicDirectory _directory(
  String id, {
  BasicDirectory? parent,
  int parentLane = 2,
  int index = 0,
  int anchor = 24,
  List<SirenSong> songs = const <SirenSong>[],
}) {
  return BasicDirectory(
    provider: 'siren',
    kind: 'playlist',
    id: id,
    key: 'siren:playlist:$id',
    title: 'dir-$id',
    artist: '',
    cover: '',
    description: '',
    trackCount: songs.length,
    songs: songs,
    ids: <String>[for (final SirenSong song in songs) song.id],
    cursor: songs.length,
    index: index,
    anchor: anchor,
    parent: parent,
    parentLane: parentLane,
  );
}

const BasicListItem _itemA =
    BasicListItem(title: 'a', kind: 'song', index: 0, id: 'a');
const BasicListItem _itemB =
    BasicListItem(title: 'b', kind: 'song', index: 1, id: 'b');
const BasicListItem _itemC =
    BasicListItem(title: 'c', kind: 'song', index: 2, id: 'c');

List<List<BasicListItem>> _lanes(List<BasicListItem> lane) =>
    <List<BasicListItem>>[lane, lane, lane, lane, lane];

/// 目录里的状态：来源列只由目录链顶的 parentLane 决定，selectedLane 是物理折列。
BasicViewState _directoryState({
  required BasicDirectory directory,
  List<List<BasicListItem>>? lanes,
  int selectedLane = 3,
  int intentEpoch = 0,
}) {
  return BasicViewState(
    phase: BasicPhase.library,
    songs: directory.songs,
    directory: directory,
    selectedLane: selectedLane,
    intentEpoch: intentEpoch,
    laneItems: lanes ??
        _lanes(const <BasicListItem>[_itemA, _itemB, _itemC]),
  );
}

BasicViewState _rootState({
  int selectedLane = 3,
  List<List<BasicListItem>>? lanes,
  String query = '',
}) {
  return BasicViewState(
    phase: BasicPhase.library,
    selectedLane: selectedLane,
    query: query,
    laneItems: lanes ??
        _lanes(const <BasicListItem>[_itemA, _itemB, _itemC]),
  );
}

void main() {
  group('签名判据：目录物理折列不再是上下文身份', () {
    test('同目录 index 7→8（物理列 3→4）纯签名与缓存签名都不换代', () {
      final BasicDirectory directory = _directory('siren-all');
      final List<List<BasicListItem>> lanes =
          _lanes(const <BasicListItem>[_itemA, _itemB, _itemC]);
      // 同一份目录、同一有序集合、同一来源列（parentLane=2）；只有物理折列与 index 变。
      final BasicViewState at7 = _directoryState(
        directory: directory.copyWith(index: 7),
        lanes: lanes,
        selectedLane: 3,
      );
      final BasicViewState at8 = _directoryState(
        directory: directory.copyWith(index: 8),
        lanes: lanes,
        selectedLane: 4,
      );
      expect(directory.laneAt(7), 3, reason: '(7+24)%40=31 → 31~/8=3');
      expect(directory.laneAt(8), 4, reason: '(8+24)%40=32 → 32~/8=4');
      expect(qtSceneSourceLane(at7), 2);
      expect(qtSceneSourceLane(at8), 2);
      expect(
        qtSceneIdentitySignature(at8),
        qtSceneIdentitySignature(at7),
        reason: '同目录/同顺序/同来源列的普通滚动跨物理列仍是同一位产出者',
      );

      // 缓存签名必须与纯函数完全一致，且跨这两份状态复用同一批 list 实例后不换代。
      final QtSceneIdentityTracker tracker = QtSceneIdentityTracker();
      expect(tracker.signature(at7), qtSceneIdentitySignature(at7));
      expect(tracker.signature(at8), qtSceneIdentitySignature(at8));
      expect(tracker.signature(at8), tracker.signature(at7));
    });

    test('反向 8→7（物理列 4→3）同样不换代：双向跨边界都不是换目录', () {
      final BasicDirectory directory = _directory('siren-all');
      final BasicViewState forward = _directoryState(
        directory: directory.copyWith(index: 8),
        selectedLane: 4,
      );
      final BasicViewState backward = _directoryState(
        directory: directory.copyWith(index: 7),
        selectedLane: 3,
      );
      expect(
        qtSceneIdentitySignature(backward),
        qtSceneIdentitySignature(forward),
      );
    });

    test('跨 40 条窗口（index 39→40、page 0→40）不换代', () {
      final BasicDirectory directory = _directory('siren-all');
      final BasicDirectory at39 = directory.copyWith(index: 39);
      final BasicDirectory at40 = directory.copyWith(index: 40);
      expect(at39.page, 0);
      expect(at40.page, 40, reason: 'page = index ~/ 40 * 40');
      expect(
        qtSceneIdentitySignature(
            _directoryState(directory: at40, selectedLane: 3)),
        qtSceneIdentitySignature(
            _directoryState(directory: at39, selectedLane: 2)),
        reason: '40 条窗口边界只是同一份目录的连续滚动，不是换集合',
      );
    });

    test('列表实例重建但内容相同 → 身份相同（缓存按内容而不是实例决定同一上下文）', () {
      final BasicDirectory directory = _directory('siren-all');
      final BasicViewState first = _directoryState(
        directory: directory.copyWith(index: 8),
        lanes: <List<BasicListItem>>[
          <BasicListItem>[_itemA, _itemB, _itemC],
          <BasicListItem>[_itemA, _itemB, _itemC],
          <BasicListItem>[_itemA, _itemB, _itemC],
          <BasicListItem>[_itemA, _itemB, _itemC],
          <BasicListItem>[_itemA, _itemB, _itemC],
        ],
        selectedLane: 4,
      );
      final BasicViewState rebuilt = _directoryState(
        directory: directory.copyWith(index: 7),
        lanes: <List<BasicListItem>>[
          <BasicListItem>[_itemA, _itemB, _itemC],
          <BasicListItem>[_itemA, _itemB, _itemC],
          <BasicListItem>[_itemA, _itemB, _itemC],
          <BasicListItem>[_itemA, _itemB, _itemC],
          <BasicListItem>[_itemA, _itemB, _itemC],
        ],
        selectedLane: 3,
      );
      expect(
        identical(first.laneItems.first, rebuilt.laneItems.first),
        isFalse,
      );
      expect(
        qtSceneIdentitySignature(rebuilt),
        qtSceneIdentitySignature(first),
      );
    });

    test('根页换列仍然是换代：没有目录时来源列就是 selectedLane', () {
      final List<List<BasicListItem>> lanes =
          _lanes(const <BasicListItem>[_itemA, _itemB, _itemC]);
      final BasicViewState lane3 = _rootState(lanes: lanes, selectedLane: 3);
      final BasicViewState lane4 = _rootState(lanes: lanes, selectedLane: 4);
      expect(qtSceneSourceLane(lane3), 3);
      expect(qtSceneSourceLane(lane4), 4);
      expect(
        qtSceneIdentitySignature(lane4),
        isNot(qtSceneIdentitySignature(lane3)),
        reason: '根列←/→换的是资料库所属列，必须换代拒旧事件',
      );
    });

    test('来源列取目录链顶的 parentLane：子目录不因父级内层折列变化而换代', () {
      final BasicDirectory top = _directory('siren-all', parentLane: 2);
      final BasicDirectory child =
          _directory('child', parent: top, parentLane: 4, index: 8);
      // 子目录自己的 parentLane 是父目录里的折列（4），根所属列仍然是链顶的 2。
      expect(qtSceneSourceLane(_directoryState(directory: child)), 2);
      expect(
        qtSceneIdentitySignature(
            _directoryState(directory: child, selectedLane: 4)),
        qtSceneIdentitySignature(
            _directoryState(directory: child, selectedLane: 3)),
      );
      // 链顶所属列真的变了（从别的根列打开同一个目录）→ 必须换代。
      final BasicDirectory otherRoot =
          _directory('siren-all', parentLane: 3);
      expect(
        qtSceneIdentitySignature(_directoryState(directory: otherRoot)),
        isNot(qtSceneIdentitySignature(_directoryState(directory: top))),
        reason: '根资料库所属列是上下文身份的一部分',
      );
    });

    test('显式意图代次进签名：只有它变化也必须换代（旧手势期间的显式意图）', () {
      final BasicDirectory directory = _directory('siren-all');
      expect(
        qtSceneIdentitySignature(
            _directoryState(directory: directory, intentEpoch: 1)),
        isNot(qtSceneIdentitySignature(
            _directoryState(directory: directory, intentEpoch: 0))),
        reason: 'Qt 把同上下文里的 index 变化当回声；显式意图必须换代才会退休旧手势',
      );
    });

    test('真换目录 / 同长度中段换序 / 搜索词变化仍然换代', () {
      final BasicDirectory first = _directory('dir-1');
      final BasicDirectory second = _directory('dir-2');
      expect(
        qtSceneIdentitySignature(_directoryState(directory: second)),
        isNot(qtSceneIdentitySignature(_directoryState(directory: first))),
      );

      final List<List<BasicListItem>> before =
          _lanes(const <BasicListItem>[_itemA, _itemB, _itemC]);
      final List<List<BasicListItem>> after =
          _lanes(const <BasicListItem>[_itemA, _itemC, _itemB]);
      expect(
        qtSceneIdentitySignature(
            _directoryState(directory: first, lanes: after)),
        isNot(qtSceneIdentitySignature(
            _directoryState(directory: first, lanes: before))),
        reason: '条数/首末都没变的中段对调也必须换代（全量有序散列）',
      );

      expect(
        qtSceneIdentitySignature(_rootState(query: '塞壬')),
        isNot(qtSceneIdentitySignature(_rootState())),
      );
    });
  });

  group('生产 controller：同目录跨物理列/40 窗口保持同一产出者', () {
    test('普通拖动跨 8 行边界与 40 窗口都不换代：小数位置/惯性回执保留', () async {
      final _RecordingAudio audio = _RecordingAudio();
      final BasicController controller = BasicController(
        audio: audio,
        repository: _repository(_ids(48)),
      );
      addTearDown(controller.dispose);
      await controller.boot();
      expect(controller.state.selectedLane, 3, reason: '默认落在全部歌曲列');

      // 先换到「我的歌单」列再打开全部歌曲：anchor=(2+1)%5*8+rowMemory[3]=24。
      await controller.navigateColumn(-1);
      expect(controller.state.selectedLane, 2);
      await controller.openAllSirenSongs();
      final BasicDirectory? opened = controller.state.directory;
      expect(opened, isNotNull);
      expect(opened!.anchor, 24, reason: 'destination=(2+1)%5=3 → anchor=24');
      expect(opened.parentLane, 2, reason: '目录记下打开前的根所属列');
      expect(opened.index, 0);
      expect(qtSceneSourceLane(controller.state), 2);
      final String baseline = qtSceneIdentitySignature(controller.state);
      final int epoch = controller.state.intentEpoch;
      final int queueLength = controller.state.queue.length;

      // 老手势开始：同一位产出者连续收位置（拖动/惯性每帧都走 applyNativeArchiveScroll）。
      controller.applyNativeArchiveScroll(0, started: true);
      expect(controller.nativeScrollActive, isTrue);
      controller.applyNativeArchiveScroll(7.4);
      expect(controller.state.directory!.index, 7);
      expect(controller.state.selectedLane, 3,
          reason: 'index 7 → (7+24)%40=31 → 物理列 3');
      expect(controller.state.listPosition, closeTo(7.4, 1e-9),
          reason: '拖动中途保留小数窗口，不吸附');
      expect(
        qtSceneIdentitySignature(controller.state),
        baseline,
        reason: '同目录/同顺序/同来源列：跨物理列不换代，Qt 不得判 Replacement',
      );

      // 同一手势继续跨 8 行边界：3→4，签名仍不变。
      controller.applyNativeArchiveScroll(7.6);
      expect(controller.state.directory!.index, 8);
      expect(controller.state.selectedLane, 4,
          reason: 'index 8 → (8+24)%40=32 → 物理列 4');
      expect(controller.state.listPosition, closeTo(7.6, 1e-9));
      expect(qtSceneIdentitySignature(controller.state), baseline);

      // 反向回到 7：同一个手势里双向跨边界都不换代。
      controller.applyNativeArchiveScroll(7.2);
      expect(controller.state.directory!.index, 7);
      expect(controller.state.selectedLane, 3);
      expect(qtSceneIdentitySignature(controller.state), baseline);

      // 跨 40 条窗口：39→40（page 0→40），目录身份没换。
      controller.applyNativeArchiveScroll(39.4);
      expect(controller.state.directory!.index, 39);
      expect(controller.state.directory!.page, 0);
      expect(controller.state.selectedLane, 2,
          reason: 'index 39 → (39+24)%40=23 → 物理列 2');
      expect(qtSceneIdentitySignature(controller.state), baseline);
      controller.applyNativeArchiveScroll(39.6);
      expect(controller.state.directory!.index, 40);
      expect(controller.state.directory!.page, 40, reason: 'page=index~/40*40');
      expect(controller.state.listPosition, closeTo(39.6, 1e-9));
      expect(
        qtSceneIdentitySignature(controller.state),
        baseline,
        reason: '40 条窗口边界不是换目录，仍然同一位产出者',
      );
      expect(controller.state.intentEpoch, epoch,
          reason: '普通滚动永远不碰显式意图代次');

      // 松手落定：只选中不播放、不换队列，代次仍不变。
      controller.applyNativeArchiveScroll(39.6, committed: true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.nativeScrollActive, isFalse);
      expect(controller.state.listPosition, 40.0);
      expect(controller.state.directory!.index, 40);
      expect(controller.state.intentEpoch, epoch);
      expect(controller.state.playing, isFalse);
      expect(controller.state.queue.length, queueLength);
      expect(audio.calls.where((String c) => c.startsWith('play')), isEmpty);
      expect(audio.calls.where((String c) => c.startsWith('prepare')), isEmpty);
    });

    test('旧手势期间的显式 ±8 / 选行：换代 + 收掉旧连续窗口起点，且不回退到回声行', () async {
      final _RecordingAudio audio = _RecordingAudio();
      final BasicController controller = BasicController(
        audio: audio,
        repository: _repository(_ids(48)),
      );
      addTearDown(controller.dispose);
      await controller.boot();
      await controller.navigateColumn(-1);
      await controller.openAllSirenSongs();
      final String baseline = qtSceneIdentitySignature(controller.state);
      expect(controller.state.directory!.anchor, 24);

      // 老手势进行中显式 +8（目录换页）：先从一个连续窗口起点 0 拖到 39.6（第 40 行），
      // 让目录翻到后 8 条，再显式 +8 → (40+8)%48=0，必须权威落地。
      controller.applyNativeArchiveScroll(0, started: true);
      expect(controller.nativeScrollActive, isTrue);
      controller.applyNativeArchiveScroll(39.6);
      expect(controller.state.directory!.index, 40);
      await controller.navigateColumn(1);
      expect(controller.nativeScrollActive, isFalse,
          reason: '显式意图取消旧手势序列，避免 Dart 侧 nativeScrollActive 卡死');
      expect(controller.state.intentEpoch, 1);
      expect(controller.state.directory!.index, 0,
          reason: '(40+8)%48=0：显式 ±8 不能被旧手势的回声 pending 压住');
      expect(controller.state.selection?.id, 's1');
      expect(qtSceneIdentitySignature(controller.state), isNot(baseline),
          reason: '显式意图换代 → Qt planApply 判 Replacement 并退休旧 gesture/ticker');
      // 除代次外前缀没变：同一份目录、同一有序集合、同一来源列。
      expect(
        qtSceneIdentitySignature(controller.state.copyWith(intentEpoch: 0)),
        baseline,
      );

      // 反向 -8：0→40，同样权威落地并换一代。
      controller.applyNativeArchiveScroll(0, started: true);
      await controller.navigateColumn(-1);
      expect(controller.state.intentEpoch, 2);
      expect(controller.nativeScrollActive, isFalse);
      expect(controller.state.directory!.index, 40,
          reason: '(0-8)%48=40');
      expect(controller.state.selection?.id, 's41');
      expect(qtSceneIdentitySignature(controller.state), isNot(baseline));

      // 旧手势期间的点击选行：同样换代并落地到被点的那一行，而不是旧手势行。
      controller.applyNativeArchiveScroll(0, started: true);
      await controller.selectLibraryRow(9);
      expect(controller.state.intentEpoch, 3);
      expect(controller.nativeScrollActive, isFalse);
      expect(controller.state.directory!.index, 9);
      expect(controller.state.selection?.id, 's10');
      expect(controller.state.listPosition, 9.0);

      // 没有手势时的显式选行：只改选中，不换代（选中不是集合身份）。
      final String idle = qtSceneIdentitySignature(controller.state);
      await controller.selectLibraryRow(5);
      expect(controller.state.intentEpoch, 3, reason: '没有旧手势就没有要取消的序列');
      expect(controller.state.directory!.index, 5);
      expect(controller.state.selection?.id, 's6');
      expect(qtSceneIdentitySignature(controller.state), idle);

      // 取消之后普通手势仍然能接着走（不能把 nativeScrollActive 永久钉死）。
      controller.applyNativeArchiveScroll(0, started: true);
      expect(controller.nativeScrollActive, isTrue);
      controller.applyNativeArchiveScroll(1.4);
      expect(controller.state.listPosition, closeTo(6.4, 1e-9));
      expect(controller.state.directory!.index, 6);
      controller.applyNativeArchiveScroll(1.4, committed: true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.listPosition, 6.0);
      expect(controller.state.intentEpoch, 3, reason: '落定不是显式意图');
      expect(controller.state.playing, isFalse);
      expect(audio.calls.where((String c) => c.startsWith('play')), isEmpty);
      expect(audio.calls.where((String c) => c.startsWith('prepare')), isEmpty);
    });

    test('根页/搜索词/真离目录仍然换代；根页显式 ↑/↓ 在手势期间也换代', () async {
      final BasicController controller = BasicController(
        audio: _RecordingAudio(),
        repository: _repository(_ids(10)),
      );
      addTearDown(controller.dispose);
      await controller.boot();
      final String root = qtSceneIdentitySignature(controller.state);
      expect(controller.state.intentEpoch, 0);

      // 根页换列（←）：没有目录时来源列就是 selectedLane，必须换代。
      await controller.navigateColumn(-1);
      expect(controller.state.selectedLane, 2);
      expect(controller.state.intentEpoch, 0, reason: '空闲时换列不产生取消代次');
      expect(qtSceneIdentitySignature(controller.state), isNot(root));
      await controller.navigateColumn(1);
      expect(qtSceneIdentitySignature(controller.state), root);

      // 搜索词变化（同时切到搜索结果列）必须换代。
      await controller.setQuery('Song s3');
      expect(qtSceneIdentitySignature(controller.state), isNot(root));

      // 打开目录再搜索：真离目录（showSource(0)）也必须换代。
      await controller.setQuery('');
      await controller.openAllSirenSongs();
      final String inside = qtSceneIdentitySignature(controller.state);
      expect(controller.state.directory, isNotNull);
      await controller.setQuery('Song s1');
      expect(controller.state.directory, isNull);
      expect(qtSceneIdentitySignature(controller.state), isNot(inside));

      // 根页（搜索列且关键词非空）手势期间的显式 ↑/↓：换代并收掉旧连续窗口起点。
      // 空关键词的搜索列是空列表（basic_models.dart:1051 的 `const <BasicListItem>[]`），
      // applyNativeArchiveScroll 会直接清 origin 返回、stepLibrarySelection 也会在取消前
      // 空集早退，那里根本没有可取消的序列；因此保留上一步的非空 'Song s1'。
      final int epoch = controller.state.intentEpoch;
      controller.applyNativeArchiveScroll(0, started: true);
      await controller.stepLibrarySelection(1);
      expect(controller.state.intentEpoch, epoch + 1);
      expect(controller.nativeScrollActive, isFalse);
    });
  });
}
