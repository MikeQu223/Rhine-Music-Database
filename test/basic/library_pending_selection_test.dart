// 待更新（pending）发布态：几何保留，索引/选中位不发布。
//
// 快照未就绪时（新源在飞/失败）`laneItems` 继续交**上一份完整五列**，3D 场景仍按旧
// 几何画；但这只是「形状兜底」，不是「可信行」。因此：
//  1. 不得为 pending 再构造一份 `BasicLaneIndex(items: pending[selected])`——那是每帧
//     一次整列复制 + 全量 `(kind,id)` 扫描；
//  2. 不得把旧列的选中行发布成 `selectedLaneIndex`（它必须就是 -1）。旧代码在
//     index 为 null 时掉进 legacy 扫描/目录分支，pending 期间会吐出一个看似有效的
//     行号，HUD 只能靠 `laneIndexReady` 兜住，非常容易漏判；
//  3. 就绪快照与无池（同步兼容）路径的 selectedLaneIndex 语义不变。

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_index_worker.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/basic/platform_playback.dart';
import 'package:rhine_music_database/basic/siren_controller.dart';
import 'package:rhine_music_database/basic/siren_repository.dart';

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

/// 可变假曲库：`songs` 换一份列表 = 换源（同长度也算）。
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

/// 闸门式测试池：整份 batch 留在测试手里放行，用来稳定停在「pending」态。
final class _IndexGate {
  _IndexGate() {
    pool = BasicLibraryIndexPool.testBatch(maxWorkers: 16, executor: _execute);
  }

  late final BasicLibraryIndexPool pool;

  final List<int> generations = <int>[];
  final Map<int, Completer<List<BasicLaneIndex>>> _pending =
      <int, Completer<List<BasicLaneIndex>>>{};
  final Map<int, BasicLaneIndexBatchRequest> _requests =
      <int, BasicLaneIndexBatchRequest>{};

  int get buildCount => generations.length;

  Future<List<BasicLaneIndex>> _execute(BasicLaneIndexBatchRequest request) {
    if (!generations.contains(request.generation)) {
      generations.add(request.generation);
    }
    _requests[request.generation] = request;
    final Completer<List<BasicLaneIndex>> completer =
        Completer<List<BasicLaneIndex>>();
    _pending[request.generation] = completer;
    return completer.future;
  }

  /// 放行某个代次：结果由请求自己的 batch 现算。
  void release(int generation) {
    final Completer<List<BasicLaneIndex>>? completer = _pending[generation];
    if (completer == null || completer.isCompleted) {
      return;
    }
    completer.complete(_requests[generation]!.build());
  }
}

void main() {
  group('pending 发布态：保留旧列几何，不发布旧选中索引', () {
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

    Future<void> bootReady() async {
      await controller.boot();
      await _settle();
      expect(gate.buildCount, 1);
      gate.release(gate.generations.single);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
    }

    test('同 lane 换新源 pending：旧五列实例原样保留，selectedLaneIndex 为 -1', () async {
      await bootReady();
      // 就绪态先有一个真实 old selected（第 0 行 = s1）。
      expect(controller.state.laneItems[3].map((BasicListItem i) => i.id),
          <String>['s1', 's2']);
      expect(controller.state.selectedLaneIndex, 0);
      final List<BasicListItem> oldLane = controller.state.laneItems[3];

      // 换一份同长度的新源：新 generation 在飞 → pending。
      server.songs = <String>['x1', 'x2'];
      await controller.retry();
      await _settle();
      expect(gate.buildCount, 2, reason: '同长度新源也必须提交新索引');
      final int pendingGeneration = gate.generations.last;

      expect(controller.state.laneIndexReady, isFalse);
      expect(controller.state.currentLaneItems, isEmpty,
          reason: 'pending 的行一律不可信');
      // 几何兜底：五列形状 + 旧列行表原样（同一实例，证明没有复制整列）。
      expect(controller.state.laneItems.length, 5);
      expect(identical(controller.state.laneItems[3], oldLane), isTrue,
          reason: 'pending 只借旧列引用，不得 BasicLaneIndex(items:) 复制一份');
      // 旧选中行不得被发布成有效索引。
      expect(controller.state.selectedLaneIndex, -1,
          reason: 'pending 没有可信索引，必须 -1（不能掉进 legacy 扫描/目录分支）');

      // 播放器 tick / 滚动等重复 publish：状态与几何都不能抖出新选中行，
      // 也不能重新排队。
      for (int i = 1; i <= 4; i += 1) {
        controller.pumpForTest(0.2 * i);
      }
      controller.updateLibraryScroll(4.0);
      await _settle();
      expect(gate.buildCount, 2, reason: 'pending 期间的 tick 不得重提索引');
      expect(controller.state.laneIndexReady, isFalse);
      expect(controller.state.selectedLaneIndex, -1,
          reason: '重复 publish 不得再算出 stale selection');
      expect(identical(controller.state.laneItems[3], oldLane), isTrue);

      // 放行后回到正常语义：新列 + 新索引 + 非 -1 的选中行。
      gate.release(pendingGeneration);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      expect(controller.state.laneItems[3].map((BasicListItem i) => i.id),
          <String>['x1', 'x2']);
      expect(controller.state.selectedLaneIndex, greaterThanOrEqualTo(0));
    });

    test('目录内 pending：selectedLaneIndex 不再是 directory.index 而是 -1', () async {
      await bootReady();
      await controller.openAllSirenSongs();
      await _settle();
      expect(gate.buildCount, 2, reason: '目录是新源（phase/directory 变了）');
      gate.release(gate.generations.last);
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);

      await controller.stepLibrarySelection(1);
      await _settle();
      expect(controller.state.selectedLaneIndex, 1,
          reason: '就绪时目录选中行来自 directory.index');

      // 重新载入曲库（新 generation 在飞）：目录仍指旧 songs → pending。
      await controller.retry();
      await _settle();
      expect(controller.state.laneIndexReady, isFalse);
      expect(controller.state.selectedLaneIndex, -1,
          reason: 'pending 时 directory.index 也只是旧几何，不是可信索引');
    });

    test('首份 generation 未装好时 selectedLaneIndex 也是 -1', () async {
      await controller.boot();
      await _settle();
      expect(gate.buildCount, 1);
      // 冷启动默认选中在快照到位后才会发生；首份 pending 期间没有可信行。
      expect(controller.state.laneIndexReady, isFalse);
      expect(controller.state.selectedLaneIndex, -1);
      expect(controller.state.laneItems.length, 5);
    });
  });

  group('无池（同步兼容）路径语义不变', () {
    late _CatalogServer server;
    late BasicController controller;

    setUp(() {
      server = _CatalogServer(<String>['s1', 's2']);
      controller = BasicController(
        audio: _SilentAudio(),
        repository: server.repository(),
      );
    });

    tearDown(() {
      controller.dispose();
    });

    test('无池就绪：仍按旧扫描发布 selectedLaneIndex', () async {
      await controller.boot();
      await _settle();
      expect(controller.state.laneIndexReady, isTrue);
      expect(controller.state.laneItems[3].map((BasicListItem i) => i.id),
          <String>['s1', 's2']);
      expect(controller.state.selectedLaneIndex, 0,
          reason: '没有池时 0 是旧扫描的真实结果，不能一律压成 -1');
    });
  });
}
