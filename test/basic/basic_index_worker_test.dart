import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_index_worker.dart';
import 'package:rhine_music_database/basic/basic_models.dart';

/// 本文件钉住资料库 generation 索引的两层契约：
/// 1. 纯 builder：每个 lane 的行与 `basicLibraryItems` 逐字段相等，按 `(kind,id)`
///    而不是标题定位（同名曲目必须各自落到自己的下标），容器不可变。
/// 2. 有界 worker 池：并发不超过 `maxWorkers`、队列不超过 32、按 lane 原序合并、
///    新代次取消旧排队、过期结果返回 null、`close()` 释放等待中的 build。
SirenSong _song(String id, String title) => SirenSong(
      id: id,
      title: title,
      artist: '塞壬唱片',
      album: '专辑',
      albumId: 'album-1',
      cover: '',
      sourceUrl: 'https://example.invalid/$id.mp3',
      lyricUrl: '',
      durationMs: 180000,
    );

SirenAlbum _album(String id, String name, {List<SirenSong>? songs}) => SirenAlbum(
      id: id,
      name: name,
      artist: '塞壬唱片',
      cover: '',
      songCount: songs?.length ?? 0,
      songs: songs ?? const <SirenSong>[],
    );

BasicLocalPlaylist _playlist(String id, String title, {int trackCount = 2}) =>
    BasicLocalPlaylist(id: id, title: title, trackCount: trackCount);

BasicDirectory _directory(List<SirenSong> songs) => BasicDirectory(
      provider: sirenProvider,
      kind: 'playlist',
      id: 'siren-all',
      key: 'siren:playlist:all',
      title: '全部歌曲',
      artist: '塞壬唱片',
      cover: '',
      description: '塞壬唱片全部歌曲',
      trackCount: songs.length,
      songs: songs,
      ids: <String>[for (final SirenSong song in songs) song.id],
      cursor: songs.length,
      index: 0,
      parent: null,
      parentLane: basicDefaultLane,
    );

/// 曲目列（「全部歌曲」，lane 3）：两行同标题，只有 `(kind,id)` 能分开它们。
BasicViewState _songLane() => BasicViewState(
      phase: BasicPhase.library,
      selectedLane: 3,
      songs: <SirenSong>[_song('s1', 'Same'), _song('s2', 'Same')],
    );

/// 专辑列（「全部专辑」，lane 4）。
BasicViewState _albumLane() => BasicViewState(
      phase: BasicPhase.library,
      selectedLane: 4,
      albums: <SirenAlbum>[
        _album('a1', '第一张'),
        _album('a2', '第二张'),
      ],
    );

/// 歌单列（「我的歌单」，lane 2）：本机集合端口已接上。
BasicViewState _playlistLane() => BasicViewState(
      phase: BasicPhase.library,
      selectedLane: 2,
      localCollectionsAvailable: true,
      localPlaylists: <BasicLocalPlaylist>[
        _playlist('p1', '通勤'),
        _playlist('p2', '睡前'),
      ],
    );

/// 搜索结果列（lane 0）：专辑行在前、曲目行在后，行下标不指回 state.songs。
BasicViewState _queryLane() => BasicViewState(
      phase: BasicPhase.library,
      selectedLane: 0,
      query: 'same',
      songs: <SirenSong>[_song('s1', 'Same')],
      albums: <SirenAlbum>[_album('a1', '命中专辑')],
    );

/// 目录行：打开虚拟目录后列表只放目录曲目。
BasicViewState _directoryLane() => BasicViewState(
      phase: BasicPhase.library,
      selectedLane: 3,
      songs: <SirenSong>[_song('s1', '目录第一首'), _song('s2', '目录第二首')],
      directory: _directory(<SirenSong>[
        _song('s1', '目录第一首'),
        _song('s2', '目录第二首'),
      ]),
    );

/// 专辑详情行：列表是专辑自己的曲目。
BasicViewState _detailLane() => BasicViewState(
      phase: BasicPhase.detail,
      album: _album('a1', '第一张', songs: <SirenSong>[
        _song('d1', '详情第一首'),
        _song('d2', '详情第二首'),
      ]),
    );

Map<String, BasicViewState> _laneFixtures() => <String, BasicViewState>{
      'song': _songLane(),
      'album': _albumLane(),
      'playlist': _playlistLane(),
      'query': _queryLane(),
      'directory': _directoryLane(),
      'detail': _detailLane(),
      'empty': const BasicViewState(phase: BasicPhase.library, selectedLane: 3),
    };

/// 测试比较用的字段 record（kind, id, index, title）：不按标题推位置。
List<(String, String, int, String)> _records(List<BasicListItem> items) =>
    <(String, String, int, String)>[
      for (final BasicListItem item in items)
        (item.kind, item.id, item.index, item.title),
    ];

List<String> _titles(BasicLaneIndex lane) => <String>[
      for (final BasicListItem item in lane.items) item.title,
    ];

BasicLibraryLaneState _laneState(BasicViewState state) =>
    BasicLibraryLaneState.fromViewState(state);

BasicLibraryIndexInput _input(int generation, List<BasicViewState> states) =>
    BasicLibraryIndexInput(
      generation: generation,
      lanes: <BasicLibraryLaneState>[
        for (final BasicViewState state in states) _laneState(state),
      ],
    );

/// 可逐 job 放行的测试执行器：记录并发峰值与请求顺序，结果用纯 builder 产出。
class _GatedExecutor {
  final List<BasicLaneIndexRequest> requests = <BasicLaneIndexRequest>[];
  final List<Completer<void>> _gates = <Completer<void>>[];
  int active = 0;
  int maxActive = 0;
  int completed = 0;

  Future<BasicLaneIndex> call(BasicLaneIndexRequest request) {
    final int index = requests.length;
    requests.add(request);
    _gates.add(Completer<void>());
    active += 1;
    if (active > maxActive) {
      maxActive = active;
    }
    return _gates[index].future.then((_) {
      active -= 1;
      completed += 1;
      return request.build();
    });
  }

  void release(int index) {
    if (!_gates[index].isCompleted) {
      _gates[index].complete();
    }
  }

  void releaseAll() {
    for (final Completer<void> gate in _gates) {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
  }

  /// 放行到 [jobs] 个 job 全部完成；新派发的 job 在后续 microtask 里才出现，
  /// 所以这里一边补放一边等，避免漏掉后到的 gate。
  Future<void> drain({required int jobs}) async {
    int released = 0;
    for (int spin = 0; spin < 20000 && completed < jobs; spin += 1) {
      while (released < _gates.length) {
        release(released);
        released += 1;
      }
      if (completed >= jobs) {
        return;
      }
      await Future<void>.delayed(Duration.zero);
    }
    if (completed < jobs) {
      fail('放行失败：只完成 $completed / $jobs 个 lane job');
    }
  }
}

/// 闸门式 batch 执行器：一个 build 只产生一次调用（= 跨 isolate 一条消息），
/// 测试可以逐 build 精确放行，验证 batch 单位的并发与容量语义。
class _GatedBatchExecutor {
  final List<BasicLaneIndexBatchRequest> requests =
      <BasicLaneIndexBatchRequest>[];
  final List<Completer<void>> _gates = <Completer<void>>[];
  int active = 0;
  int maxActive = 0;
  int completed = 0;

  Future<List<BasicLaneIndex>> call(BasicLaneIndexBatchRequest request) {
    final int index = requests.length;
    requests.add(request);
    _gates.add(Completer<void>());
    active += 1;
    if (active > maxActive) {
      maxActive = active;
    }
    return _gates[index].future.then((_) {
      active -= 1;
      completed += 1;
      return request.build();
    });
  }

  void release(int index) {
    if (!_gates[index].isCompleted) {
      _gates[index].complete();
    }
  }

  void releaseAll() {
    for (final Completer<void> gate in _gates) {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
  }

  /// 放行到 [jobs] 个 batch 全部完成；新派发的 batch 在后续微任务里才出现，
  /// 所以一边补放一边等，避免漏掉后到的 gate。
  Future<void> drain({required int jobs}) async {
    int released = 0;
    for (int spin = 0; spin < 20000 && completed < jobs; spin += 1) {
      while (released < _gates.length) {
        release(released);
        released += 1;
      }
      if (completed >= jobs) {
        return;
      }
      await Future<void>.delayed(Duration.zero);
    }
    if (completed < jobs) {
      fail('放行失败：只完成 $completed / $jobs 个 batch job');
    }
  }
}

/// 迟到的真实 spawn：先用 [entered] 通知测试，再等 [release] 放行后真正
/// `Isolate.spawn`，并用每个 isolate 各自的 `onExit` 探针捕获是否被 kill。
///
/// 用来稳定复现「构造后、spawn/handshake 完成前 close」的启动竞态，不靠
/// sleep 猜时序；支持 `maxWorkers > 1`（每次 spawn 一个探针）。
class _GatedSpawner {
  final Completer<void> entered = Completer<void>();
  final List<Isolate> spawned = <Isolate>[];
  final Completer<void> _gate = Completer<void>();
  final List<ReceivePort> _exitPorts = <ReceivePort>[];
  final Set<int> _exited = <int>{};

  void release() {
    if (!_gate.isCompleted) {
      _gate.complete();
    }
  }

  /// 等 [expected] 个 isolate 都已 spawn 并退出（不给 [expected] 时按当前已
  /// spawn 的数目算）。带期望计数才不会在「spawn 还没回来」时提前通过。
  Future<void> allExited({int? expected}) async {
    while (spawned.length < (expected ?? spawned.length)) {
      await Future<void>.delayed(Duration.zero);
    }
    while (_exited.length < spawned.length) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<Isolate> call(SendPort sendPort) async {
    if (!entered.isCompleted) {
      entered.complete();
    }
    await _gate.future;
    final int probe = _exitPorts.length;
    final ReceivePort exitPort = ReceivePort('basic-index-late-exit-$probe');
    _exitPorts.add(exitPort);
    exitPort.listen((Object? _) => _exited.add(probe));
    final Isolate isolate = await Isolate.spawn(
      _lateIndexWorkerMain,
      sendPort,
      debugName: 'basic-index-worker-late',
      onExit: exitPort.sendPort,
    );
    spawned.add(isolate);
    return isolate;
  }

  /// 收尾：kill 仍存活的 isolate（RED 的旧实现下没人 kill），等对应 onExit
  /// 或超时后再关探针端口，保证失败路径也不遗留 isolate / ReceivePort。
  Future<void> dispose() async {
    for (var i = 0; i < spawned.length; i += 1) {
      if (_exited.contains(i)) {
        continue;
      }
      spawned[i].kill(priority: Isolate.immediate);
    }
    if (spawned.length > _exited.length) {
      try {
        await allExited().timeout(const Duration(seconds: 5));
      } on Object {
        // 超时也不阻塞测试收尾：下面统一关闭端口。
      }
    }
    for (final ReceivePort port in _exitPorts) {
      port.close();
    }
    _exitPorts.clear();
  }
}

/// 迟到的 worker isolate：只完成 handshake（回传命令端口）并静默挂住，
/// 直到 close 路径把它 kill。
void _lateIndexWorkerMain(SendPort results) {
  final ReceivePort commands = ReceivePort('basic-index-late-commands');
  results.send(commands.sendPort);
  commands.listen((Object? _) {});
}

Future<void> _waitUntil(bool Function() condition, {String hint = ''}) async {
  for (int i = 0; i < 200; i += 1) {
    if (condition()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('等待超时：${hint.isEmpty ? '条件未满足' : hint}');
}

/// 用一列几十行的歌单给每个 lane 一个可辨识的标题，便于校验合并顺序。
BasicViewState _tokenLane(int ordinal) => BasicViewState(
      phase: BasicPhase.library,
      selectedLane: 3,
      songs: <SirenSong>[_song('token-$ordinal', 'lane-$ordinal')],
    );

void main() {
  group('BasicLibraryIndexSnapshot（纯 builder）', () {
    test('preserves projection order and indexes by kind and id', () {
      final BasicViewState inputState = BasicViewState(
        phase: BasicPhase.library,
        selectedLane: 3,
        songs: <SirenSong>[_song('s1', 'Same'), _song('s2', 'Same')],
      );
      final BasicLibraryIndexSnapshot snapshot =
          BasicLibraryIndexSnapshot.build(BasicLibraryIndexInput(
        generation: 4,
        lanes: <BasicLibraryLaneState>[
          BasicLibraryLaneState.fromViewState(inputState),
        ],
      ));

      expect(snapshot.generation, 4);
      expect(_records(snapshot.lanes.single.items),
          _records(basicLibraryItems(inputState)));
      expect(snapshot.lanes.single.indexOf('song', 's1'), 0);
      expect(snapshot.lanes.single.indexOf('song', 's2'), 1);
      expect(snapshot.lanes.single.indexOf('song', 'missing'), -1);
    });

    test('matches basicLibraryItems for every lane fixture', () {
      _laneFixtures().forEach((String name, BasicViewState state) {
        final BasicLibraryIndexSnapshot snapshot =
            BasicLibraryIndexSnapshot.build(_input(1, <BasicViewState>[state]));
        expect(snapshot.lanes, hasLength(1), reason: name);
        expect(_records(snapshot.lanes.single.items),
            _records(basicLibraryItems(state)), reason: name);
        for (var position = 0;
            position < snapshot.lanes.single.items.length;
            position += 1) {
          final BasicListItem item = snapshot.lanes.single.items[position];
          if (item.id.isEmpty) {
            continue;
          }
          expect(
            snapshot.lanes.single.indexOf(item.kind, item.id),
            position,
            reason: '$name: ${item.kind}:${item.id}',
          );
        }
      });
    });

    test('keeps lanes in input order', () {
      final List<BasicViewState> lanes = <BasicViewState>[
        _songLane(),
        _albumLane(),
        _playlistLane(),
      ];
      final BasicLibraryIndexSnapshot snapshot =
          BasicLibraryIndexSnapshot.build(_input(2, lanes));
      expect(snapshot.generation, 2);
      expect(snapshot.lanes, hasLength(3));
      for (var lane = 0; lane < lanes.length; lane += 1) {
        expect(_records(snapshot.lanes[lane].items),
            _records(basicLibraryItems(lanes[lane])),
            reason: 'lane $lane');
      }
    });

    test('freezes lane containers and item lists', () {
      final BasicLibraryIndexSnapshot snapshot =
          BasicLibraryIndexSnapshot.build(_input(3, <BasicViewState>[_songLane()]));
      expect(
        () => snapshot.lanes.add(snapshot.lanes.single),
        throwsUnsupportedError,
      );
      expect(
        () => snapshot.lanes.single.items.add(
          const BasicListItem(title: '注入', kind: 'song', index: 0),
        ),
        throwsUnsupportedError,
      );
      expect(
        () => snapshot.lanes.single.indexByIdentity[('song', 's3')] = 9,
        throwsUnsupportedError,
      );
      final List<BasicLibraryLaneState> sourceLanes = <BasicLibraryLaneState>[
        _laneState(_songLane()),
      ];
      final BasicLibraryIndexInput input =
          BasicLibraryIndexInput(generation: 3, lanes: sourceLanes);
      expect(() => input.lanes.add(sourceLanes.single), throwsUnsupportedError);
      expect(() => sourceLanes.clear(), returnsNormally);
    });

    test('lane state round-trips through toViewState', () {
      final BasicViewState state = _directoryLane();
      final BasicLibraryLaneState lane = _laneState(state);
      final BasicViewState copy = lane.toViewState();
      expect(copy.phase, state.phase);
      expect(copy.selectedLane, state.selectedLane);
      expect(copy.directory?.id, state.directory?.id);
      expect(_records(basicLibraryItems(copy)),
          _records(basicLibraryItems(state)));
    });
  });

  group('BasicLibraryIndexPool（有界 worker 池）', () {
    test('bounds concurrency and merges lanes in input order', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final List<BasicViewState> lanes = <BasicViewState>[
        for (var ordinal = 0; ordinal < 5; ordinal += 1) _tokenLane(ordinal),
      ];
      final Future<BasicLibraryIndexSnapshot?> build =
          pool.build(_input(7, lanes));

      await _waitUntil(() => executor.requests.length >= 2,
          hint: '前两个 lane 应当立即占满两个 worker');
      expect(pool.activeJobs, 2);
      expect(pool.queuedJobs, 3);
      expect(executor.maxActive, lessThanOrEqualTo(2));

      // 先把第二个 lane 放完，再看调度是否补上下一个（并发始终不超过 2）。
      executor.release(1);
      await _waitUntil(() => executor.requests.length >= 3,
          hint: '释放一个 worker 后应当调度排队的 lane');
      expect(executor.maxActive, lessThanOrEqualTo(2));

      // 乱序放行：先放最后一个，再放剩下的，合并仍须按输入顺序。
      await executor.drain(jobs: 5);
      final BasicLibraryIndexSnapshot? snapshot = await build;
      expect(snapshot, isNotNull);
      expect(snapshot!.generation, 7);
      expect(snapshot.lanes, hasLength(5));
      expect(_titles(snapshot.lanes[0]), <String>['lane-0']);
      expect(_titles(snapshot.lanes[4]), <String>['lane-4']);
      expect(executor.maxActive, 2);
      expect(executor.requests.length, 5);
      expect(pool.queuedJobs, 0);
      expect(pool.activeJobs, 0);
      await pool.close();
    });

    test('newer generation cancels queued jobs and resolves the older build null',
        () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final List<BasicViewState> lanes = <BasicViewState>[
        for (var ordinal = 0; ordinal < 5; ordinal += 1) _tokenLane(ordinal),
      ];
      final Future<BasicLibraryIndexSnapshot?> oldBuild =
          pool.build(_input(11, lanes));
      await _waitUntil(() => executor.requests.length >= 2,
          hint: '旧代次先占满两个 worker');
      expect(pool.queuedJobs, 3);

      // 新代次先到：旧代次排队中的 3 个 lane 必须取消，活跃的 2 个允许跑完。
      final Future<BasicLibraryIndexSnapshot?> newBuild =
          pool.build(_input(12, lanes));
      expect(pool.queuedJobs, 5, reason: '旧排队被取消后只保留新代次的 5 个 job');

      executor.release(0);
      executor.release(1);
      final BasicLibraryIndexSnapshot? oldSnapshot = await oldBuild;
      expect(oldSnapshot, isNull, reason: '被新代次取代的 build 不得发布');

      final int settledOldJobs = executor.completed;
      await _waitUntil(() => executor.requests.length >= 4,
          hint: '旧活跃 job 结束后应开始跑新代次的 lane');
      await executor.drain(jobs: settledOldJobs + 5);
      final BasicLibraryIndexSnapshot? newSnapshot = await newBuild;
      expect(newSnapshot, isNotNull);
      expect(newSnapshot!.generation, 12);
      expect(newSnapshot.lanes, hasLength(5));
      expect(_titles(newSnapshot.lanes[3]), <String>['lane-3']);
      expect(executor.maxActive, lessThanOrEqualTo(2));
      await pool.close();
    });

    test('cap queue at 32 and resolve an oversized build with null', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      expect(BasicLibraryIndexPool.maxQueuedLaneJobs, 32);

      // 两个 worker 都空闲：空闲 slot 会把前 2 个 lane 直接开跑，只剩 38 个排队，
      // 超出 32 → 整个 build 拒绝，且不能污染队列。
      final List<BasicViewState> tooMany = <BasicViewState>[
        for (var ordinal = 0; ordinal < 40; ordinal += 1) _tokenLane(ordinal),
      ];
      final BasicLibraryIndexSnapshot? refused =
          await pool.build(_input(21, tooMany));
      expect(refused, isNull, reason: '38 个实际排队超出 32 的容量');
      expect(pool.queuedJobs, 0);
      expect(executor.requests, isEmpty);

      // 恰好装满：2 个在跑 + 32 个排队 = 34 个 lane，队列不越界且能完成。
      final List<BasicViewState> full = <BasicViewState>[
        for (var ordinal = 0; ordinal < 34; ordinal += 1) _tokenLane(ordinal),
      ];
      final Future<BasicLibraryIndexSnapshot?> build =
          pool.build(_input(22, full));
      await _waitUntil(() => executor.requests.length >= 2,
          hint: '两个 worker 先跑起来');
      expect(pool.queuedJobs, BasicLibraryIndexPool.maxQueuedLaneJobs);
      expect(executor.maxActive, lessThanOrEqualTo(2));
      await executor.drain(jobs: 34);
      final BasicLibraryIndexSnapshot? snapshot = await build;
      expect(snapshot, isNotNull);
      expect(snapshot!.lanes, hasLength(34));
      expect(_titles(snapshot.lanes[33]), <String>['lane-33']);
      await pool.close();
    });

    test('rejects oversized build while every worker is busy', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 4,
        executor: executor.call,
      );
      expect(BasicLibraryIndexPool.maxQueuedLaneJobs, 32);
      // 先用一个 4 lane 请求占满全部 worker（0 排队），gate 不放行。
      final Future<BasicLibraryIndexSnapshot?> busy =
          pool.build(_input(61, <BasicViewState>[
        for (var ordinal = 0; ordinal < 4; ordinal += 1) _tokenLane(ordinal),
      ]));
      await _waitUntil(() => executor.requests.length == 4,
          hint: '4 个 worker 全部占满');
      expect(pool.activeJobs, 4);
      expect(pool.queuedJobs, 0);

      // worker 全忙时没有空闲 slot：36 lane 会全部排队，32 容量放不下 → 拒绝。
      final BasicLibraryIndexSnapshot? refused = await pool.build(_input(62,
          <BasicViewState>[
        for (var ordinal = 0; ordinal < 36; ordinal += 1) _tokenLane(ordinal),
      ]));
      expect(refused, isNull, reason: '全忙时 36 lane 全排队，超出 32');
      expect(pool.queuedJobs, 0, reason: '被拒绝的 build 不得留下排队 job');
      // 被容量拒绝的请求不得推进代次，也不得让 61 代次的合法在途 build 失效。
      expect(pool.generation, 61, reason: '拒绝不得推进代次');
      expect(pool.activeJobs, 4, reason: '拒绝不得取消在途 job');

      // 同一边界下 32 lane 恰好排满队列，应被接受并最终完成。
      final Future<BasicLibraryIndexSnapshot?> exact = pool.build(_input(63,
          <BasicViewState>[
        for (var ordinal = 0; ordinal < 32; ordinal += 1) _tokenLane(ordinal),
      ]));
      expect(pool.queuedJobs, BasicLibraryIndexPool.maxQueuedLaneJobs,
          reason: '全忙时 32 lane 正好排满且不越界');
      await executor.drain(jobs: 4 + 32);
      final BasicLibraryIndexSnapshot? both = await exact;
      expect(both, isNotNull);
      expect(both!.generation, 63);
      expect(both.lanes, hasLength(32));
      expect(_titles(both.lanes[31]), <String>['lane-31']);
      // 61 代次的旧 build 只被 63 取代（62 从未被接受），只能以 null 收尾。
      expect(await busy, isNull);
      await pool.close();
    });

    test('accepts 34 lanes when 2 workers stay busy', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final List<BasicViewState> lanes = <BasicViewState>[
        for (var ordinal = 0; ordinal < 34; ordinal += 1) _tokenLane(ordinal),
      ];
      final Future<BasicLibraryIndexSnapshot?> build =
          pool.build(_input(71, lanes));
      await _waitUntil(() => executor.requests.length == 2,
          hint: '2 个 worker 跑起来');
      expect(pool.activeJobs, 2);
      expect(pool.queuedJobs, BasicLibraryIndexPool.maxQueuedLaneJobs,
          reason: '34 - 2 空闲 slot = 32，正好排满');
      await executor.drain(jobs: 34);
      final BasicLibraryIndexSnapshot? snapshot = await build;
      expect(snapshot, isNotNull);
      expect(snapshot!.lanes, hasLength(34));
      await pool.close();
    });

    test('propagates a build error when a lane job throws', () async {
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: (BasicLaneIndexRequest request) async {
          if (request.ordinal == 1) {
            throw StateError('lane 1 失败');
          }
          return request.build();
        },
      );
      // 真实 executor 抛错必须与「容量拒绝/被取代/关闭」的 `null` 区分开：
      // 前者以 Future error 传播（调用方要记 failed，不再逐帧重试），后者仍是 null。
      await expectLater(
        pool.build(
          _input(31, <BasicViewState>[_songLane(), _songLane(), _songLane()]),
        ),
        throwsA(isA<StateError>()),
      );
      await pool.close();
    });

    test('`close()` still resolves an in-flight build with null, not error', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final Future<BasicLibraryIndexSnapshot?> build =
          pool.build(_input(32, <BasicViewState>[_tokenLane(0), _tokenLane(1)]));
      await _waitUntil(() => executor.requests.isNotEmpty, hint: 'lane 先开跑');
      await pool.close();
      // 关闭不是失败：只能以 null 收尾，不能被标成 executor 错误。
      expect(await build, isNull);
    });

    test('older generation submitted later is superseded', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final Future<BasicLibraryIndexSnapshot?> newer =
          pool.build(_input(41, <BasicViewState>[_tokenLane(0)]));
      await _waitUntil(() => executor.requests.length == 1,
          hint: '新代次 lane 先开跑');
      final BasicLibraryIndexSnapshot? older =
          await pool.build(_input(40, <BasicViewState>[_tokenLane(1)]));
      expect(older, isNull, reason: '低代次不能回退覆盖当前代次');
      executor.releaseAll();
      final BasicLibraryIndexSnapshot? done = await newer;
      expect(done, isNotNull);
      expect(done!.generation, 41);
      await pool.close();
    });

    test('equal generation submitted later is accepted and published', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final Future<BasicLibraryIndexSnapshot?> first =
          pool.build(_input(41, <BasicViewState>[_tokenLane(0)]));
      await _waitUntil(() => executor.requests.length == 1,
          hint: '首个 41 代次 lane 开跑');
      // 同代次重跑既不是过期结果，也不是更新代次：必须照常接受并发布。
      final Future<BasicLibraryIndexSnapshot?> same =
          pool.build(_input(41, <BasicViewState>[_tokenLane(1), _tokenLane(2)]));
      expect(pool.generation, 41, reason: '同代次不回退也不前进');
      await executor.drain(jobs: 3);
      final BasicLibraryIndexSnapshot? firstSnapshot = await first;
      final BasicLibraryIndexSnapshot? sameSnapshot = await same;
      expect(firstSnapshot, isNotNull);
      expect(firstSnapshot!.generation, 41);
      expect(firstSnapshot.lanes, hasLength(1));
      expect(sameSnapshot, isNotNull, reason: '同代次不算过期，可照常发布');
      expect(sameSnapshot!.generation, 41);
      expect(sameSnapshot.lanes, hasLength(2));
      expect(_titles(sameSnapshot.lanes[0]), <String>['lane-1']);
      expect(_titles(sameSnapshot.lanes[1]), <String>['lane-2']);
      await pool.close();
    });

    test('capacity refusal keeps the live generation and its build', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final List<BasicViewState> live = <BasicViewState>[
        for (var ordinal = 0; ordinal < 5; ordinal += 1) _tokenLane(ordinal),
      ];
      final Future<BasicLibraryIndexSnapshot?> liveBuild =
          pool.build(_input(100, live));
      await _waitUntil(() => executor.requests.length == 2,
          hint: '当前合法代次占满两个 worker');
      expect(pool.generation, 100);
      expect(pool.queuedJobs, 3);

      // 容量拒绝（38 个排队 lane > 32）不能让当前合法代次失效：
      // 不得推进 _generation，也不得取消在途 build 的排队 lane。
      final BasicLibraryIndexSnapshot? refused = await pool.build(_input(101,
          <BasicViewState>[
        for (var ordinal = 0; ordinal < 40; ordinal += 1) _tokenLane(ordinal),
      ]));
      expect(refused, isNull, reason: '38 个排队 lane 超出 32');
      expect(pool.generation, 100, reason: '被拒绝的请求不得推进代次');
      expect(pool.queuedJobs, 3, reason: '被拒绝的请求不得取消合法在途 build');
      expect(pool.activeJobs, 2);

      await executor.drain(jobs: 5);
      final BasicLibraryIndexSnapshot? snapshot = await liveBuild;
      expect(snapshot, isNotNull, reason: '被拒绝的新代次不得让当前合法 build 失效');
      expect(snapshot!.generation, 100);
      expect(snapshot.lanes, hasLength(5));
      expect(_titles(snapshot.lanes[4]), <String>['lane-4']);
      await pool.close();
    });

    test('empty lanes obey monotonic generation and never publish late', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final Future<BasicLibraryIndexSnapshot?> liveBuild = pool.build(
        _input(120, <BasicViewState>[
          for (var ordinal = 0; ordinal < 3; ordinal += 1) _tokenLane(ordinal),
        ]),
      );
      await _waitUntil(() => executor.requests.length == 2,
          hint: '旧代次 lane 先开跑');

      // 旧代次空 lanes：代次闸门必须先于空 lanes 快路径生效。
      final BasicLibraryIndexSnapshot? staleEmpty =
          await pool.build(_input(119, const <BasicViewState>[]));
      expect(staleEmpty, isNull, reason: '旧代次的空 lanes 不得发布');
      expect(pool.generation, 120);

      // 新代次空 lanes：立即发布同代次空索引，并推进代次（旧在途结果作废）。
      final BasicLibraryIndexSnapshot? freshEmpty =
          await pool.build(_input(121, const <BasicViewState>[]));
      expect(freshEmpty, isNotNull);
      expect(freshEmpty!.generation, 121);
      expect(freshEmpty.lanes, isEmpty);
      expect(pool.generation, 121, reason: '新代次空 lanes 必须推进代次');

      executor.releaseAll();
      final BasicLibraryIndexSnapshot? staleLive = await liveBuild;
      expect(staleLive, isNull, reason: '旧代次结果不得在后发的新空代次之后覆盖');
      await pool.close();
    });

    test('production build crosses the isolate boundary as one lane batch',
        () async {
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool();
      final List<BasicViewState> lanes = <BasicViewState>[
        _songLane(),
        _albumLane(),
        _playlistLane(),
        _queryLane(),
        _directoryLane(),
      ];
      try {
        expect(pool.isolateMessages, 0);
        final BasicLibraryIndexSnapshot? snapshot =
            await pool.build(_input(131, lanes));
        expect(snapshot, isNotNull);
        expect(
          pool.isolateMessages,
          1,
          reason: '5 个 lane 必须合并成一条窄化 batch 消息，而不是每 lane 各发一条',
        );
        expect(snapshot!.lanes, hasLength(lanes.length));
        for (var lane = 0; lane < lanes.length; lane += 1) {
          expect(_records(snapshot.lanes[lane].items),
              _records(basicLibraryItems(lanes[lane])),
              reason: 'batch lane $lane 必须与 basicLibraryItems 逐行等价');
        }
      } finally {
        await pool.close();
      }
      expect(pool.activeJobs, 0);
      expect(pool.queuedJobs, 0);
    });

    test('batch pool sends one job per build and bounds batch concurrency',
        () async {
      final _GatedBatchExecutor executor = _GatedBatchExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.testBatch(
        maxWorkers: 2,
        executor: executor.call,
      );
      expect(BasicLibraryIndexPool.maxQueuedBatches, 32);
      final List<BasicViewState> lanes = <BasicViewState>[
        _songLane(),
        _albumLane(),
        _playlistLane(),
        _queryLane(),
        _directoryLane(),
      ];

      // 三个 build：一个 build = 一个 batch job = 一条消息，而不是五条。
      final Future<BasicLibraryIndexSnapshot?> first = pool.build(_input(71, lanes));
      final Future<BasicLibraryIndexSnapshot?> second =
          pool.build(_input(72, lanes));
      final Future<BasicLibraryIndexSnapshot?> third =
          pool.build(_input(73, lanes));
      await _waitUntil(() => executor.requests.length == 2,
          hint: '两个 batch 先占满两个 worker');
      expect(pool.activeJobs, 2);
      expect(pool.queuedJobs, 1);
      expect(executor.maxActive, lessThanOrEqualTo(2));
      expect(
        executor.requests.every(
            (BasicLaneIndexBatchRequest request) => request.lanes.length == 5),
        isTrue,
        reason: '每一条消息都必须携带整份 5 lane 快照',
      );

      executor.releaseAll();
      await _waitUntil(() => executor.requests.length == 3,
          hint: '释放一个 worker 后调度排队的 batch');
      executor.releaseAll();
      final BasicLibraryIndexSnapshot? firstSnapshot = await first;
      final BasicLibraryIndexSnapshot? secondSnapshot = await second;
      final BasicLibraryIndexSnapshot? thirdSnapshot = await third;
      // 71、72 都被 73 取代，只有最后一个代次可以发布。
      expect(firstSnapshot, isNull);
      expect(secondSnapshot, isNull);
      expect(thirdSnapshot, isNotNull);
      expect(thirdSnapshot!.generation, 73);
      expect(thirdSnapshot.lanes, hasLength(5));
      for (var lane = 0; lane < lanes.length; lane += 1) {
        expect(_records(thirdSnapshot.lanes[lane].items),
            _records(basicLibraryItems(lanes[lane])),
            reason: 'batch lane $lane');
      }
      expect(executor.requests.length, 3, reason: '3 个 build = 3 条消息');
      expect(pool.activeJobs, 0);
      expect(pool.queuedJobs, 0);
      await pool.close();
    });

    test('batch capacity counts batches, not lanes, and refuses with no effect',
        () async {
      final _GatedBatchExecutor executor = _GatedBatchExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.testBatch(
        maxWorkers: 1,
        executor: executor.call,
      );
      final List<BasicViewState> lanes = <BasicViewState>[
        _songLane(),
        _albumLane(),
        _playlistLane(),
      ];
      // 同代次重跑（例如同一批源重算）：世代不前进，所以不会互相取代，
      // 一个 worker 在跑 + 32 个排队 = 33 个 batch 恰好填满容量。
      final List<Future<BasicLibraryIndexSnapshot?>> accepted =
          <Future<BasicLibraryIndexSnapshot?>>[
        for (var attempt = 0; attempt < 33; attempt += 1)
          pool.build(_input(81, lanes)),
      ];
      await _waitUntil(() => executor.requests.length == 1,
          hint: '唯一 worker 先跑起第一份 batch');
      expect(pool.activeJobs, 1);
      expect(pool.queuedJobs, BasicLibraryIndexPool.maxQueuedBatches,
          reason: '33 个 build 里 32 个正好排满 batch 队列');

      // 第 33 个排队 batch 越界 → 拒绝；且拒绝必须零副作用。
      final BasicLibraryIndexSnapshot? refused = await pool.build(
        _input(81, <BasicViewState>[
          for (var ordinal = 0; ordinal < 3; ordinal += 1) _tokenLane(ordinal),
        ]),
      );
      expect(refused, isNull, reason: '第 33 个排队 batch 越界');
      expect(pool.generation, 81);
      expect(pool.queuedJobs, BasicLibraryIndexPool.maxQueuedBatches,
          reason: '拒绝不得取消排队中的合法 batch');
      expect(pool.activeJobs, 1, reason: '拒绝不得动在途 batch');

      await executor.drain(jobs: 33);
      final List<BasicLibraryIndexSnapshot?> published = await Future.wait(
        accepted,
      );
      expect(executor.requests.length, 33, reason: '33 个 build = 33 条消息');
      for (var attempt = 0; attempt < published.length; attempt += 1) {
        final BasicLibraryIndexSnapshot? snapshot = published[attempt];
        expect(snapshot, isNotNull, reason: '同代次 build $attempt 必须发布');
        expect(snapshot!.generation, 81);
        expect(snapshot.lanes, hasLength(3));
      }
      expect(pool.activeJobs, 0);
      expect(pool.queuedJobs, 0);
      await pool.close();
    });

    test('batch pool propagates a build error when the whole batch throws',
        () async {
      // 生产池走的就是 batch 单位，所以这里的错误契约必须和 lane 单位一致：
      // executor 抛错 = Future error（调用方记 failed），不是可重试的 null。
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.testBatch(
        maxWorkers: 1,
        executor: (BasicLaneIndexBatchRequest request) async {
          throw StateError('batch 挂了');
        },
      );
      await expectLater(
        pool.build(_input(77, <BasicViewState>[_songLane(), _albumLane()])),
        throwsA(isA<StateError>()),
      );
      expect(pool.activeJobs, 0, reason: '失败后不得继续占 active');
      expect(pool.queuedJobs, 0);
      await pool.close();
    });

    test('batch pool treats a mismatched lane count as an error, not null',
        () async {
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.testBatch(
        maxWorkers: 1,
        // 回执少一条 lane：worker 坏了，不是「没排上」。
        executor: (BasicLaneIndexBatchRequest request) async =>
            <BasicLaneIndex>[
              for (var lane = 0; lane < request.lanes.length - 1; lane += 1)
                request.lanes[lane].build(),
            ],
      );
      await expectLater(
        pool.build(_input(78, <BasicViewState>[_songLane(), _albumLane()])),
        throwsA(isA<StateError>()),
      );
      await pool.close();
    });

    test('close resolves pending builds and is idempotent', () async {
      final _GatedExecutor executor = _GatedExecutor();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: executor.call,
      );
      final Future<BasicLibraryIndexSnapshot?> build =
          pool.build(_input(51, <BasicViewState>[_tokenLane(0), _tokenLane(1)]));
      await _waitUntil(() => executor.requests.length == 2,
          hint: '两个 lane 都已在跑');
      await pool.close();
      final BasicLibraryIndexSnapshot? snapshot = await build;
      expect(snapshot, isNull, reason: '关闭要释放等待中的 build');
      expect(pool.queuedJobs, 0);
      expect(
        await pool.build(_input(52, <BasicViewState>[_tokenLane(2)])),
        isNull,
        reason: '关闭后拒绝新 build',
      );
      // 幂等：第二次 close 直接返回。
      await pool.close();
      executor.releaseAll();
    });

    test('close during gated spawn settles build, waiter and late isolate',
        () async {
      final _GatedSpawner spawner = _GatedSpawner();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool(
        maxWorkers: 1,
        spawner: spawner.call,
      );
      // 构造后安排一个 build：它的 lane job 卡在 worker 的 `_ready` 上，
      // 于是它既是「等待中的 build」，也是「挂起的 waiter」。
      final Future<BasicLibraryIndexSnapshot?> build =
          pool.build(_input(81, <BasicViewState>[_tokenLane(0)]));
      try {
        await spawner.entered.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () => fail('spawn 缝未被调用：worker 没有进入启动路径'),
        );
        expect(spawner.spawned, isEmpty,
            reason: 'gate 未放行，真实 spawn 不应发生');

        // spawn/handshake 尚未完成就 close，紧接着放行迟到 spawn：
        // 先 release 再 await，超时路径才不会遗留未放行的 gate。
        final Future<void> closing = pool.close();
        spawner.release();
        final BasicLibraryIndexSnapshot? snapshot = await build.timeout(
          const Duration(seconds: 5),
          onTimeout: () => fail('build 在 close 后仍挂起'),
        );
        expect(snapshot, isNull, reason: '关闭必须让等待中的 build 结算 null');
        expect(pool.queuedJobs, 0);
        await closing.timeout(
          const Duration(seconds: 5),
          onTimeout: () => fail('close 在迟到 spawn 收尾时挂起'),
        );
        await spawner.allExited(expected: 1).timeout(
          const Duration(seconds: 5),
          onTimeout: () => fail('迟到 spawn 的 isolate 没有被 kill（泄漏）'),
        );
        expect(spawner.spawned, hasLength(1));
        expect(pool.activeJobs, 0,
            reason: '卡在 _ready 上的 waiter 必须在 close 时被结算，不能继续占 active');
        expect(pool.queuedJobs, 0);
        // 幂等：第二次 close 直接返回。
        await pool.close().timeout(const Duration(seconds: 5));
        expect(
          await pool.build(_input(82, <BasicViewState>[_tokenLane(1)])),
          isNull,
          reason: '关闭后拒绝新 build',
        );
      } finally {
        await spawner.dispose();
      }
    });

    test('close before any build while spawn is gated still kills late isolate',
        () async {
      final _GatedSpawner spawner = _GatedSpawner();
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool(
        maxWorkers: 2,
        spawner: spawner.call,
      );
      try {
        await spawner.entered.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () => fail('spawn 缝未被调用'),
        );
        final Future<void> closing = pool.close();
        spawner.release();
        await closing.timeout(
          const Duration(seconds: 5),
          onTimeout: () => fail('close 在迟到 spawn 收尾时挂起'),
        );
        // maxWorkers 2：两个 worker 都在 gate 上，放行后两个 isolate 都必须被 kill。
        await spawner.allExited(expected: 2).timeout(
          const Duration(seconds: 5),
          onTimeout: () => fail('迟到 spawn 的 isolate 没有被 kill（泄漏）'),
        );
        expect(spawner.spawned, hasLength(2), reason: '两个 worker 各 spawn 一次');
        expect(pool.activeJobs, 0);
        expect(pool.queuedJobs, 0);
        await pool.close().timeout(const Duration(seconds: 5));
      } finally {
        await spawner.dispose();
      }
    });

    test('production pool builds lanes through isolates and closes', () async {
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool();
      final int expectedWorkers = math.max(
        1,
        math.min(4, Platform.numberOfProcessors - 1),
      );
      expect(pool.maxWorkers, expectedWorkers);
      try {
        final BasicLibraryIndexSnapshot? snapshot =
            await pool.build(_input(61, <BasicViewState>[
              _songLane(),
              _albumLane(),
              _playlistLane(),
              _queryLane(),
              _directoryLane(),
            ]));
        expect(snapshot, isNotNull);
        expect(snapshot!.generation, 61);
        expect(snapshot.lanes, hasLength(5));
        final List<BasicViewState> lanes = <BasicViewState>[
          _songLane(),
          _albumLane(),
          _playlistLane(),
          _queryLane(),
          _directoryLane(),
        ];
        for (var lane = 0; lane < lanes.length; lane += 1) {
          expect(_records(snapshot.lanes[lane].items),
              _records(basicLibraryItems(lanes[lane])),
              reason: 'isolate lane $lane');
        }
        expect(snapshot.lanes[0].indexOf('song', 's2'), 1);
      } finally {
        await pool.close();
      }
      expect(pool.activeJobs, 0);
      expect(pool.queuedJobs, 0);
    });
  });
}
