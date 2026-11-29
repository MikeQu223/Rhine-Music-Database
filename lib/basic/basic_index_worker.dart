/// 资料库 generation 索引 worker：纯 builder + 有界持久 isolate 池。
///
/// 两层分开：
/// 1. [BasicLibraryIndexSnapshot.build] 是同步纯函数：输入 [BasicLibraryIndexInput]，
///    输出每个资料库列（lane）的不可变 [BasicLaneIndex]。行真值仍是
///    `basicLibraryItems`（`basic_models.dart`），这里只把它算出来并按 `(kind,id)` 建
///    反向索引——标题可以重复，只有身份能定位行。
/// 2. [BasicLibraryIndexPool] 把同一份输入按 lane 扇出到固定 worker 集，按输入顺序
///    合并。代次（generation）是发布闸门：新代次一到，旧代次排队中的 lane job 立刻
///    作废，旧 aggregate build 以 `null` 结束；活跃的旧 job 允许跑完但不能合并或发布。
///
/// 本文件只 import `dart:*` 与 `basic_models.dart`（纯 Dart，不含 Flutter UI、
/// Canvas 或 `dart:ui`），所以 isolate 之间只传字符串/整数/行条目，
/// 不需要跨端口复制画笔或图片。`Isolate.spawn` 只发生在池的构造路径（一个池
/// 一个生命周期），永远不发生在 [BasicLibraryIndexSnapshot.build]、
/// 指针事件处理器或 `BasicViewState` getter 里。
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'basic_models.dart';

/// 每个池允许排队的 lane job 上限（不含正在跑的）。
const int kBasicLibraryIndexMaxQueuedLaneJobs = 32;

/// worker 数硬上限：更宽不会更快，只会多占内存。
const int kBasicLibraryIndexMaxWorkers = 4;

/// 一列资料库的行投影与身份索引（不可变）。
///
/// [items] 顺序就是 `basicLibraryItems` 的投影顺序；[indexByIdentity] 只收录
/// `id` 非空的条目（旧调用点没给 id 时按 index 读源列表，不属于身份索引）。
final class BasicLaneIndex {
  BasicLaneIndex({required List<BasicListItem> items})
      : items = List<BasicListItem>.unmodifiable(items),
        indexByIdentity = Map<(String, String), int>.unmodifiable(
          <(String, String), int>{
            for (int i = 0; i < items.length; i += 1)
              if (items[i].id.isNotEmpty) (items[i].kind, items[i].id): i,
          },
        );

  /// 与 `basicLibraryItems` 逐字段相等的行投影。
  final List<BasicListItem> items;

  /// `(kind, id)` → 行下标。
  final Map<(String, String), int> indexByIdentity;

  /// 按身份查行；找不到返回 -1（不要拿标题当身份）。
  int indexOf(String kind, String id) => indexByIdentity[(kind, id)] ?? -1;
}

/// 一列资料库的 worker 输入快照。
///
/// 它只持有 controller 已发布的源列表引用（不深拷贝大列表）。调用方须保证在
/// 该代次全部 job 结算前不就地改动这些列表——发布新 `BasicViewState` 是替换列表，
/// 不是原地改。
final class BasicLibraryLaneState {
  const BasicLibraryLaneState({
    required this.phase,
    required this.selectedLane,
    required this.query,
    required this.songs,
    required this.albums,
    required this.album,
    required this.directory,
    required this.searchRemote,
    required this.localCollectionsAvailable,
    required this.localPlaylists,
    required this.serverPlaylists,
    required this.serverCollectedPlaylists,
    required this.serverAlbums,
  });

  factory BasicLibraryLaneState.fromViewState(BasicViewState state) =>
      BasicLibraryLaneState(
        phase: state.phase,
        selectedLane: state.selectedLane,
        query: state.query,
        songs: state.songs,
        albums: state.albums,
        album: state.album,
        directory: state.directory,
        searchRemote: state.searchRemote,
        localCollectionsAvailable: state.localCollectionsAvailable,
        localPlaylists: state.localPlaylists,
        serverPlaylists: state.serverPlaylists,
        serverCollectedPlaylists: state.serverCollectedPlaylists,
        serverAlbums: state.serverAlbums,
      );

  final BasicPhase phase;
  final int selectedLane;
  final String query;
  final List<SirenSong> songs;
  final List<SirenAlbum> albums;
  final SirenAlbum? album;
  final BasicDirectory? directory;
  final bool searchRemote;
  final bool localCollectionsAvailable;
  final List<BasicLocalPlaylist> localPlaylists;
  final List<BasicLocalPlaylist> serverPlaylists;
  final List<BasicLocalPlaylist> serverCollectedPlaylists;
  final List<SirenAlbum> serverAlbums;

  /// 还原成 `BasicViewState`，只为复用 [basicLibraryItems] 的投影规则。
  BasicViewState toViewState() => BasicViewState(
        phase: phase,
        selectedLane: selectedLane,
        query: query,
        songs: songs,
        albums: albums,
        album: album,
        directory: directory,
        searchRemote: searchRemote,
        localCollectionsAvailable: localCollectionsAvailable,
        localPlaylists: localPlaylists,
        serverPlaylists: serverPlaylists,
        serverCollectedPlaylists: serverCollectedPlaylists,
        serverAlbums: serverAlbums,
      );
}

/// 一次索引请求的输入（代次 + 按列顺序排列的 lane 快照）。
final class BasicLibraryIndexInput {
  BasicLibraryIndexInput({
    required this.generation,
    required List<BasicLibraryLaneState> lanes,
  }) : lanes = List<BasicLibraryLaneState>.unmodifiable(lanes);

  /// 发布代次：越大越新；旧代次结果一律不发布。
  final int generation;

  /// lane 顺序就是输出顺序。
  final List<BasicLibraryLaneState> lanes;
}

/// 一份可发布的索引结果：代次 + 与输入同序的不可变 lane 索引。
final class BasicLibraryIndexSnapshot {
  BasicLibraryIndexSnapshot({
    required this.generation,
    required List<BasicLaneIndex> lanes,
  }) : lanes = List<BasicLaneIndex>.unmodifiable(lanes);

  final int generation;
  final List<BasicLaneIndex> lanes;

  /// 同步纯 builder：每个 lane 调一次 [basicLibraryItems]。
  factory BasicLibraryIndexSnapshot.build(BasicLibraryIndexInput input) =>
      BasicLibraryIndexSnapshot(
        generation: input.generation,
        lanes: <BasicLaneIndex>[
          for (final BasicLibraryLaneState state in input.lanes)
            BasicLaneIndex(items: basicLibraryItems(state.toViewState())),
        ],
      );
}

/// 一个 lane job 的输入：代次、lane 序号、该 lane 的源快照。
///
/// 生产环境这份对象经 `SendPort` 发给 isolate；测试执行器在进程内直接调用
/// [build]，两者不共享其它可变状态。
final class BasicLaneIndexRequest {
  const BasicLaneIndexRequest({
    required this.generation,
    required this.ordinal,
    required this.state,
  });

  final int generation;
  final int ordinal;
  final BasicLibraryLaneState state;

  /// 本 job 的结果（纯函数，可在主 isolate 或 worker isolate 里跑）。
  BasicLaneIndex build() => BasicLaneIndex(
        items: basicLibraryItems(state.toViewState()),
      );
}

/// 一个 lane job 的执行器；生产是 isolate 往返，测试是进程内闭包。
typedef BasicLaneIndexExecutor = Future<BasicLaneIndex> Function(
  BasicLaneIndexRequest request,
);

/// 真实 `Isolate.spawn` 的替身缝：测试把 spawn 卡在 gate 上，稳定复现
/// 「构造后、spawn/handshake 完成前 close」的启动竞态。
///
/// 生产默认实现就是 `Isolate.spawn(_indexWorkerMain, sendPort, ...)`；
/// 测试实现可以先 `complete(entered)`，等到 gate 放行后才真正 spawn。
typedef IsolateSpawner = Future<Isolate> Function(SendPort sendPort);

/// 有界、代次安全的 lane 索引池。
///
/// 生产构造 [BasicLibraryIndexPool] 会启动固定数量的持久 isolate（一个池一个
/// 生命周期，通常随 controller 构造一次）；[BasicLibraryIndexPool.test] 用注入的
/// executor 在进程内跑，便于精确放行并发与验证取消语义——测试执行器永远不会
/// 经过 `SendPort`。
final class BasicLibraryIndexPool {
  /// 生产池：worker 数默认 `max(1, min(4, Platform.numberOfProcessors - 1))`。
  ///
  /// [spawner] 仅给测试用的启动缝；生产传 `null` 走真实 `Isolate.spawn`。
  BasicLibraryIndexPool({int? maxWorkers, IsolateSpawner? spawner})
      : maxWorkers = maxWorkers ?? defaultMaxWorkers(),
        queueCapacity = kBasicLibraryIndexMaxQueuedLaneJobs,
        testExecutor = null,
        _isolateSpawner = spawner {
    if (this.maxWorkers < 1 || this.maxWorkers > kBasicLibraryIndexMaxWorkers) {
      throw ArgumentError.value(
        this.maxWorkers,
        'maxWorkers',
        'worker 数必须在 1..$kBasicLibraryIndexMaxWorkers 之间',
      );
    }
    _startWorkers();
  }

  /// 测试池：并发由 [maxWorkers] 决定，job 由 [executor] 在进程内执行。
  BasicLibraryIndexPool.test({
    required int maxWorkers,
    required BasicLaneIndexExecutor executor,
  })  : maxWorkers = maxWorkers,
        queueCapacity = kBasicLibraryIndexMaxQueuedLaneJobs,
        testExecutor = executor,
        _isolateSpawner = null {
    if (maxWorkers < 1) {
      throw ArgumentError.value(maxWorkers, 'maxWorkers', '必须 >= 1');
    }
  }

  /// 固定的 worker 上限（构造后不再变化）。
  final int maxWorkers;

  /// 允许排队的 lane job 上限（不含正在跑的）。
  final int queueCapacity;

  /// 测试执行器；非空即测试模式（不启动 isolate）。
  final BasicLaneIndexExecutor? testExecutor;

  /// 测试注入的 spawn 缝；`null` 表示真实 `Isolate.spawn`。
  final IsolateSpawner? _isolateSpawner;

  /// 生产 isolate worker（测试池恒为空）。
  final List<_IsolateWorker> _isolateWorkers = <_IsolateWorker>[];

  /// 当前发布代次。语义严格按 `>=`：
  /// - `>` 当前代次：新代次，作废旧代次排队中的 lane job；
  /// - `==` 当前代次：同代次重跑（例如同一批输入重算），照常接受并发布；
  /// - `<` 当前代次：过期结果，直接以 `null` 结束。
  int _generation = 0;

  bool _closed = false;

  /// 正在执行的 lane job 数。
  int _active = 0;

  /// 已接受的代次（只增不减）。
  int get generation => _generation;

  /// 正在执行的 lane job 数。
  int get activeJobs => _active;

  /// 排队等待的 lane job 数。
  int get queuedJobs => _queue.length;

  /// 默认 worker 数：给 UI isolate 留一个核。
  static int defaultMaxWorkers() =>
      math.max(1, math.min(kBasicLibraryIndexMaxWorkers,
          Platform.numberOfProcessors - 1));

  /// 排队上限常量（测试与调用方共用）。
  static const int maxQueuedLaneJobs = kBasicLibraryIndexMaxQueuedLaneJobs;

  final List<_LaneJob> _queue = <_LaneJob>[];

  /// 代次 => 该代次尚未结算的 aggregate build。
  final Map<int, List<_BuildRecord>> _builds = <int, List<_BuildRecord>>{};

  int _nextWorkerSlot = 0;

  void _startWorkers() {
    for (var i = 0; i < maxWorkers; i += 1) {
      _isolateWorkers.add(_IsolateWorker(spawner: _isolateSpawner));
    }
  }

  /// 扇出 [input] 的 lane 到 worker 集，按输入顺序合并结果。
  ///
  /// 代次闸门：`generation` 大于当前代次时作废旧代次排队中的 job；等于当前代次
  /// 视为同代次重跑，照常接受并发布；小于当前代次是过期输入，直接 `null`。
  ///
  /// 返回 `null` 表示这次 build 被取代、被关闭或超出队列容量；调用方据此丢弃结果，
  /// 不要把它当成「空索引」。
  Future<BasicLibraryIndexSnapshot?> build(BasicLibraryIndexInput input) {
    if (_closed) {
      return Future<BasicLibraryIndexSnapshot?>.value();
    }
    if (input.generation < _generation) {
      return Future<BasicLibraryIndexSnapshot?>.value();
    }
    if (input.lanes.isEmpty) {
      return Future<BasicLibraryIndexSnapshot?>.value(
        BasicLibraryIndexSnapshot(
          generation: input.generation,
          lanes: const <BasicLaneIndex>[],
        ),
      );
    }
    // 新代次先取消旧代次排队中的 lane；活跃旧 job 允许自然结束。
    final bool newer = input.generation > _generation;
    if (newer) {
      _generation = input.generation;
      _cancelQueuedBefore(_generation);
    }
    // 容量检查：本次真正会排队的是「lane 数 - 空闲 worker 位」，与现有排队合计
    // 不得超过 [queueCapacity]。按可用 slot 算而不是把已有 active job 也算进容量，
    // 否则 worker 全忙时会被误判为可接受、把排队推到上限之外。
    final int freeSlots = math.max(0, maxWorkers - _active);
    final int admittedQueued =
        math.max(0, input.lanes.length - freeSlots);
    if (_queue.length + admittedQueued > queueCapacity) {
      return Future<BasicLibraryIndexSnapshot?>.value();
    }
    final _BuildRecord record = _BuildRecord(
      generation: input.generation,
      laneCount: input.lanes.length,
    );
    _builds.putIfAbsent(input.generation, () => <_BuildRecord>[]).add(record);
    for (var ordinal = 0; ordinal < input.lanes.length; ordinal += 1) {
      _queue.add(
        _LaneJob(
          record: record,
          request: BasicLaneIndexRequest(
            generation: input.generation,
            ordinal: ordinal,
            state: input.lanes[ordinal],
          ),
        ),
      );
    }
    _pump();
    return record.future;
  }

  /// 取消所有代次低于 [generation] 的排队 job，并让它们的 build 以 `null` 结束。
  void _cancelQueuedBefore(int generation) {
    final List<_LaneJob> kept = <_LaneJob>[];
    for (final _LaneJob job in _queue) {
      if (job.request.generation < generation) {
        job.record.remaining -= 1;
        _completeIfDone(job.record);
      } else {
        kept.add(job);
      }
    }
    _queue
      ..clear()
      ..addAll(kept);
  }

  /// 在不超出 worker 上限的前提下按 FIFO 派发排队 job。
  void _pump() {
    while (!_closed && _active < maxWorkers && _queue.isNotEmpty) {
      final _LaneJob job = _queue.removeAt(0);
      _active += 1;
      _run(job);
    }
  }

  void _run(_LaneJob job) {
    final BasicLaneIndexExecutor? executor = testExecutor;
    final Future<BasicLaneIndex> work = executor != null
        ? executor(job.request)
        : _runOnIsolate(job.request);
    work.then<void>((BasicLaneIndex lane) {
      _active -= 1;
      job.record.lanes[job.request.ordinal] = lane;
      job.record.remaining -= 1;
      _completeIfDone(job.record);
      _pump();
    }, onError: (Object error, StackTrace stackTrace) {
      _active -= 1;
      // 一个 lane 失败就让整份 build 以 null 收尾：半份索引不可发布。
      _failBuild(job.record);
      _pump();
    });
  }

  Future<BasicLaneIndex> _runOnIsolate(BasicLaneIndexRequest request) async {
    if (_isolateWorkers.isEmpty) {
      // 池已关闭（close 清空了 worker 表）或 worker 从未启动。
      throw StateError('index worker 不可用');
    }
    final _IsolateWorker worker =
        _isolateWorkers[_nextWorkerSlot++ % _isolateWorkers.length];
    return worker.run(request);
  }

  void _completeIfDone(_BuildRecord record) {
    if (record.remaining > 0 || record.settled) {
      return;
    }
    record.settled = true;
    _detach(record);
    final bool publishable = !record.failed &&
        !_closed &&
        record.generation >= _generation &&
        record.lanes.every((BasicLaneIndex? lane) => lane != null);
    if (!publishable) {
      record.complete(null);
      return;
    }
    record.complete(
      BasicLibraryIndexSnapshot(
        generation: record.generation,
        lanes: <BasicLaneIndex>[
          for (final BasicLaneIndex? lane in record.lanes) lane!,
        ],
      ),
    );
  }

  void _failBuild(_BuildRecord record) {
    if (record.settled) {
      return;
    }
    record.settled = true;
    _detach(record);
    record.complete(null);
  }

  void _detach(_BuildRecord record) {
    final List<_BuildRecord>? list = _builds[record.generation];
    if (list == null) {
      return;
    }
    list.remove(record);
    if (list.isEmpty) {
      _builds.remove(record.generation);
    }
  }

  /// 关闭池：拒绝新 build、清空队列、以 `null` 结束所有等待中的 build、
  /// 杀掉 isolate worker。幂等；in-flight 的旧 job 完成后不会再发布。
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _queue.clear();
    final List<List<_BuildRecord>> records =
        <List<_BuildRecord>>[for (final List<_BuildRecord> l in _builds.values) l];
    _builds.clear();
    for (final List<_BuildRecord> list in records) {
      for (final _BuildRecord record in list) {
        record.settled = true;
        record.complete(null);
      }
    }
    final List<_IsolateWorker> workers = List<_IsolateWorker>.of(_isolateWorkers);
    _isolateWorkers.clear();
    for (final _IsolateWorker worker in workers) {
      await worker.close();
    }
  }
}

/// 单次 aggregate build 的记账：lane 槽位 + 剩余计数 + 完成回调。
final class _BuildRecord {
  _BuildRecord({required this.generation, required int laneCount})
      : lanes = List<BasicLaneIndex?>.filled(laneCount, null),
        remaining = laneCount,
        completer = Completer<BasicLibraryIndexSnapshot?>();

  final int generation;

  /// 槽位与 lane 输入同序（乱序完成也按槽位合并）。
  final List<BasicLaneIndex?> lanes;
  final Completer<BasicLibraryIndexSnapshot?> completer;

  int remaining;
  bool settled = false;
  bool failed = false;

  Future<BasicLibraryIndexSnapshot?> get future => completer.future;

  void complete(BasicLibraryIndexSnapshot? snapshot) {
    if (!completer.isCompleted) {
      completer.complete(snapshot);
    }
  }
}

/// 排队中的一个 lane job。
final class _LaneJob {
  const _LaneJob({required this.record, required this.request});

  final _BuildRecord record;
  final BasicLaneIndexRequest request;
}

/// 一个持久 worker isolate：请求走命令 `SendPort`，结果走独立 `ReceivePort`。
///
/// 只传 [BasicLaneIndexRequest]（字符串/整数/纯 Dart 快照）与 [BasicLaneIndex]
/// （字符串/整数/行条目），不传 `HttpClient`、`File`、Flutter 状态或 `ui.Image`。
final class _IsolateWorker {
  _IsolateWorker({required IsolateSpawner? spawner})
      : _isolateSpawner = spawner {
    unawaited(_start());
  }

  /// 启动缝：测试可把它卡在 gate 上复现「spawn 未完成就被 close」。
  final IsolateSpawner? _isolateSpawner;

  /// 启动 Future 的句柄：`close()` 要能等迟到 spawn 收尾后才能返回。
  Future<void>? _startFuture;

  final Completer<void> _ready = Completer<void>();
  final Map<int, Completer<BasicLaneIndex>> _pending =
      <int, Completer<BasicLaneIndex>>{};
  ReceivePort? _results;
  Isolate? _isolate;
  SendPort? _commands;
  int _nextRequestId = 0;
  Object? _spawnError;
  bool _closing = false;

  Future<void> _start() {
    final Future<void> start = _spawn().catchError(
      (Object error, StackTrace stackTrace) {
        _spawnError = error;
        _results?.close();
        _results = null;
        if (!_ready.isCompleted) {
          _ready.completeError(error, stackTrace);
        }
      },
    );
    return _startFuture = start;
  }

  Future<void> _spawn() async {
    final ReceivePort results = ReceivePort('basic-index-results');
    _results = results;
    results.listen((Object? message) {
      if (message is SendPort) {
        // 握手端口只在这一处落袋；close 抢先时不再写 worker 状态。
        if (!_closing && _commands == null) {
          _commands = message;
          if (!_ready.isCompleted) {
            _ready.complete();
          }
        }
        return;
      }
      if (message is _WorkerReply) {
        final Completer<BasicLaneIndex>? pending = _pending.remove(message.id);
        if (pending == null || pending.isCompleted) {
          return;
        }
        final String? error = message.error;
        if (error != null) {
          pending.completeError(StateError(error));
        } else if (message.index != null) {
          pending.complete(message.index);
        } else {
          pending.completeError(StateError('index worker 返回空结果'));
        }
      }
    });
    // 一个池一个生命周期：spawn 只发生在这里，不在 build 的同步路径上。
    final IsolateSpawner? spawner = _isolateSpawner;
    final Isolate isolate = await (spawner != null
        ? spawner(results.sendPort)
        : Isolate.spawn(
            _indexWorkerMain,
            results.sendPort,
            debugName: 'basic-index-worker',
          ));
    // close 可能在 spawn/握手完成前就发生：这里必须自己把迟到 isolate 收掉，
    // 否则 _isolate 永远为 null，close 无从 kill，isolate 泄漏、端口悬空。
    if (_closing) {
      isolate.kill(priority: Isolate.immediate);
      _results?.close();
      _results = null;
      return;
    }
    _isolate = isolate;
    if (_commands != null && !_ready.isCompleted) {
      _ready.complete();
    }
  }

  Future<BasicLaneIndex> run(BasicLaneIndexRequest request) async {
    if (_closing) {
      throw StateError('index worker 已关闭');
    }
    final Object? spawnError = _spawnError;
    if (spawnError != null) {
      throw spawnError;
    }
    await _ready.future;
    // close 会以正常完成结算 _ready（避免无人等待时的未处理错误）；
    // 所以这里醒来后要再看一次关闭标志与命令端口。
    if (_closing) {
      throw StateError('index worker 已关闭');
    }
    final SendPort? commands = _commands;
    if (commands == null) {
      throw StateError('index worker 未就绪');
    }
    final int id = _nextRequestId++;
    final Completer<BasicLaneIndex> completer = Completer<BasicLaneIndex>();
    _pending[id] = completer;
    commands.send(<Object?>[id, request]);
    return completer.future;
  }

  Future<void> close() async {
    if (_closing) {
      return;
    }
    _closing = true;
    // 1) 先结算所有挂起状态：等待中的 lane job 与 `_ready` 的 waiter 都不能挂住。
    for (final Completer<BasicLaneIndex> pending in _pending.values) {
      if (!pending.isCompleted) {
        pending.completeError(StateError('index worker 已关闭'));
      }
    }
    _pending.clear();
    if (!_ready.isCompleted) {
      _ready.complete();
    }
    // 2) 等正在进行的启动收尾：迟到 spawn 会在这里看到 `_closing` 并自行 kill。
    final Future<void>? start = _startFuture;
    if (start != null) {
      try {
        await start;
      } on Object {
        // 启动失败已在 `_start` 里记进 `_spawnError`，关闭路径不必重复抛。
      }
    }
    // 3) 最后收掉端口与 isolate（late-spawn 路径可能已经清空它们）。
    _results?.close();
    _results = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _commands = null;
  }
}

/// worker isolate 的回执（只含请求 id、错误串或结果）。
final class _WorkerReply {
  const _WorkerReply({required this.id, this.index, this.error});

  final int id;
  final BasicLaneIndex? index;
  final String? error;
}

/// worker isolate 入口：收请求、跑 [BasicLaneIndexRequest.build]、只回结果。
void _indexWorkerMain(SendPort results) {
  final ReceivePort commands = ReceivePort('basic-index-commands');
  results.send(commands.sendPort);
  commands.listen((Object? message) {
    if (message is! List<Object?>) {
      return;
    }
    final int id = message[0]! as int;
    final BasicLaneIndexRequest request = message[1]! as BasicLaneIndexRequest;
    try {
      results.send(_WorkerReply(id: id, index: request.build()));
    } on Object catch (error) {
      results.send(_WorkerReply(id: id, error: error.toString()));
    }
  });
}
