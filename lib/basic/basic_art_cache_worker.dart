/// 封面 I/O 的**后台工人内核**与协议。
///
/// 为什么要把磁盘/网络搬出 UI isolate：滚动时每一帧都在 `imageFor` 里问封面，
/// 一旦命中/未命中都要摸文件系统（`existsSync`/`lengthSync`/`writeAsBytes`），
/// 这些同步 I/O 直接卡在绘制帧上。这里把"URL → 本地文件"的全过程收进一个
/// 纯 Dart 内核：它只依赖 `dart:io` 与 `dart:isolate`，既能在主 isolate 里
/// 逐条执行（测试注入路径），也能被一个长期存活的 worker isolate 直接调用。
///
/// 三条硬约束（MUST）：
///  1. **有界**：同时在飞 4 个、排队最多 64 个、缓存 16 条 / 16 MiB / 单条 4 MiB、
///     12 秒超时；超限按最后使用时间淘汰最旧条目。
///  2. **不重复抓取**：同一 URL 的在飞与排队请求共享同一个结果 Future；
///     `visible`（正在显示的封面）可以提权插到排队的 `prefetch` 前面。
///  3. **不碰 UI**：内核不 import Flutter/`dart:ui`，不解码像素；读缓存只回
///     `TransferableTypedData`，解码与 LRU 留在主 isolate 的 `BasicCoverImages`。
///
/// 失败一律返回 null（没有目录、404、超时、不是图片……），调用方如实留空。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

/// 封面缓存的默认上限：16 条 / 16 MiB / 单条 4 MiB。
const int kBasicArtMaxEntries = 16;
const int kBasicArtMaxTotalBytes = 16 * 1024 * 1024;
const int kBasicArtMaxEntryBytes = 4 * 1024 * 1024;

/// 调度上限：同时在飞 4 个、排队 64 个（滚动时预取再多也只能排到这个深度）。
const int kBasicArtMaxActiveRequests = 4;
const int kBasicArtMaxQueuedRequests = 64;

/// 封面抓取的 UA。不能留空让 HttpClient 用默认的 `Dart/x.y (dart:io)`：
/// 网易云 `p1/p3.music.126.net` 对那个 UA 一律 403（同 URL 换成任意自定义 UA 即 200）。
const String kBasicArtUserAgent = 'RhineMusicDatabase/1.0 (Android)';

/// 请求优先级：正在显示（`visible`）优先于为下一行提前预热（`prefetch`）。
enum BasicArtRequestPriority { visible, prefetch }

/// 封面 I/O 工人的窄接口。
///
/// 生产实现是一个长期存活的 worker isolate；测试可以直接注入
/// [BasicArtCacheWorkerCore]（在进程内同步执行）或自己的替身。
/// 所有方法都不抛：失败一律 null / no-op。
abstract interface class BasicArtCacheWorker {
  /// 取（必要时抓取）本地文件路径。[baseDirectory] 是主 isolate 解析好的平台
  /// 缓存目录（工人自己在下面建 `basic_art`），null 表示这台平台没有可写目录。
  Future<String?> localPath(
    String url, {
    required String? baseDirectory,
    required BasicArtRequestPriority priority,
  });

  /// 读缓存文件的原始字节，供主 isolate 解码；文件不存在/不是文件时 null。
  Future<TransferableTypedData?> readBytes(String path);

  /// 把排队中的同 URL 请求提成 visible；对在飞/不存在的请求是 no-op。
  void promote(String url);

  /// 幂等关闭：排队与等待中的请求以 null 收尾，之后不再接单。
  Future<void> close();
}

/// 封面 I/O 内核：调度 + HTTP 抓取 + 原子落盘 + 有界淘汰 + 读字节。
///
/// 它不含任何 isolate 通信；worker isolate 的入口只是把它包一层收发循环。
class BasicArtCacheWorkerCore implements BasicArtCacheWorker {
  BasicArtCacheWorkerCore({
    this.client,
    this.maxActiveRequests = kBasicArtMaxActiveRequests,
    this.maxQueuedRequests = kBasicArtMaxQueuedRequests,
    this.maxEntries = kBasicArtMaxEntries,
    this.maxTotalBytes = kBasicArtMaxTotalBytes,
    this.maxEntryBytes = kBasicArtMaxEntryBytes,
    this.timeout = const Duration(seconds: 12),
  });

  /// 注入点：默认自建 HttpClient，测试可注入假实现（不触网）。
  /// 注入的实现归调用方所有：内核关闭时不会去关它。
  final HttpClient? client;

  final int maxActiveRequests;
  final int maxQueuedRequests;
  final int maxEntries;
  final int maxTotalBytes;
  final int maxEntryBytes;
  final Duration timeout;

  HttpClient? _ownClient;
  bool _closed = false;

  /// 正在执行的请求数（含 HTTP + 落盘）。
  int _active = 0;

  /// 排队等待执行：visible 插在第一个 prefetch 之前，同优先级保持到达顺序。
  final List<_ArtRequest> _queue = <_ArtRequest>[];

  /// 队列满且没有可挤出的 prefetch 时，挂起等待容量的请求。
  final List<_ArtRequest> _waiting = <_ArtRequest>[];

  /// 按 URL 的在飞/排队请求（同一 URL 共享同一个结果 Future）。
  final Map<String, _ArtRequest> _pending = <String, _ArtRequest>{};

  /// 只用于诊断与测试断言。
  int get activeCount => _active;
  int get queuedCount => _queue.length;
  int get waitingCount => _waiting.length;

  @override
  Future<String?> localPath(
    String url, {
    required String? baseDirectory,
    required BasicArtRequestPriority priority,
  }) {
    final String normalized = url.trim();
    if (_closed || normalized.isEmpty) {
      return Future<String?>.value(null);
    }
    final Uri? uri = Uri.tryParse(normalized);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return Future<String?>.value(null);
    }
    final String? base = _usableBase(baseDirectory);
    if (base == null) {
      return Future<String?>.value(null);
    }
    final String key = _keyOf(normalized);
    final String? dir = _ensureDirectory(base);
    if (dir == null) {
      return Future<String?>.value(null);
    }
    String? cached;
    try {
      cached = _cachedPath(dir, key);
    } on FileSystemException {
      cached = null;
    }
    if (cached != null) {
      return Future<String?>.value(cached);
    }
    final _ArtRequest? existing = _pending[key];
    if (existing != null) {
      // 已经在飞/排队：升级优先级即可，绝不重复抓取。
      if (priority == BasicArtRequestPriority.visible) {
        _raise(existing);
      }
      return existing.completer.future;
    }
    final _ArtRequest request = _ArtRequest(
      url: normalized,
      key: key,
      baseDirectory: base,
      priority: priority,
    );
    _pending[key] = request;
    _admit(request);
    return request.completer.future;
  }

  /// 排队中的同 URL 提权；在飞或不存在时无操作。
  @override
  void promote(String url) {
    final String normalized = url.trim();
    if (_closed || normalized.isEmpty) {
      return;
    }
    final _ArtRequest? request = _pending[_keyOf(normalized)];
    if (request == null) {
      return;
    }
    _raise(request);
  }

  @override
  Future<TransferableTypedData?> readBytes(String path) async {
    if (_closed) {
      return null;
    }
    try {
      final File file = File(path);
      if (!file.existsSync()) {
        return null;
      }
      final int length = file.lengthSync();
      if (length <= 0 || length > maxEntryBytes) {
        return null;
      }
      final Uint8List bytes = file.readAsBytesSync();
      if (bytes.isEmpty) {
        return null;
      }
      return TransferableTypedData.fromList(<TypedData>[bytes]);
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    for (final _ArtRequest request in <_ArtRequest>[
      ..._queue,
      ..._waiting,
      ..._pending.values,
    ]) {
      if (!request.done) {
        request.done = true;
        request.completer.complete(null);
      }
    }
    _queue.clear();
    _waiting.clear();
    _pending.clear();
    _active = 0;
    _ownClient?.close(force: true);
    _ownClient = null;
  }

  // ------------------------------------------------------------- scheduling

  /// 新请求进队或在容量允许时立即执行。
  void _admit(_ArtRequest request) {
    if (_active < maxActiveRequests) {
      _start(request);
      return;
    }
    if (_queue.length < maxQueuedRequests) {
      _insert(request);
      return;
    }
    // 队列满：优先挤出排队的 prefetch（它只是"下一行可能要用"）。
    final _ArtRequest? evictable = _firstQueuedPrefetch();
    if (evictable != null) {
      _queue.remove(evictable);
      _drop(evictable);
      _insert(request);
      return;
    }
    // 队列里全是 visible（或新的 prefetch 也无处可挤）：挂起等容量，绝不丢弃。
    _waiting.add(request);
  }

  /// 把等待容量的请求补进队列（保持 visible 优先）。
  void _refillQueueFromWaiting() {
    while (_queue.length < maxQueuedRequests && _waiting.isNotEmpty) {
      final _ArtRequest next = _takeNextWaiting();
      _insert(next);
    }
  }

  _ArtRequest _takeNextWaiting() {
    int best = 0;
    for (int i = 1; i < _waiting.length; i += 1) {
      if (_waiting[i].priority == BasicArtRequestPriority.visible &&
          _waiting[best].priority == BasicArtRequestPriority.prefetch) {
        best = i;
      }
    }
    return _waiting.removeAt(best);
  }

  /// 插入队列：visible 放到第一个 prefetch 之前，prefetch 追加到队尾。
  void _insert(_ArtRequest request) {
    if (request.priority == BasicArtRequestPriority.prefetch) {
      _queue.add(request);
      return;
    }
    int index = _queue.length;
    for (int i = 0; i < _queue.length; i += 1) {
      if (_queue[i].priority == BasicArtRequestPriority.prefetch) {
        index = i;
        break;
      }
    }
    _queue.insert(index, request);
  }

  _ArtRequest? _firstQueuedPrefetch() {
    for (final _ArtRequest request in _queue) {
      if (request.priority == BasicArtRequestPriority.prefetch) {
        return request;
      }
    }
    return null;
  }

  /// 提权：排队中的 prefetch → visible 并移到 prefetch 段之前；在飞/完成则不动。
  void _raise(_ArtRequest request) {
    if (request.done || request.priority == BasicArtRequestPriority.visible) {
      return;
    }
    request.priority = BasicArtRequestPriority.visible;
    if (!request.active) {
      if (_queue.remove(request)) {
        _insert(request);
      } else if (_waiting.remove(request)) {
        if (_queue.length < maxQueuedRequests) {
          _insert(request);
        } else {
          final _ArtRequest? evictable = _firstQueuedPrefetch();
          if (evictable != null) {
            _queue.remove(evictable);
            _drop(evictable);
            _insert(request);
          } else {
            _waiting.insert(0, request);
          }
        }
      }
      _pump();
    }
  }

  void _start(_ArtRequest request) {
    request.active = true;
    _active += 1;
    unawaited(_run(request));
  }

  Future<void> _run(_ArtRequest request) async {
    String? path;
    try {
      path = await _fetch(request.url, request.key, request.baseDirectory);
    } on Object {
      path = null;
    }
    _complete(request, path);
  }

  void _complete(_ArtRequest request, String? path) {
    if (request.done) {
      return;
    }
    request.done = true;
    if (identical(_pending[request.key], request)) {
      _pending.remove(request.key);
    }
    if (request.active) {
      request.active = false;
      _active -= 1;
    }
    request.completer.complete(_closed ? null : path);
    _pump();
  }

  /// 被挤出队列的请求：以 null 收尾，调用方下一次再问就是新请求。
  void _drop(_ArtRequest request) {
    if (request.done) {
      return;
    }
    request.done = true;
    if (identical(_pending[request.key], request)) {
      _pending.remove(request.key);
    }
    request.completer.complete(null);
  }

  void _pump() {
    if (_closed) {
      return;
    }
    while (_active < maxActiveRequests && _queue.isNotEmpty) {
      _start(_queue.removeAt(0));
    }
    _refillQueueFromWaiting();
    while (_active < maxActiveRequests && _queue.isNotEmpty) {
      _start(_queue.removeAt(0));
    }
  }

  // ------------------------------------------------------------- filesystem

  /// 主 isolate 送来的平台目录：必须已解析且非空，否则这台平台没有可写缓存。
  static String? _usableBase(String? baseDirectory) {
    if (baseDirectory == null) {
      return null;
    }
    final String trimmed = baseDirectory.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// 在平台目录下建 `basic_art` 子目录；建不出来返回 null（结论是没有封面）。
  static String? _ensureDirectory(String base) {
    final String path = _join(base, 'basic_art');
    try {
      final Directory dir = Directory(path);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
    } on FileSystemException {
      return null;
    }
    return path;
  }

  String? _cachedPath(String dir, String key) {
    final String path = _pathOf(dir, key);
    final File file = File(path);
    if (!file.existsSync()) {
      return null;
    }
    if (file.lengthSync() <= 0) {
      // 上次写到一半就断了：删掉重来，别把 0 字节当封面。
      try {
        file.deleteSync();
      } on FileSystemException {
        // 删不掉也无所谓：下面会重新抓。
      }
      return null;
    }
    try {
      file.setLastModifiedSync(DateTime.now());
    } on FileSystemException {
      // 时间戳更新失败只影响淘汰顺序，不影响正确性。
    }
    return path;
  }

  Future<String?> _fetch(String url, String key, String baseDirectory) async {
    final String? dir = _ensureDirectory(baseDirectory);
    if (dir == null) {
      return null;
    }
    final String path = _pathOf(dir, key);
    final String tempPath = '$path.part';
    try {
      final HttpClient http = client ?? (_ownClient ??= HttpClient());
      http.connectionTimeout = timeout;
      final HttpClientRequest request =
          await http.getUrl(Uri.parse(url)).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'image/*');
      // 网易云 CDN 对 `Dart/x.y (dart:io)` 这个默认 UA 直接回 403
      // （实测同一张图带默认 UA 是 403/146 字节，换成任意自定义 UA 就是 200），
      // 而 Dart 的 HttpClient 默认就带它 ⇒ 必须显式覆盖，否则封面全被拒。
      request.headers.set(HttpHeaders.userAgentHeader, kBasicArtUserAgent);
      final HttpClientResponse response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        // 失败状态不需要响应体：取消订阅立刻释放连接与 active 槽。
        // 旧实现 `await response.drain()` 会一直等响应体读完——半开/慢速 CDN
        // 能让 4 个 active 槽全部被 404 永久占住，后续封面再也排不上。
        await _discard(response);
        return null;
      }
      final int declared = response.contentLength;
      if (declared > maxEntryBytes) {
        await _discard(response);
        return null;
      }
      // 有界读自己带超时并在超时/超限/错误时取消订阅：
      // `.timeout()` 只结束结果 Future，底层流会继续被读（半开流永不结束）。
      final Uint8List bytes = await _readBounded(response);
      if (bytes.isEmpty) {
        return null;
      }
      // 原子落盘：先写 .part 再 rename，任何时刻都不会有"半个封面"被读到。
      final File temp = File(tempPath);
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(path);
      try {
        _prune(dir, keep: path);
      } on Object {
        // 淘汰是容量维护，不是这次抓取的一部分：文件已经原子落好盘，
        // 淘汰自己抛错不能把封面结论改成"没有"。
      }
      return path;
    } on Object {
      try {
        final File temp = File(tempPath);
        if (temp.existsSync()) {
          temp.deleteSync();
        }
      } on FileSystemException {
        // 清临时文件失败不该改变"这次没有封面"的结论。
      }
      return null;
    }
  }

  /// 立刻放弃一个不需要的响应体：取消订阅即关闭连接（不等待 EOF）。
  static Future<void> _discard(HttpClientResponse response) async {
    try {
      final StreamSubscription<List<int>> subscription =
          response.listen(null, onError: (Object _) {});
      await subscription.cancel();
    } on Object {
      // 连接可能已经断了：放弃响应体本来就没有可失败的结论。
    }
  }

  /// 有界读取响应体：显式订阅 + 定时器，超时/超限/出错都必须取消底层订阅。
  ///
  /// 只把 `.timeout()` 套在 `await for` 上是不够的：Future 被超时结束之后，
  /// 那个 `await for` 的 subscription 仍然挂在流上，半开响应会一直占着连接
  /// 和调度槽；而且 `HttpClientResponse` 只有在订阅被取消时才会真正关闭。
  Future<Uint8List> _readBounded(HttpClientResponse response) {
    final Completer<Uint8List> done = Completer<Uint8List>();
    final BytesBuilder builder = BytesBuilder(copy: false);
    StreamSubscription<List<int>>? subscription;
    Timer? timer;
    bool finished = false;

    void finish(Uint8List bytes) {
      if (finished) {
        return;
      }
      finished = true;
      timer?.cancel();
      timer = null;
      final StreamSubscription<List<int>>? current = subscription;
      subscription = null;
      if (current != null) {
        unawaited(current.cancel().catchError((Object _) {}));
      }
      if (!done.isCompleted) {
        done.complete(bytes);
      }
    }

    timer = Timer(timeout, () => finish(Uint8List(0)));
    try {
      subscription = response.listen(
        (List<int> chunk) {
          if (finished) {
            return;
          }
          builder.add(chunk);
          if (builder.length > maxEntryBytes) {
            // 声明长度不可信时用实际字节兜底：超限就立刻停止读。
            finish(Uint8List(0));
          }
        },
        onError: (Object _) => finish(Uint8List(0)),
        onDone: () {
          if (finished) {
            return;
          }
          if (builder.length > maxEntryBytes) {
            finish(Uint8List(0));
            return;
          }
          finish(builder.takeBytes());
        },
        cancelOnError: true,
      );
    } on Object {
      finish(Uint8List(0));
    }
    return done.future;
  }

  /// 按最后使用时间淘汰：条目数超限或总量超限时从最旧的开始删。
  /// [keep] 是刚写入的那条，任何情况下都不删。
  void _prune(String dirPath, {String? keep}) {
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(dirPath).listSync();
    } on FileSystemException {
      return;
    }
    final List<File> files = <File>[];
    for (final FileSystemEntity entity in entries) {
      if (entity is File && entity.path.endsWith('.img')) {
        files.add(entity);
      }
    }
    if (files.length <= maxEntries) {
      int total = 0;
      for (final File file in files) {
        total += _sizeOf(file);
      }
      if (total <= maxTotalBytes) {
        return;
      }
    }
    files.sort((File a, File b) {
      final int byTime = _modifiedOf(a).compareTo(_modifiedOf(b));
      if (byTime != 0) {
        return byTime;
      }
      return a.path.compareTo(b.path);
    });
    int total = 0;
    for (final File file in files) {
      total += _sizeOf(file);
    }
    int count = files.length;
    for (final File file in files) {
      if (count <= maxEntries && total <= maxTotalBytes) {
        break;
      }
      if (keep != null && file.path == keep) {
        continue;
      }
      final int size = _sizeOf(file);
      try {
        file.deleteSync();
        count--;
        total -= size;
      } on FileSystemException {
        // 删不掉就跳过，下一次再试，不因此丢掉刚拿到的封面。
      }
    }
  }

  /// 条目大小：读不到的条目按 0 计（它要么刚被并发删掉，要么无权访问——
  /// 这两种情况下"少算一个字节"都比让整个淘汰流程抛错更接近真相）。
  static int _sizeOf(File file) {
    try {
      return file.lengthSync();
    } on FileSystemException {
      return 0;
    }
  }

  /// 条目时间戳：读不到就给 epoch，排序时自然排在最前（=最先被淘汰）。
  static DateTime _modifiedOf(File file) {
    try {
      return file.lastModifiedSync();
    } on FileSystemException {
      return DateTime.fromMillisecondsSinceEpoch(0);
    }
  }

  String _pathOf(String dir, String key) => _join(dir, '$key.img');


  static String _join(String base, String leaf) {
    if (base.isEmpty) {
      return leaf;
    }
    final String trimmed =
        base.endsWith(Platform.pathSeparator) || base.endsWith('/')
            ? base.substring(0, base.length - 1)
            : base;
    return '$trimmed${Platform.pathSeparator}$leaf';
  }

  /// 文件名只由 URL 派生（FNV-1a 64），不引入 crypto 依赖，也不需要跨平台稳定
  /// 的 Dart hashCode（后者只保证进程内一致）。
  static String _keyOf(String url) {
    final List<int> bytes = utf8.encode(url);
    int hash = 0xcbf29ce484222325;
    for (final int byte in bytes) {
      hash ^= byte;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    final String hex = hash.toRadixString(16);
    return 'art-${hex.padLeft(16, '0')}';
  }
}

/// 一个 URL 的请求记录：排队、在飞、完成都共用同一个 Completer。
class _ArtRequest {
  _ArtRequest({
    required this.url,
    required this.key,
    required this.baseDirectory,
    required this.priority,
  });

  final String url;
  final String key;
  final String baseDirectory;
  BasicArtRequestPriority priority;
  final Completer<String?> completer = Completer<String?>();
  bool active = false;
  bool done = false;
}
