/// 资料库 generation 索引 worker：纯 builder + 有界持久 isolate 池。
///
/// 两层分开：
/// 1. [BasicLibraryIndexSnapshot.build] 是同步纯函数：输入 [BasicLibraryIndexInput]，
///    输出每个资料库列（lane）的不可变 [BasicLaneIndex]。行真值仍是
///    `basicLibraryItems`（`basic_models.dart`），这里只把它算出来并按 `(kind,id)` 建
///    反向索引——标题可以重复，只有身份能定位行。
/// 2. [BasicLibraryIndexPool] 一次 build 只向 isolate 发**一条**窄化 lane batch
///    （[BasicLaneIndexBatchRequest]，只含 [basicLibraryItems] 所需的源快照），
///    按输入顺序合并。代次（generation）是发布闸门：新代次一到，旧代次排队中的
///    job 立刻作废，旧 aggregate build 以 `null` 结束；活跃的旧 job 允许跑完但不能
///    合并或发布。
///
/// 为什么是「一 build 一消息」而不是「一 lane 一消息」：`SendPort` 深拷贝的成本
/// 按**消息**计。五 lane 各发一条会把共享的 20k 曲目表复制五遍（实测 60–96ms
/// 主线程 / +18MB RSS）；同一份 lane 快照合进一条消息只复制一遍（实测
/// 8–10ms / +3MB），因为同一条消息内部共享的子结构只序列化一次。
///
/// 折衷：一条 batch 消息只能落在一个 worker，因此**单个 build 的多个 lane 在
/// worker 内串行**（跨 build 仍有 [kBasicLibraryIndexMaxWorkers] 路并行）。换掉
/// 这一点的唯一办法是恢复 per-lane 消息，也就是把实测的主线程成本退回去；
/// 而 controller 每次源变化只提交一个 build，跨 build 的 4 路并行已足够覆盖
/// 连续换源的场景。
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

/// 每次 build 允许排队等待的 batch 上限（不含正在跑的；一个 build 一条消息）。
/// 与 lane 单位的容量同一个数值，便于两种调度模式共用一套水位断言。
const int kBasicLibraryIndexMaxQueuedBatches = 32;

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

/// 一次 build 的整份窄化 lane batch：跨 isolate 只有这一条消息。
///
/// [lanes] 与输入同序；[build] 在 worker isolate 里逐 lane 调
/// [BasicLaneIndexRequest.build]（也就是逐 lane 的 [basicLibraryItems] 投影）。
final class BasicLaneIndexBatchRequest {
  BasicLaneIndexBatchRequest({
    required this.generation,
    required List<BasicLaneIndexRequest> lanes,
  }) : lanes = List<BasicLaneIndexRequest>.unmodifiable(lanes);

  /// 发布代次（与 pool 的闸门同一个数字）。
  final int generation;

  /// 本批的 lane 输入，顺序即输出顺序。
  final List<BasicLaneIndexRequest> lanes;

  /// 本批各 lane 的结果（与 [lanes] 同序）。
  List<BasicLaneIndex> build() => <BasicLaneIndex>[
        for (final BasicLaneIndexRequest lane in lanes) lane.build(),
      ];
}

/// 一个 batch job 的执行器；生产是一条 isolate 消息，测试是进程内闭包。
typedef BasicLaneIndexBatchExecutor = Future<List<BasicLaneIndex>> Function(
  BasicLaneIndexBatchRequest request,
);

/// 有界、代次安全的 lane 索引池。
///
/// 生产构造 [BasicLibraryIndexPool] 会启动固定数量的持久 isolate（一个池一个
/// 生命周期，通常随 controller 构造一次），并让**一次 build 只发一条窄化 lane
/// batch 消息**（[BasicLaneIndexBatchRequest]）。
///
/// 两种调度单位：
/// - batch 单位（生产池与 [BasicLibraryIndexPool.testBatch]）：一个 build = 一条消息；
///   并发上限仍是 [maxWorkers] 个 batch 在飞，排队上限 [maxQueuedBatches] 个 batch。
/// - lane 单位（[BasicLibraryIndexPool.test] 的注入 seam）：逐 lane job 在进程内跑，
///   用于精确放行并发、验证取消与容量语义。它**永远不过 `SendPort`**，所以按 lane
///   拆消息的成本在这里不存在，保留旧的逐 lane 语义也让 controller 侧的 generation
///   测试不必改写。
///
/// 两种单位的代次闸门、发布闸门与取消语义完全一致。
final class BasicLibraryIndexPool {
  /// 生产池：worker 数默认 `max(1, min(4, Platform.numberOfProcessors - 1))`。
  ///
  /// [spawner] 仅给测试用的启动缝；生产传 `null` 走真实 `Isolate.spawn`。
  BasicLibraryIndexPool({int? maxWorkers, IsolateSpawner? spawner})
      : maxWorkers = maxWorkers ?? defaultMaxWorkers(),
        queueCapacity = kBasicLibraryIndexMaxQueuedBatches,
        testExecutor = null,
        testBatchExecutor = null,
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

  /// 逐 lane job 的测试池：并发由 [maxWorkers] 决定，job 由 [executor] 在进程内执行。
  BasicLibraryIndexPool.test({
    required int maxWorkers,
    required BasicLaneIndexExecutor executor,
  })  : maxWorkers = maxWorkers,
        queueCapacity = kBasicLibraryIndexMaxQueuedLaneJobs,
        testExecutor = executor,
        testBatchExecutor = null,
        _isolateSpawner = null {
    if (maxWorkers < 1) {
      throw ArgumentError.value(maxWorkers, 'maxWorkers', '必须 >= 1');
    }
  }

  /// 整份 lane batch 的测试池：一个 build 只调一次 [executor]（一条消息语义）。
  BasicLibraryIndexPool.testBatch({
    required int maxWorkers,
    required BasicLaneIndexBatchExecutor executor,
  })  : maxWorkers = maxWorkers,
        queueCapacity = kBasicLibraryIndexMaxQueuedBatches,
        testExecutor = null,
        testBatchExecutor = executor,
        _isolateSpawner = null {
    if (maxWorkers < 1) {
      throw ArgumentError.value(maxWorkers, 'maxWorkers', '必须 >= 1');
    }
  }

  /// 固定的 worker 上限（构造后不再变化）。
  final int maxWorkers;

  /// 允许排队的 job 上限（不含正在跑的）；单位随调度模式（batch 或 lane）。
  final int queueCapacity;

  /// 逐 lane 的测试执行器；非空即 lane 单位测试模式（不启动 isolate）。
  final BasicLaneIndexExecutor? testExecutor;

  /// 整份 batch 的测试执行器；非空即 batch 单位测试模式（不启动 isolate）。
  final BasicLaneIndexBatchExecutor? testBatchExecutor;

  /// 测试注入的 spawn 缝；`null` 表示真实 `Isolate.spawn`。
  final IsolateSpawner? _isolateSpawner;

  /// 生产 isolate worker（测试池恒为空）。
  final List<_IsolateWorker> _isolateWorkers = <_IsolateWorker>[];

  /// 当前发布代次。语义严格按 `>=`：
  /// - `>` 当前代次：新代次，作废旧代次排队中的 job；
  /// - `==` 当前代次：同代次重跑（例如同一批输入重算），照常接受并发布；
  /// - `<` 当前代次：过期结果，直接以 `null` 结束。
  ///
  /// 只有**被接受**的 build 才会推进它：容量拒绝、关闭、关闭后的 build 都不推进，
  /// 也不取消任何在途 build。
  int _generation = 0;

  bool _closed = false;

  /// 正在执行的 job 数（batch 单位计数，或在 lane 模式下按 lane job 计数）。
  int _active = 0;

  /// 跨 isolate 发送的请求消息条数（诊断/性能断言用，不参与调度）。
  int _isolateMessages = 0;

  /// 已接受的代次（只增不减）。
  int get generation => _generation;

  /// 正在执行的 job 数。
  int get activeJobs => _active;

  /// 排队等待的 job 数。
  int get queuedJobs => _queue.length;

  /// 跨 isolate 发送的请求消息条数（batch 模式下每次 build 应为 1）。
  int get isolateMessages => _isolateMessages;

  /// 默认 worker 数：给 UI isolate 留一个核。
  static int defaultMaxWorkers() =>
      math.max(1, math.min(kBasicLibraryIndexMaxWorkers,
          Platform.numberOfProcessors - 1));

  /// 排队上限常量（测试与调用方共用）。
  static const int maxQueuedLaneJobs = kBasicLibraryIndexMaxQueuedLaneJobs;

  /// batch 排队上限常量。
  static const int maxQueuedBatches = kBasicLibraryIndexMaxQueuedBatches;

  /// `true` = 一个 build 一条 batch 消息；`false` = 逐 lane 的测试 seam。
  bool get _batchMode => testExecutor == null;

  final List<_QueuedJob> _queue = <_QueuedJob>[];

  /// 代次 => 该代次尚未结算的 aggregate build。
  final Map<int, List<_BuildRecord>> _builds = <int, List<_BuildRecord>>{};

  int _nextWorkerSlot = 0;

  void _startWorkers() {
    for (var i = 0; i < maxWorkers; i += 1) {
      _isolateWorkers.add(_IsolateWorker(spawner: _isolateSpawner));
    }
  }

  /// 把 [input] 的整份 lane 快照作为一条 job 提交给 worker 集，按输入顺序合并。
  ///
  /// 代次闸门（顺序固定，先拒绝再变更）：
  /// 1. 池已关闭 → `null`，不读不写任何状态；
  /// 2. `generation < 当前代次` → 过期输入，`null`；
  /// 3. 容量（按本池的调度单位）不够 → `null`，**不推进代次、不取消在途 build**；
  /// 4. 以上都通过才推进代次（仅当更新）并取消旧代次排队的 job，然后入队。
  ///
  /// 空 lanes 与普通 build 走同一条闸门：旧代次仍必须 `null`，新代次照样推进并
  /// 立即发布同代次空索引，从而让旧代次的在途结果失去发布资格。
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
    // 容量检查必须在推进代次之前：被拒绝的请求不得让当前合法代次失效。
    // 空 lanes 不占任何 job 位，所以永远不会因容量被拒。
    //
    // 只数「接受后仍会留在队列里」的 job：代次低于本输入的排队 job 一旦接受
    // 就会被取代并作废，不该把容量占满而导致新的合法 build 被拒（否则队列里
    // 堆满过期 job 时，每个新 build 都会被拒，形成饥饿）。被拒时不做任何取消，
    // 所以这条筛选只影响准入计算，不改变「拒绝无副作用」的语义。
    final int jobsRequired = input.lanes.isEmpty
        ? 0
        : (_batchMode ? 1 : input.lanes.length);
    final int freeSlots = math.max(0, maxWorkers - _active);
    final int admittedQueued = math.max(0, jobsRequired - freeSlots);
    final int survivingQueued = _queue
        .where((_QueuedJob job) => job.generation >= input.generation)
        .length;
    if (survivingQueued + admittedQueued > queueCapacity) {
      return Future<BasicLibraryIndexSnapshot?>.value();
    }
    final bool newer = input.generation > _generation;
    if (newer) {
      _generation = input.generation;
      _cancelQueuedBefore(_generation);
    }
    final _BuildRecord record = _BuildRecord(
      generation: input.generation,
      laneCount: input.lanes.length,
    );
    _builds.putIfAbsent(input.generation, () => <_BuildRecord>[]).add(record);
    if (input.lanes.isEmpty) {
      _completeIfDone(record);
      return record.future;
    }
    if (_batchMode) {
      _queue.add(
        _BatchJob(
          record: record,
          request: BasicLaneIndexBatchRequest(
            generation: input.generation,
            lanes: <BasicLaneIndexRequest>[
              for (var ordinal = 0; ordinal < input.lanes.length; ordinal += 1)
                BasicLaneIndexRequest(
                  generation: input.generation,
                  ordinal: ordinal,
                  state: input.lanes[ordinal],
                ),
            ],
          ),
        ),
      );
    } else {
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
    }
    _pump();
    return record.future;
  }

  /// 取消所有代次低于 [generation] 的排队 job，并让它们的 build 以 `null` 结束。
  void _cancelQueuedBefore(int generation) {
    final List<_QueuedJob> kept = <_QueuedJob>[];
    for (final _QueuedJob job in _queue) {
      if (job.generation < generation) {
        final _BuildRecord record = job.record;
        if (job is _LaneJob) {
          record.remaining -= 1;
        } else {
          // 一条 batch 就是一个 build 的全部 lane：整个 build 作废。
          record.remaining = 0;
        }
        _completeIfDone(record);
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
      final _QueuedJob job = _queue.removeAt(0);
      _active += 1;
      _run(job);
    }
  }

  void _run(_QueuedJob job) {
    switch (job) {
      case _LaneJob():
        _runLane(job);
      case _BatchJob():
        _runBatch(job);
    }
  }

  void _runLane(_LaneJob job) {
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
      // 一个 lane 失败就让整份 build 以**错误**收尾：半份索引不可发布。
      // 失败必须与「容量拒绝 / 被取代 / 池已关闭」那种 `null` 收尾区分开——
      // 前者是一次真正的失败（调用方要记成 failed 不再逐帧重试），后者只是
      // 「这次没排上/这份过期了」，绝不能被标成永久失败。
      _failBuild(job.record, error, stackTrace);
      _pump();
    });
  }

  void _runBatch(_BatchJob job) {
    final BasicLaneIndexBatchExecutor? executor = testBatchExecutor;
    final Future<List<BasicLaneIndex>> work = executor != null
        ? executor(job.request)
        : _runBatchOnIsolate(job.request);
    work.then<void>((List<BasicLaneIndex> lanes) {
      _active -= 1;
      final _BuildRecord record = job.record;
      if (lanes.length != job.request.lanes.length) {
        // 回执 lane 数与请求不符 = worker 坏了，不是「这次没排上」：
        // 同样以错误收尾，好让调用方记成 failed 而不是当成可重试的 null。
        _failBuild(
          record,
          StateError(
            'index worker 回执 lane 数不符：'
            '${lanes.length} / ${job.request.lanes.length}',
          ),
          StackTrace.current,
        );
      } else {
        for (var ordinal = 0; ordinal < lanes.length; ordinal += 1) {
          record.lanes[ordinal] = lanes[ordinal];
        }
        record.remaining = 0;
        _completeIfDone(record);
      }
      _pump();
    }, onError: (Object error, StackTrace stackTrace) {
      _active -= 1;
      // 整批失败 = 整份 build 失败：半份索引不可发布。生产路径走这里，
      // 所以错误契约必须与 lane 单位一致：错误传播，不是 null。
      _failBuild(job.record, error, stackTrace);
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
    _isolateMessages += 1;
    return worker.run(request);
  }

  Future<List<BasicLaneIndex>> _runBatchOnIsolate(
    BasicLaneIndexBatchRequest request,
  ) async {
    if (_isolateWorkers.isEmpty) {
      throw StateError('index worker 不可用');
    }
    final _IsolateWorker? idle = _pickIdleWorker();
    if (idle == null) {
      throw StateError('index worker 全忙');
    }
    _isolateMessages += 1;
    return idle.runBatch(request);
  }

  /// batch 只能落在空闲 worker：同一个 isolate 内的第二条消息会排在命令端口后面，
  /// 名义上「在飞」实则串行，既不提速也不再是一条消息的成本。
  _IsolateWorker? _pickIdleWorker() {
    for (final _IsolateWorker worker in _isolateWorkers) {
      if (!worker.isBusy) {
        return worker;
      }
    }
    return null;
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

  void _failBuild(
    _BuildRecord record,
    Object error,
    StackTrace stackTrace,
  ) {
    if (record.settled) {
      return;
    }
    record.settled = true;
    _detach(record);
    record.completeError(error, stackTrace);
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

  void completeError(Object error, StackTrace stackTrace) {
    if (!completer.isCompleted) {
      completer.completeError(error, stackTrace);
    }
  }
}

/// 排队中的一个 job：lane 单位（测试 seam）或 batch 单位（生产）。
sealed class _QueuedJob {
  const _QueuedJob({required this.record});

  final _BuildRecord record;

  int get generation;
}

/// lane 单位 job（只走进程内测试 seam）。
final class _LaneJob extends _QueuedJob {
  const _LaneJob({required super.record, required this.request});

  final BasicLaneIndexRequest request;

  @override
  int get generation => request.generation;
}

/// batch 单位 job：一个 build 的全部 lane 只占一条消息。
final class _BatchJob extends _QueuedJob {
  const _BatchJob({required super.record, required this.request});

  final BasicLaneIndexBatchRequest request;

  @override
  int get generation => request.generation;
}

/// 一个持久 worker isolate：请求走命令 `SendPort`，结果走独立 `ReceivePort`。
///
/// 只传 [BasicLaneIndexBatchRequest] / [BasicLaneIndexRequest]（字符串/整数/纯 Dart
/// 快照）与 [BasicLaneIndex]（字符串/整数/行条目），不传 `HttpClient`、`File`、
/// Flutter 状态或 `ui.Image`。
///
/// batch 请求在**发送前**同步占位（[_inFlight]），所以选 worker 与占位之间没有
/// await 窗口：两个 build 不可能选中同一个 isolate 而把消息排成串行。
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
  final Map<int, Completer<List<BasicLaneIndex>>> _pendingBatches =
      <int, Completer<List<BasicLaneIndex>>>{};
  ReceivePort? _results;
  Isolate? _isolate;
  SendPort? _commands;
  int _nextRequestId = 0;
  Object? _spawnError;
  bool _closing = false;

  /// 已占位但尚未回执的 batch 数（发送前同步 +1，避免选空 worker 的竞态）。
  int _inFlight = 0;

  /// 这个 worker 现在是否空闲（空闲才允许发 batch）。
  bool get isBusy => _inFlight > 0 || _pending.isNotEmpty;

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
        final String? error = message.error;
        final Completer<BasicLaneIndex>? pendingLane =
            _pending.remove(message.id);
        if (pendingLane != null) {
          if (pendingLane.isCompleted) {
            return;
          }
          if (error != null) {
            pendingLane.completeError(StateError(error));
          } else if (message.index != null) {
            pendingLane.complete(message.index);
          } else {
            pendingLane.completeError(StateError('index worker 返回空结果'));
          }
          return;
        }
        final Completer<List<BasicLaneIndex>>? pendingBatch =
            _pendingBatches.remove(message.id);
        if (pendingBatch == null) {
          return;
        }
        _inFlight = math.max(0, _inFlight - 1);
        if (pendingBatch.isCompleted) {
          return;
        }
        if (error != null) {
          pendingBatch.completeError(StateError(error));
        } else if (message.indexes != null) {
          pendingBatch.complete(message.indexes);
        } else {
          pendingBatch.completeError(StateError('index worker 返回空结果'));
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

  /// 发一条 batch 消息（整份 lane 快照），返回逐 lane 结果。
  ///
  /// 占位是同步的：`_inFlight` 在返回 Future 之前已经 +1，调用方据此知道 worker
  /// 已被预留，不会把第二条 build 也派给同一个 isolate。
  Future<List<BasicLaneIndex>> runBatch(BasicLaneIndexBatchRequest request) {
    if (_closing) {
      return Future<List<BasicLaneIndex>>.error(StateError('index worker 已关闭'));
    }
    final Object? spawnError = _spawnError;
    if (spawnError != null) {
      return Future<List<BasicLaneIndex>>.error(spawnError);
    }
    final int id = _nextRequestId++;
    final Completer<List<BasicLaneIndex>> completer =
        Completer<List<BasicLaneIndex>>();
    _pendingBatches[id] = completer;
    _inFlight += 1;
    unawaited(_sendBatchWhenReady(id, request, completer));
    return completer.future;
  }

  Future<void> _sendBatchWhenReady(
    int id,
    BasicLaneIndexBatchRequest request,
    Completer<List<BasicLaneIndex>> completer,
  ) async {
    try {
      await _ready.future;
      if (_closing) {
        throw StateError('index worker 已关闭');
      }
      final SendPort? commands = _commands;
      if (commands == null) {
        throw StateError('index worker 未就绪');
      }
      commands.send(<Object?>[id, request]);
    } on Object catch (error, stackTrace) {
      final bool removed = _pendingBatches.remove(id) != null;
      if (removed) {
        _inFlight = math.max(0, _inFlight - 1);
      }
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }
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
    for (final Completer<List<BasicLaneIndex>> pending
        in _pendingBatches.values) {
      if (!pending.isCompleted) {
        pending.completeError(StateError('index worker 已关闭'));
      }
    }
    _pendingBatches.clear();
    _inFlight = 0;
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

/// worker isolate 的回执（只含请求 id、错误串、单 lane 结果或逐 lane 结果）。
final class _WorkerReply {
  const _WorkerReply({
    required this.id,
    this.index,
    this.indexes,
    this.error,
  });

  final int id;
  final BasicLaneIndex? index;
  final List<BasicLaneIndex>? indexes;
  final String? error;
}

/// worker isolate 入口：收请求、跑 [BasicLaneIndexBatchRequest.build] 或
/// [BasicLaneIndexRequest.build]、只回结果。
///
/// batch 分支就是「一条消息进、逐 lane 结果一条消息出」：worst case 的跨端口成本
/// 是「一份输入 + 五份输出」，输入侧的共享子结构在消息内部只序列化一次。
void _indexWorkerMain(SendPort results) {
  final ReceivePort commands = ReceivePort('basic-index-commands');
  results.send(commands.sendPort);
  commands.listen((Object? message) {
    if (message is! List<Object?>) {
      return;
    }
    final int id = message[0]! as int;
    final Object? payload = message[1];
    try {
      if (payload is BasicLaneIndexBatchRequest) {
        results.send(_WorkerReply(id: id, indexes: payload.build()));
        return;
      }
      final BasicLaneIndexRequest request = payload! as BasicLaneIndexRequest;
      results.send(_WorkerReply(id: id, index: request.build()));
    } on Object catch (error) {
      results.send(_WorkerReply(id: id, error: error.toString()));
    }
  });
}
