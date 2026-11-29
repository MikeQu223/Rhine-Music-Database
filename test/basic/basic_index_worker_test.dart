import 'dart:async';
import 'dart:io';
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
      expect(pool.generation, 62);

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
      // 61 代次的旧 build 已被 62/63 取代，只能以 null 收尾。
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

    test('resolves a build with null when a lane job throws', () async {
      final BasicLibraryIndexPool pool = BasicLibraryIndexPool.test(
        maxWorkers: 2,
        executor: (BasicLaneIndexRequest request) async {
          if (request.ordinal == 1) {
            throw StateError('lane 1 失败');
          }
          return request.build();
        },
      );
      final BasicLibraryIndexSnapshot? snapshot = await pool.build(
        _input(31, <BasicViewState>[_songLane(), _songLane(), _songLane()]),
      );
      expect(snapshot, isNull);
      await pool.close();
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
