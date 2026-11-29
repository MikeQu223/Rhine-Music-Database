// ART-WORKER-CORE · 封面 I/O worker 内核的调度/队列/磁盘契约。
//
// 内核是纯 Dart（不碰 Flutter UI）：HTTP 抓取、落盘、淘汰、读字节都在这里，
// 主 isolate 只负责平台目录解析与 `ui.Image` 解码。本文件用可闸门的假
// `HttpClient`（不触网）验证：
//  * 同一 URL 合并成一次抓取；
//  * 同时在飞不超过 4 个，visible 优先于排队的 prefetch；
//  * `promote` 把排队中的 prefetch 提成 visible，对在飞/不存在是 no-op；
//  * 队列 64 槽满时 prefetch 先被挤出；全是 visible 时新请求排队等待容量，永不丢；
//  * close 把排队/等待中的请求以 null 收尾，注入的 client 不被内核关闭；
//  * 读字节以 `TransferableTypedData` 返回原始内容；
//  * 声明长度上限、空响应、失败状态、超时、原子 rename 与 LRU 上限。

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_art_cache_worker.dart';

/// 让排队的微任务/零延迟 Future 走完。
Future<void> _settle() async {
  for (int i = 0; i < 12; i += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// 等某个 URL 的请求真的发出（假 client 登记了闸门），并返回该闸门。
Future<Completer<_FakeReply>> _gateFor(_FakeClient client, String url,
    [int nth = 0]) async {
  for (int i = 0; i < 300; i += 1) {
    final List<Completer<_FakeReply>> list = client.gatesFor(url);
    if (list.length > nth) {
      return list[nth];
    }
    await Future<void>.delayed(Duration.zero);
  }
  throw StateError('封面请求没有发出：$url（已请求 ${client.requested.join(', ')}）');
}

/// 写入完成后的缓存目录（内核会在 base 下自己建 `basic_art`）。
Directory _artDir(Directory base) =>
    Directory('${base.path}${Platform.pathSeparator}basic_art');

List<File> _imgFiles(Directory base) {
  final Directory dir = _artDir(base);
  if (!dir.existsSync()) {
    return const <File>[];
  }
  return dir
      .listSync()
      .whereType<File>()
      .where((File file) => file.path.endsWith('.img'))
      .toList(growable: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  final List<BasicArtCacheWorkerCore> cores = <BasicArtCacheWorkerCore>[];

  BasicArtCacheWorkerCore makeCore({
    HttpClient? client,
    int? maxActive,
    int? maxQueued,
    int? maxEntries,
    Duration timeout = const Duration(seconds: 12),
  }) {
    final BasicArtCacheWorkerCore core = BasicArtCacheWorkerCore(
      client: client,
      maxActiveRequests: maxActive ?? kBasicArtMaxActiveRequests,
      maxQueuedRequests: maxQueued ?? kBasicArtMaxQueuedRequests,
      maxEntries: maxEntries ?? kBasicArtMaxEntries,
      timeout: timeout,
    );
    cores.add(core);
    return core;
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('art_worker_core');
    cores.clear();
  });

  tearDown(() async {
    for (final BasicArtCacheWorkerCore core in List<BasicArtCacheWorkerCore>.of(cores)) {
      await core.close();
    }
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('调度上限常量是 4 个在飞 / 64 个排队', () {
    expect(kBasicArtMaxActiveRequests, 4);
    expect(kBasicArtMaxQueuedRequests, 64);
    expect(kBasicArtMaxEntries, 16);
    expect(kBasicArtMaxEntryBytes, 4 * 1024 * 1024);
    expect(kBasicArtMaxTotalBytes, 16 * 1024 * 1024);
  });

  test('同一 URL 的 visible 与 prefetch 请求合并成一次抓取', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    const String url = 'https://cover.test/same.png';
    final Future<String?> visible = core.localPath(url,
        baseDirectory: tempDir.path,
        priority: BasicArtRequestPriority.visible);
    final Future<String?> prefetch = core.localPath(url,
        baseDirectory: tempDir.path,
        priority: BasicArtRequestPriority.prefetch);
    await _settle();
    expect(client.requested.where((String item) => item == url).length, 1,
        reason: '同一 URL 只允许一次真实抓取');
    final Completer<_FakeReply> gate = await _gateFor(client, url);
    gate.complete(const _FakeReply(<int>[1, 2, 3]));
    final String? first = await visible;
    final String? second = await prefetch;
    expect(first, isNotNull);
    expect(second, first, reason: '两个调用方共享同一个结果');
    expect(File(first!).existsSync(), isTrue);
    expect(File(first).readAsBytesSync(), <int>[1, 2, 3]);
  });

  test('同时在飞不超过 4 个，后来的排队等待', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    final List<String> urls = <String>[
      for (int i = 0; i < 8; i += 1) 'https://cover.test/active$i.png',
    ];
    final List<Future<String?>> futures = <Future<String?>>[
      for (final String url in urls)
        core.localPath(url,
            baseDirectory: tempDir.path,
            priority: BasicArtRequestPriority.prefetch),
    ];
    await _settle();
    expect(client.requested.length, 4, reason: '同时最多 4 个在飞');
    (await _gateFor(client, urls[0])).complete(const _FakeReply(<int>[1]));
    await _settle();
    expect(client.requested.length, 5, reason: '完成一个才允许启动下一个');
    expect(client.requested.last, urls[4], reason: '同优先级按到达顺序排队');
    expect(futures.length, 8);
  });

  test('visible 请求插队到排队的 prefetch 之前', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    final List<String> blockers = <String>[
      for (int i = 0; i < 4; i += 1) 'https://cover.test/block$i.png',
    ];
    for (final String url in blockers) {
      core.localPath(url,
          baseDirectory: tempDir.path, priority: BasicArtRequestPriority.prefetch);
    }
    for (int i = 0; i < 3; i += 1) {
      core.localPath('https://cover.test/queued$i.png',
          baseDirectory: tempDir.path,
          priority: BasicArtRequestPriority.prefetch);
    }
    core.localPath('https://cover.test/wants-visible.png',
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    await _settle();
    expect(client.requested.length, 4);
    (await _gateFor(client, blockers[0])).complete(const _FakeReply(<int>[1]));
    await _settle();
    expect(client.requested.length, 5);
    expect(client.requested.last, 'https://cover.test/wants-visible.png',
        reason: '可见请求必须优先于先到达的 prefetch');
  });

  test('promote 把排队中的 prefetch 提成 visible；对在飞/不存在是 no-op', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    final List<String> blockers = <String>[
      for (int i = 0; i < 4; i += 1) 'https://cover.test/pblock$i.png',
    ];
    for (final String url in blockers) {
      core.localPath(url,
          baseDirectory: tempDir.path, priority: BasicArtRequestPriority.prefetch);
    }
    const String promoted = 'https://cover.test/promote-me.png';
    core.localPath(promoted,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.prefetch);
    core.localPath('https://cover.test/prefetch-first.png',
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.prefetch);
    await _settle();
    expect(client.requested.length, 4);

    core.promote(promoted);
    // 对已经在飞的、和根本不存在的 URL 调用 promote 不得抛错，也不得改变调度。
    core.promote(blockers[0]);
    core.promote('https://cover.test/never-requested.png');

    (await _gateFor(client, blockers[0])).complete(const _FakeReply(<int>[1]));
    await _settle();
    expect(client.requested.length, 5);
    expect(client.requested.last, promoted,
        reason: '被提权的请求必须插到先到的 prefetch 前面');
  });

  test('队列 64 槽满时，新 visible 请求先挤掉一个排队 prefetch', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    for (int i = 0; i < 4; i += 1) {
      core.localPath('https://cover.test/evict-active$i.png',
          baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    }
    final List<Future<String?>> queued = <Future<String?>>[
      for (int i = 0; i < kBasicArtMaxQueuedRequests; i += 1)
        core.localPath('https://cover.test/evict-queued$i.png',
            baseDirectory: tempDir.path,
            priority: BasicArtRequestPriority.prefetch),
    ];
    // 被挤出的 prefetch 以 null 收尾：在所有排队请求里数 null。
    final List<String?> queuedResults = <String?>[];
    for (final Future<String?> future in queued) {
      unawaited(future.then((String? value) => queuedResults.add(value)));
    }
    core.localPath('https://cover.test/evict-visible.png',
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    await _settle();
    expect(client.requested.length, 4, reason: '队列满不改变在飞上限');
    expect(queuedResults, <String?>[null],
        reason: '队列满时最旧的一个排队 prefetch 被挤出，恰好一条以 null 收尾');
  });

  test('队列全是 visible 时，新 visible 请求等待容量而不被丢弃', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client, maxActive: 1, maxQueued: 1);
    const String firstUrl = 'https://cover.test/wait-first.png';
    const String secondUrl = 'https://cover.test/wait-second.png';
    const String thirdUrl = 'https://cover.test/wait-third.png';
    final Future<String?> first = core.localPath(firstUrl,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    final Future<String?> second = core.localPath(secondUrl,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    final Future<String?> third = core.localPath(thirdUrl,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    await _settle();
    expect(client.requested.length, 1);

    bool secondDone = false;
    bool thirdDone = false;
    unawaited(second.then((String? _) => secondDone = true));
    unawaited(third.then((String? _) => thirdDone = true));
    await _settle();
    expect(secondDone, isFalse, reason: '队列里的 visible 还在等，不是失败');
    expect(thirdDone, isFalse, reason: '超出队列容量的 visible 必须挂起等待，不得丢弃');

    (await _gateFor(client, firstUrl)).complete(const _FakeReply(<int>[4]));
    await _settle();
    expect(client.requested.length, 2);
    expect(await first, isNotNull);

    (await _gateFor(client, secondUrl)).complete(const _FakeReply(<int>[5]));
    await _settle();
    expect(client.requested.length, 3);
    expect(await second, isNotNull);

    (await _gateFor(client, thirdUrl)).complete(const _FakeReply(<int>[6]));
    expect(await third, isNotNull);
    expect(File((await third)!).readAsBytesSync(), <int>[6]);
  });

  test('close 把排队与等待中的请求以 null 收尾，且不关闭注入的 client', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client, maxActive: 1, maxQueued: 1);
    final Future<String?> first = core.localPath('https://cover.test/close-first.png',
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    final Future<String?> second = core.localPath('https://cover.test/close-second.png',
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    final Future<String?> third = core.localPath('https://cover.test/close-third.png',
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    await _settle();
    expect(client.requested.length, 1);

    await core.close();
    expect(await second, isNull);
    expect(await third, isNull);
    expect(await first, isNull, reason: 'close 之后在飞请求的结果不再发布');
    expect(client.closeForceCount, 0, reason: '注入的 fake client 归测试自己管');
    expect(
        await core.localPath('https://cover.test/after-close.png',
            baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible),
        isNull,
        reason: 'close 之后的请求直接 null');
    await core.close();
  });

  test('readBytes 以 TransferableTypedData 返回缓存文件原始字节', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    const String url = 'https://cover.test/read.png';
    final Future<String?> pending = core.localPath(url,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    (await _gateFor(client, url))
        .complete(const _FakeReply(<int>[9, 8, 7, 6]));
    final String? path = await pending;
    expect(path, isNotNull);
    final TransferableTypedData? data = await core.readBytes(path!);
    expect(data!.materialize().asUint8List(), <int>[9, 8, 7, 6]);
    expect(await core.readBytes('${tempDir.path}/basic_art/missing.img'), isNull);
    expect(await core.readBytes(_artDir(tempDir).path), isNull,
        reason: '目录不是文件：返回 null 而不是抛');
  });

  test('声明长度超过单条上限：丢弃并留下 null', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    const String url = 'https://cover.test/too-long.png';
    final Future<String?> pending = core.localPath(url,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    (await _gateFor(client, url)).complete(_FakeReply(<int>[1, 2, 3],
        declaredLength: kBasicArtMaxEntryBytes + 1));
    expect(await pending, isNull);
    expect(_imgFiles(tempDir), isEmpty, reason: '超限响应不得留下文件');
  });

  test('空响应 / 失败状态都返回 null 且不落盘', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    const String emptyUrl = 'https://cover.test/empty.png';
    final Future<String?> empty = core.localPath(emptyUrl,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    (await _gateFor(client, emptyUrl)).complete(const _FakeReply(<int>[]));
    expect(await empty, isNull);

    const String badUrl = 'https://cover.test/bad-status.png';
    final Future<String?> bad = core.localPath(badUrl,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    (await _gateFor(client, badUrl))
        .complete(const _FakeReply(<int>[1, 2], statusCode: 404));
    expect(await bad, isNull);
    expect(_imgFiles(tempDir), isEmpty);
  });

  test('超时返回 null，不把半个文件留下', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core =
        makeCore(client: client, timeout: const Duration(milliseconds: 60));
    const String url = 'https://cover.test/hangs.png';
    final Future<String?> pending = core.localPath(url,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    await _gateFor(client, url); // 请求发出了，但永不回包
    expect(await pending, isNull);
    await _settle();
    expect(_imgFiles(tempDir), isEmpty);
  });

  test('成功落盘是原子的：只有 .img、没有 .part，内容是原字节', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    const String url = 'https://cover.test/atomic.png';
    final Future<String?> pending = core.localPath(url,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    (await _gateFor(client, url)).complete(const _FakeReply(<int>[3, 1, 4, 1, 5]));
    final String? path = await pending;
    expect(path, endsWith('.img'));
    expect(File(path!).readAsBytesSync(), <int>[3, 1, 4, 1, 5]);
    final Directory dir = _artDir(tempDir);
    expect(
        dir.listSync().whereType<File>().where((File f) => f.path.endsWith('.part')),
        isEmpty,
        reason: '先写 .part 再 rename，成功后不得残留临时文件');
  });

  test('条目数超上限按最后使用时间淘汰，刚写入的那条永不删', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client, maxEntries: 2);
    final List<String> urls = <String>[
      'https://cover.test/lru-1.png',
      'https://cover.test/lru-2.png',
      'https://cover.test/lru-3.png',
    ];
    for (final String url in urls) {
      final Future<String?> pending = core.localPath(url,
          baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
      (await _gateFor(client, url)).complete(const _FakeReply(<int>[1, 2]));
      expect(await pending, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 4));
    }
    final List<File> files = _imgFiles(tempDir);
    expect(files.length, 2, reason: '上限 2 条：写入第三条后旧的必须被淘汰');
    final Future<String?> refreshed = core.localPath(urls.last,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    expect(await refreshed, isNotNull);
    expect(_imgFiles(tempDir).length, 2,
        reason: '命中已有条目不会新增文件');
  });

  test('缓存命中不再发请求，并刷新使用时间', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    const String url = 'https://cover.test/hit.png';
    final Future<String?> pending = core.localPath(url,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    (await _gateFor(client, url)).complete(const _FakeReply(<int>[1]));
    final String? path = await pending;
    expect(path, isNotNull);
    final Future<String?> again = core.localPath(url,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.prefetch);
    expect(await again, path);
    expect(client.requested.where((String item) => item == url).length, 1,
        reason: '已落盘的封面直接命中，不再发第二次请求');
  });

  test('可见与预取共享同一份在飞结果（预取不会重复抓取）', () async {
    final _FakeClient client = _FakeClient();
    final BasicArtCacheWorkerCore core = makeCore(client: client);
    const String url = 'https://cover.test/shared.png';
    final Future<String?> prefetch = core.localPath(url,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.prefetch);
    final Future<String?> visible = core.localPath(url,
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    await _settle();
    expect(client.requested.length, 1);
    final Completer<_FakeReply> gate = await _gateFor(client, url);
    gate.complete(const _FakeReply(<int>[2, 2]));
    expect(await prefetch, await visible);
  });
}

// ---------------------------------------------------------------------------
// 可闸门的假 HttpClient：不触网，每次请求一个闸门，测试决定何时/如何回包。
// ---------------------------------------------------------------------------

class _FakeReply {
  const _FakeReply(this.body, {this.statusCode = 200, this.declaredLength});

  final List<int> body;
  final int statusCode;
  final int? declaredLength;
}

class _FakeHeaders implements HttpHeaders {
  final Map<String, String> values = <String, String>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = '$value';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this.uri, this._gate);

  final Completer<_FakeReply> _gate;

  @override
  final Uri uri;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  Future<HttpClientResponse> close() async =>
      _FakeResponse(await _gate.future);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeResponse implements HttpClientResponse {
  _FakeResponse(this._reply);

  final _FakeReply _reply;

  @override
  int get statusCode => _reply.statusCode;

  @override
  int get contentLength => _reply.declaredLength ?? _reply.body.length;

  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    return Stream<List<int>>.value(_reply.body).listen(onData,
        onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  @override
  Future<E> drain<E>([E? futureValue]) async => futureValue as E;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeClient implements HttpClient {
  final Map<String, List<Completer<_FakeReply>>> _gates =
      <String, List<Completer<_FakeReply>>>{};
  final List<String> requested = <String>[];
  int closeForceCount = 0;

  List<Completer<_FakeReply>> gatesFor(String url) =>
      _gates.putIfAbsent(url, () => <Completer<_FakeReply>>[]);

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final String key = url.toString();
    requested.add(key);
    final Completer<_FakeReply> gate = Completer<_FakeReply>();
    gatesFor(key).add(gate);
    return _FakeRequest(url, gate);
  }

  @override
  void close({bool force = false}) {
    closeForceCount += 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
