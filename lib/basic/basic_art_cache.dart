/// 通知栏/锁屏封面的**本地真实资源**缓存（主 isolate 门面）。
///
/// 为什么需要这一层：系统媒体通知的封面必须是本地文件路径
/// （`MediaSessionHost` 用 `BitmapFactory.decodeFile` 读），而 Siren 的
/// `SirenSong.cover` 是远端 URL。直接把 URL 塞进 `coverPath` 只会得到空封面，
/// 所以封面要在这里落成应用私有目录里的真实图片文件。
///
/// 本文件现在只剩**门面**：URL 校验、代次、平台目录解析、在飞合并，以及
/// [promote]/[readBytes]/[close] 三个转发入口。真正的 HTTP/磁盘工作已经被搬进
/// [BasicArtCacheWorker]（见 `basic_art_cache_worker.dart`）：
///
///  * 生产默认构造**懒启动**一个长期存活的 worker isolate：第一次请求才
///    `Isolate.spawn`，之后所有封面共用这一个 isolate，rolling 时不再新建/销毁；
///  * 平台目录回调 [_directory] 留在主 isolate（`Application.cacheDir` 是平台
///    channel），解析成功后把**已解析的路径**过线给 worker，worker 自己建
///    `basic_art` 子目录并做全部同步文件操作；
///  * 读缓存字节走 [readBytes]，以 `TransferableTypedData` 零拷贝过线，
///    `ui.Image` 解码留在主 isolate 的 `BasicCoverImages`。
///
/// 三条硬约束（MUST，与改版前一致）：
///  1. **资源-only**：只抓封面字节、只写自己的目录；不新建播放器/后端/队列副本，
///     也不碰播放状态——它是"取一张图"的工具，不是第二个播放链路。
///  2. **有界**：条目数、单条字节、总量、超时都有上限；超限时按最后使用时间淘汰
///     最旧的条目，绝不无限增长（缓存目录是 rebuildable 的，删掉只影响一次加载）。
///     上限常量见 [kBasicArtMaxEntries]/[kBasicArtMaxTotalBytes]/[kBasicArtMaxEntryBytes]。
///  3. **不串台**：文件名只由 URL 派生，A 与 B 的图各自独立落地；调用方再用
///     playing generation 校验"这次结果仍属于当前曲目"，因此旧曲目 A 的迟到结果
///     不可能覆盖 B 的封面。
///
/// 失败一律返回 null（没有目录、没有网络、404、不是图片……），调用方如实留空，
/// 不抛异常、不重试失控——通知没有封面绝不是崩溃的理由。
library;

import 'dart:async';
import 'dart:isolate';

import 'basic_art_cache_worker.dart';

export 'basic_art_cache_worker.dart'
    show
        BasicArtCacheWorker,
        BasicArtCacheWorkerCore,
        BasicArtRequestPriority,
        kBasicArtMaxActiveRequests,
        kBasicArtMaxEntries,
        kBasicArtMaxEntryBytes,
        kBasicArtMaxQueuedRequests,
        kBasicArtMaxTotalBytes,
        kBasicArtUserAgent;

/// 启动 worker 的工厂：默认是 [BasicArtIsolateProxy.start]，测试可注入计数替身
/// 以证明冷启动只发生一次。
typedef BasicArtCacheWorkerFactory = Future<BasicArtCacheWorker?> Function();

/// 把远端封面 URL 落成本地可解码文件的最小缓存。
class BasicArtCache {
  BasicArtCache({
    required this._directory,
    BasicArtCacheWorker? worker,
    BasicArtCacheWorkerFactory? workerFactory,
    this.maxEntries = kBasicArtMaxEntries,
    this.maxTotalBytes = kBasicArtMaxTotalBytes,
    this.maxEntryBytes = kBasicArtMaxEntryBytes,
    this.timeout = const Duration(seconds: 12),
  })  : _worker = worker, // ignore: prefer_initializing_formals
        // 公开名 `workerFactory` 与私有字段 `_workerFactory` 不同名，只能这样赋值。
        _workerFactory = workerFactory; // ignore: prefer_initializing_formals

  /// 平台缓存目录的来源（Application.cacheDir）。返回 null 表示这一平台没有可写
  /// 目录，此时所有请求都如实返回 null。
  final Future<String?> Function() _directory;

  /// 注入点：默认懒启动一个长期存活的 worker isolate；测试可注入
  /// [BasicArtCacheWorkerCore]（进程内直跑）或替身。
  final BasicArtCacheWorker? _worker;

  /// 测试注入点：替换真正的 isolate 启动，便于证明"只启动一次"。
  final BasicArtCacheWorkerFactory? _workerFactory;

  final int maxEntries;
  final int maxTotalBytes;
  final int maxEntryBytes;
  final Duration timeout;

  BasicArtCacheWorker? _startedWorker;

  /// worker 启动的单飞闸门：冷启动时并发的不同 URL 必须共享**同一个**启动
  /// Future，否则每个首次请求都会各自 `Isolate.spawn` 一个 isolate。
  Future<BasicArtCacheWorker?>? _startedFuture;

  /// 目录解析的单飞闸门：平台 channel 回调在冷启动期同样只该走一次。
  Future<String?>? _directoryFuture;

  bool _closed = false;
  int _generation = 0;

  /// 同一 URL 的并发请求只发一次：滚动/重绘会短时间内重复问同一张图。
  /// worker 内核自己也会按 URL 合并，这里合并是为了让主 isolate 少一次跨 isolate
  /// 往返，也保证 facade 的 `promote` 知道"这个 URL 还在排队"。
  final Map<String, Future<String?>> _inflight = <String, Future<String?>>{};

  /// 已经在飞且已经被提成 visible 的 URL：避免每帧重绘都把同一条提权消息
  /// 重复发过 isolate 边界（内核侧重复提权是 no-op，但没必要发）。
  final Set<String> _raisedVisibles = <String>{};

  /// 当前缓存目录；用于测试与诊断，不代表持久证据。
  String? get activeDirectory => _activeDirectory;
  String? _activeDirectory;

  /// 让"这本曲目的封面"和"当前播放代次"绑定的标记；调用方只认最新代次的结果。
  int get generation => _generation;

  /// 取本地路径，不存在就抓一次。永远不抛：失败返回 null。
  Future<String?> localPath(
    String url, {
    BasicArtRequestPriority priority = BasicArtRequestPriority.visible,
  }) {
    final String normalized = url.trim();
    if (_closed || normalized.isEmpty) {
      return Future<String?>.value(null);
    }
    final Uri? uri = Uri.tryParse(normalized);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return Future<String?>.value(null);
    }
    final Future<String?>? pending = _inflight[normalized];
    if (pending != null) {
      // 同一 URL 还在飞/排队：升级优先级即可，绝不重复抓取。
      if (priority == BasicArtRequestPriority.visible) {
        promote(normalized);
      }
      return pending;
    }
    final Future<String?> started = _resolve(normalized, priority);
    // 注意：`whenComplete` 返回的是**另一个** future，登记进 `_inflight` 的必须是
    // 它（调用方拿到的那个），否则收尾时的 identity 比较永远不成立，失败的 URL
    // 会永久留下一条已完成的 null 结果，后续重试全部被它挡住。
    late final Future<String?> tracked;
    tracked = started.whenComplete(() {
      if (identical(_inflight[normalized], tracked)) {
        _inflight.remove(normalized);
      }
      _raisedVisibles.remove(normalized);
    });
    _inflight[normalized] = tracked;
    return tracked;
  }

  /// 把排队中的同 URL 请求提成 visible（相邻行预热用的 prefetch 让位给真在显示的）。
  ///
  /// 幂等：同一条 URL 只跨 isolate 发一次提权消息，重复调用不产生额外流量。
  void promote(String url) {
    final String normalized = url.trim();
    if (_closed || normalized.isEmpty) {
      return;
    }
    final bool stillInflight = _inflight.containsKey(normalized);
    if (stillInflight && !_raisedVisibles.add(normalized)) {
      return;
    }
    final BasicArtCacheWorker? worker = _startedWorker ?? _worker;
    worker?.promote(normalized);
  }

  /// 读缓存文件的原始字节（`TransferableTypedData`），解码留给主 isolate。
  Future<TransferableTypedData?> readBytes(String path) async {
    if (_closed) {
      return null;
    }
    final BasicArtCacheWorker? worker = _startedWorker ?? _worker;
    if (worker == null) {
      return null;
    }
    try {
      return await worker.readBytes(path);
    } on Object {
      return null;
    }
  }

  /// 曲目变化时推进代次；调用方拿旧代次的结果去发布时必须丢弃。
  void beginGeneration() {
    _generation++;
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _inflight.clear();
    _raisedVisibles.clear();
    final BasicArtCacheWorker? worker = _startedWorker ?? _worker;
    _startedWorker = null;
    if (worker != null) {
      // 这个 worker 归缓存用：关闭时把挂起的等待者一并以 null 收尾。
      await worker.close();
    }
  }

  Future<String?> _resolve(String url, BasicArtRequestPriority priority) async {
    final BasicArtCacheWorker? worker = await _ensureWorker();
    if (worker == null) {
      return null;
    }
    final String? base = await _resolveDirectory();
    if (_closed || base == null) {
      return null;
    }
    // boot 期间的提权不能丢：预取请求在等 isolate 启动时，同 URL 的可见请求
    // 会调用 [promote]，但那时 `_startedWorker` 还是 null，提权消息跨不过
    // isolate 边界。这里在真正下单前消费那条提升状态，把优先级改成 visible；
    // 否则连着正被画的那张图会一路排在预取队列里。
    final BasicArtRequestPriority effective =
        _raisedVisibles.contains(url) ? BasicArtRequestPriority.visible : priority;
    try {
      return await worker.localPath(
        url,
        baseDirectory: base,
        priority: effective,
      );
    } on Object {
      // worker 侧任何传输/解析问题都不能把异常漏给调用方。
      return null;
    }
  }

  /// 懒启动：第一次请求才 spawn，之后所有封面共用一个长期存活的 isolate。
  ///
  /// 单飞：并发的不同 URL 在冷启动期会一起等**同一个**启动 Future。没有这层
  /// 闸门时，每个首次请求都在 `_startedWorker` 赋值前看到 null，各 spawn 一次
  /// isolate——滚动刚打开时的第一屏就是这种并发。
  Future<BasicArtCacheWorker?> _ensureWorker() {
    if (_closed) {
      return Future<BasicArtCacheWorker?>.value(null);
    }
    final BasicArtCacheWorker? injected = _worker;
    if (injected != null) {
      return Future<BasicArtCacheWorker?>.value(injected);
    }
    final BasicArtCacheWorker? existing = _startedWorker;
    if (existing != null) {
      return Future<BasicArtCacheWorker?>.value(existing);
    }
    final Future<BasicArtCacheWorker?>? pending = _startedFuture;
    if (pending != null) {
      return pending;
    }
    late final Future<BasicArtCacheWorker?> launched;
    launched = _bootWorker().whenComplete(() {
      if (identical(_startedFuture, launched)) {
        _startedFuture = null;
      }
    });
    _startedFuture = launched;
    return launched;
  }

  Future<BasicArtCacheWorker?> _bootWorker() async {
    final BasicArtCacheWorker? booted = await _startIsolateWorker();
    if (_closed) {
      // close 与启动竞争：启动出来的 worker 没人用，必须立刻关掉，否则
      // isolate 就泄漏在后台。
      await booted?.close();
      return null;
    }
    _startedWorker = booted;
    return booted;
  }

  Future<BasicArtCacheWorker?> _startIsolateWorker() async {
    final BasicArtCacheWorkerFactory? factory = _workerFactory;
    if (factory != null) {
      try {
        return await factory();
      } on Object {
        return null;
      }
    }
    try {
      return await BasicArtIsolateProxy.start(
        maxEntries: maxEntries,
        maxTotalBytes: maxTotalBytes,
        maxEntryBytes: maxEntryBytes,
        timeout: timeout,
        maxActiveRequests: kBasicArtMaxActiveRequests,
        maxQueuedRequests: kBasicArtMaxQueuedRequests,
      );
    } on Object {
      // 平台不允许 spawn（某些测试/受限宿主）：退化成没有封面，但不抛。
      return null;
    }
  }

  /// 目录解析同样单飞：并发冷启动只回调一次平台 channel。
  ///
  /// 失败（null/空串）不缓存结果，下次请求还会再试一次——目录可能稍后才就绪。
  Future<String?> _resolveDirectory() {
    final String? resolved = _activeDirectory;
    if (resolved != null) {
      return Future<String?>.value(resolved);
    }
    final Future<String?>? pending = _directoryFuture;
    if (pending != null) {
      return pending;
    }
    late final Future<String?> resolving;
    resolving = _readDirectory().whenComplete(() {
      if (identical(_directoryFuture, resolving)) {
        _directoryFuture = null;
      }
    });
    _directoryFuture = resolving;
    return resolving;
  }

  Future<String?> _readDirectory() async {
    if (_closed) {
      return null;
    }
    String? base;
    try {
      base = await _directory();
    } on Object {
      return null;
    }
    if (_closed) {
      return null;
    }
    if (base == null || base.trim().isEmpty) {
      return null;
    }
    // 目录的真实存在性与 `basic_art` 子目录由 worker 侧负责建/校验：
    // 主 isolate 只解析平台路径，不摸文件系统。
    _activeDirectory = base.trim();
    return _activeDirectory;
  }
}

// ---------------------------------------------------------------------------
// worker isolate 协议：主 isolate 与工人之间只传请求 ID、字符串、整数、
// 结果/错误字段与 TransferableTypedData；绝不传 HttpClient、File、Flutter 状态。
// ---------------------------------------------------------------------------

/// 主 isolate 侧的长活 worker 代理。
///
/// 不是 Flutter 组件，没有定时器；`close()` 之后所有未决请求都以 null 收尾。
class BasicArtIsolateProxy implements BasicArtCacheWorker {
  BasicArtIsolateProxy._(this._fromWorker) {
    _fromWorker.listen(_onMessage);
  }

  /// 启动一个 worker isolate（第一次封面请求时调用一次）。
  static Future<BasicArtIsolateProxy> start({
    required int maxEntries,
    required int maxTotalBytes,
    required int maxEntryBytes,
    required Duration timeout,
    int maxActiveRequests = kBasicArtMaxActiveRequests,
    int maxQueuedRequests = kBasicArtMaxQueuedRequests,
  }) async {
    final ReceivePort fromWorker = ReceivePort('basic_art_worker_rx');
    final BasicArtIsolateProxy proxy = BasicArtIsolateProxy._(fromWorker);
    final Isolate isolate = await Isolate.spawn(
      _basicArtCacheWorkerIsolateMain,
      _ArtWorkerBoot(
        toMain: fromWorker.sendPort,
        maxEntries: maxEntries,
        maxTotalBytes: maxTotalBytes,
        maxEntryBytes: maxEntryBytes,
        timeoutMs: timeout.inMilliseconds,
        maxActiveRequests: maxActiveRequests,
        maxQueuedRequests: maxQueuedRequests,
      ),
      debugName: 'basic_art_cache_worker',
    );
    proxy._bootIsolate = isolate;
    final SendPort port = await proxy._readyPort.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => throw StateError('封面 worker 启动超时'),
    );
    proxy._toWorkerValue = port;
    return proxy;
  }

  Isolate? _bootIsolate;
  /// 启动握手：worker 第一件事是把它自己的 SendPort 发回来。
  final Completer<SendPort> _readyPort = Completer<SendPort>();
  SendPort? _toWorkerValue;
  final ReceivePort _fromWorker;
  SendPort? get _toWorker => _toWorkerValue;

  int _nextId = 0;
  final Map<int, Completer<String?>> _pathWaiters = <int, Completer<String?>>{};
  final Map<int, Completer<TransferableTypedData?>> _bytesWaiters =
      <int, Completer<TransferableTypedData?>>{};
  bool _closed = false;

  @override
  Future<String?> localPath(
    String url, {
    required String? baseDirectory,
    required BasicArtRequestPriority priority,
  }) {
    if (_closed || _toWorker == null) {
      return Future<String?>.value(null);
    }
    final int id = _nextId++;
    final Completer<String?> waiter = Completer<String?>();
    _pathWaiters[id] = waiter;
    _toWorker!.send(<Object?>[
      _ArtWorkerOp.localPath,
      id,
      url,
      baseDirectory,
      priority == BasicArtRequestPriority.visible ? 1 : 0,
    ]);
    return waiter.future;
  }

  @override
  Future<TransferableTypedData?> readBytes(String path) {
    if (_closed || _toWorker == null) {
      return Future<TransferableTypedData?>.value(null);
    }
    final int id = _nextId++;
    final Completer<TransferableTypedData?> waiter =
        Completer<TransferableTypedData?>();
    _bytesWaiters[id] = waiter;
    _toWorker!.send(<Object?>[_ArtWorkerOp.readBytes, id, path]);
    return waiter.future;
  }

  @override
  void promote(String url) {
    final SendPort? port = _toWorker;
    if (_closed || port == null) {
      return;
    }
    port.send(<Object?>[_ArtWorkerOp.promote, -1, url]);
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    for (final Completer<String?> waiter in _pathWaiters.values) {
      if (!waiter.isCompleted) {
        waiter.complete(null);
      }
    }
    for (final Completer<TransferableTypedData?> waiter in _bytesWaiters.values) {
      if (!waiter.isCompleted) {
        waiter.complete(null);
      }
    }
    _pathWaiters.clear();
    _bytesWaiters.clear();
    try {
      _toWorker?.send(<Object?>[_ArtWorkerOp.close, -1]);
    } on Object {
      // worker 已经不在了：下面直接关端口。
    }
    _fromWorker.close();
    final Isolate? isolate = _bootIsolate;
    _bootIsolate = null;
    isolate?.kill(priority: Isolate.immediate);
    _toWorkerValue = null;
  }

  void _onMessage(Object? message) {
    if (message is SendPort) {
      if (!_readyPort.isCompleted) {
        _readyPort.complete(message);
      }
      return;
    }
    if (message is! List<Object?> || message.length < 2) {
      return;
    }
    final Object? op = message[0];
    final Object? idValue = message[1];
    if (idValue is! int) {
      return;
    }
    if (op == _ArtWorkerOp.pathResult) {
      final Completer<String?>? waiter = _pathWaiters.remove(idValue);
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete(message.length > 2 ? message[2] as String? : null);
      }
      return;
    }
    if (op == _ArtWorkerOp.bytesResult) {
      final Completer<TransferableTypedData?>? waiter =
          _bytesWaiters.remove(idValue);
      if (waiter != null && !waiter.isCompleted) {
        final Object? payload = message.length > 2 ? message[2] : null;
        waiter.complete(payload is TransferableTypedData ? payload : null);
      }
      return;
    }
    if (op == _ArtWorkerOp.shutdown) {
      _closed = true;
    }
  }
}

class _ArtWorkerBoot {
  const _ArtWorkerBoot({
    required this.toMain,
    required this.maxEntries,
    required this.maxTotalBytes,
    required this.maxEntryBytes,
    required this.timeoutMs,
    required this.maxActiveRequests,
    required this.maxQueuedRequests,
  });

  final SendPort toMain;
  final int maxEntries;
  final int maxTotalBytes;
  final int maxEntryBytes;
  final int timeoutMs;
  final int maxActiveRequests;
  final int maxQueuedRequests;
}

/// worker isolate 的入口：建内核、收请求、回结果。只碰纯 Dart 类型。
void _basicArtCacheWorkerIsolateMain(_ArtWorkerBoot boot) {
  final BasicArtCacheWorkerCore core = BasicArtCacheWorkerCore(
    maxEntries: boot.maxEntries,
    maxTotalBytes: boot.maxTotalBytes,
    maxEntryBytes: boot.maxEntryBytes,
    timeout: Duration(milliseconds: boot.timeoutMs),
    maxActiveRequests: boot.maxActiveRequests,
    maxQueuedRequests: boot.maxQueuedRequests,
  );
  final ReceivePort port = ReceivePort('basic_art_worker');
  boot.toMain.send(port.sendPort);
  port.listen((Object? message) async {
    if (message is! List<Object?> || message.length < 3) {
      return;
    }
    final Object? op = message[0];
    final Object? idValue = message[1];
    if (op == _ArtWorkerOp.close) {
      await core.close();
      port.close();
      return;
    }
    if (op == _ArtWorkerOp.promote) {
      final Object? url = message[2];
      if (url is String) {
        core.promote(url);
      }
      return;
    }
    if (idValue is! int) {
      return;
    }
    if (op == _ArtWorkerOp.localPath) {
      final String url = message[2] as String;
      final String? base = message.length > 3 ? message[3] as String? : null;
      final BasicArtRequestPriority priority = (message.length > 4 && message[4] == 1)
          ? BasicArtRequestPriority.visible
          : BasicArtRequestPriority.prefetch;
      final String? path = await core.localPath(
        url,
        baseDirectory: base,
        priority: priority,
      );
      boot.toMain.send(<Object?>[_ArtWorkerOp.pathResult, idValue, path]);
      return;
    }
    if (op == _ArtWorkerOp.readBytes) {
      final String path = message[2] as String;
      final TransferableTypedData? bytes = await core.readBytes(path);
      boot.toMain.send(<Object?>[_ArtWorkerOp.bytesResult, idValue, bytes]);
    }
  });
}

/// 跨 isolate 的消息标签（整数常量，不过线任何对象）。
abstract final class _ArtWorkerOp {
  static const int localPath = 1;
  static const int readBytes = 2;
  static const int promote = 3;
  static const int close = 4;
  static const int pathResult = 11;
  static const int bytesResult = 12;
  static const int shutdown = 13;
}
