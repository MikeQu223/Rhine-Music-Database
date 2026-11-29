// ART-WORKER-PROXY · 长活 worker isolate 的往返与优先级提权。
//
// 三层各守一段契约：
//  * `BasicArtCache` 默认构造在第一次请求时**懒启动**一个长期存活的 worker
//    isolate，URL 与平台目录过线，缓存文件由 worker 侧落盘；
//  * 字节以 `TransferableTypedData` 回到主 isolate，解码留给 `BasicCoverImages`；
//  * `BasicCoverImages.prime` 以 prefetch 优先级排队，`imageFor` 命中在飞集合时
//    调 `promote`，把相邻行预热的那条提成 visible，且不重复发起抓取。
//
// 第二条用可闸门替身 worker 证明（真 isolate 的优先级只能靠行为时序观察，
// 而这里的断言点本来就是"谁提了权、发了几次请求"）。

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_art_cache.dart';
import 'package:rhine_music_database/basic/basic_cover_images.dart';

/// 让排队的微任务/零延迟 Future 走完。
Future<void> _settle() async {
  for (int i = 0; i < 12; i += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _RecordingWorker implements BasicArtCacheWorker {
  int localPathCalls = 0;
  final List<BasicArtRequestPriority> priorities = <BasicArtRequestPriority>[];
  final List<String> promotedUrls = <String>[];
  bool closed = false;
  Completer<String?>? _held;

  @override
  Future<String?> localPath(
    String url, {
    required String? baseDirectory,
    required BasicArtRequestPriority priority,
  }) {
    localPathCalls += 1;
    priorities.add(priority);
    final Completer<String?> held = Completer<String?>();
    _held = held;
    return held.future;
  }

  @override
  Future<TransferableTypedData?> readBytes(String path) async => null;

  @override
  void promote(String url) {
    promotedUrls.add(url);
  }

  @override
  Future<void> close() async {
    closed = true;
    final Completer<String?>? held = _held;
    _held = null;
    if (held != null && !held.isCompleted) {
      held.complete(null);
    }
  }
}

/// 主动记录 facade 是否真的把目录解析过一次（主 isolate 的责任）。
class _CountingDirectory {
  _CountingDirectory(this._dir);

  final Directory _dir;
  int calls = 0;

  Future<String?> call() async {
    calls += 1;
    return _dir.path;
  }
}

/// 闸门式目录回调：并发首次请求会一起卡在这里，方便数"到底回调了几次"。
class _GatedDirectory {
  _GatedDirectory(this._dir);

  final Directory _dir;
  int calls = 0;
  final Completer<void> _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) {
      _gate.complete();
    }
  }

  Future<String?> call() async {
    calls += 1;
    await _gate.future;
    return _dir.path;
  }
}

/// 立刻返回 null 的 worker：把观察点全部留给目录解析，不掺抓取时序。
class _ImmediateWorker implements BasicArtCacheWorker {
  int localPathCalls = 0;
  bool closed = false;

  @override
  Future<String?> localPath(
    String url, {
    required String? baseDirectory,
    required BasicArtRequestPriority priority,
  }) async {
    localPathCalls += 1;
    return null;
  }

  @override
  Future<TransferableTypedData?> readBytes(String path) async => null;

  @override
  void promote(String url) {}

  @override
  Future<void> close() async {
    closed = true;
  }
}

/// 前 N 次返回 null、之后给出一个不存在的路径的 worker：
/// 模拟"prefetch 被队列挤出返回 null"以及随后的重试。
class _FlakyWorker implements BasicArtCacheWorker {
  _FlakyWorker(this.nullResults);

  final int nullResults;
  int localPathCalls = 0;
  final List<BasicArtRequestPriority> priorities = <BasicArtRequestPriority>[];

  @override
  Future<String?> localPath(
    String url, {
    required String? baseDirectory,
    required BasicArtRequestPriority priority,
  }) async {
    localPathCalls += 1;
    priorities.add(priority);
    if (localPathCalls <= nullResults) {
      return null;
    }
    return '/nonexistent/basic_art/cover.img';
  }

  @override
  Future<TransferableTypedData?> readBytes(String path) async => null;

  @override
  void promote(String url) {}

  @override
  Future<void> close() async {}
}

/// 计数式 worker 工厂：证明并发冷启动只启动一次 worker。
class _CountingWorkerFactory {
  _CountingWorkerFactory(this.worker);

  final BasicArtCacheWorker worker;
  int calls = 0;

  Future<BasicArtCacheWorker?> call() async {
    calls += 1;
    // 让出一次事件循环，模拟真实的 `Isolate.spawn` 异步启动窗口。
    await Future<void>.delayed(Duration.zero);
    return worker;
  }
}

/// 启动被闸门卡住的工厂：用于验证 close 与启动竞争时不泄漏 worker。
class _GatedWorkerFactory {
  _GatedWorkerFactory(this.worker);

  final BasicArtCacheWorker worker;
  int calls = 0;
  final Completer<void> _gate = Completer<void>();

  void release() {
    if (!_gate.isCompleted) {
      _gate.complete();
    }
  }

  Future<BasicArtCacheWorker?> call() async {
    calls += 1;
    await _gate.future;
    return worker;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late HttpServer server;
  final List<int> bytes = <int>[1, 2, 3, 4];

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('art_worker_proxy');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest request) async {
      if (request.uri.path.endsWith('missing.jpg')) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      request.response.add(bytes);
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  String urlFor(String name) => 'http://127.0.0.1:${server.port}/$name';

  test('真 isolate 往返：落盘 → readBytes 字节一致 → close 之后不再接单', () async {
    final BasicArtCache cache = BasicArtCache(directory: () async => tempDir.path);
    addTearDown(cache.close);
    final String url = urlFor('cover.jpg');
    final String? path = await cache.localPath(url);
    expect(path, isNotNull, reason: '真 isolate 必须把 URL 落成文件');
    expect(File(path!).existsSync(), isTrue);
    expect(path, startsWith('${tempDir.path}${Platform.pathSeparator}basic_art'));
    expect(path, endsWith('.img'));
    expect(cache.activeDirectory, tempDir.path,
        reason: 'activeDirectory 是主 isolate 解析出的平台目录，basic_art 由 worker 建');

    final TransferableTypedData? transferred = await cache.readBytes(path);
    expect(transferred, isNotNull);
    expect(transferred!.materialize().asUint8List(), bytes);

    // 第二次问同一 URL：命中缓存文件，仍返回同一路径。
    expect(await cache.localPath(url), path);
    expect(cache.generation, 0);
    cache.beginGeneration();
    expect(cache.generation, 1);

    await cache.close();
    expect(await cache.localPath(url), isNull, reason: 'close 之后必须立刻拒绝新请求');
    await cache.close();
  });

  test('404 过 worker 也如实返回 null，不抛', () async {
    final BasicArtCache cache = BasicArtCache(directory: () async => tempDir.path);
    addTearDown(cache.close);
    expect(await cache.localPath(urlFor('missing.jpg')), isNull);
  });

  test('没有可写目录：worker 收到 null 基目录，结论是没有封面', () async {
    final BasicArtCache cache = BasicArtCache(directory: () async => null);
    addTearDown(cache.close);
    expect(await cache.localPath(urlFor('cover.jpg')), isNull);
    expect(cache.activeDirectory, isNull);
  });

  test('注入 worker：预取排队 + 可见请求提权，不重复发起抓取', () async {
    final _RecordingWorker worker = _RecordingWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: () async => tempDir.path,
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    addTearDown(() async {
      covers.dispose();
      await cache.close();
    });
    const String url = 'https://cover.test/prefetch.png';

    covers.prime(<String>[url]);
    await _settle();
    expect(worker.localPathCalls, 1, reason: '预取先按 prefetch 排一次');
    expect(worker.priorities, <BasicArtRequestPriority>[
      BasicArtRequestPriority.prefetch,
    ]);
    expect(covers.imageFor(url), isNull, reason: '这一帧还没像素，画空槽');
    expect(worker.promotedUrls, <String>[url],
        reason: 'imageFor 命中在飞集合时必须提权，而不是再发一次请求');
    expect(worker.localPathCalls, 1, reason: '提权不得产生第二次抓取');

    // 可见请求命中同一个在飞 URL：facade 只共享 future（不再发起抓取），
    // 且那次提权已经把它标成 visible，不会重复提权。
    final Future<String?> again =
        cache.localPath(url, priority: BasicArtRequestPriority.visible);
    expect(worker.promotedUrls, <String>[url]);
    expect(worker.localPathCalls, 1,
        reason: 'facade 必须合并同一 URL 的并发请求');

    // 先释放 UI 层，再关缓存：顺序反了的话，`_load` 会在缓存已经关闭之后才拿到
    // null 路径并落进"没有封面"的分支，输出一条其实并不存在的 decode 失败噪声。
    covers.dispose();
    await cache.close();
    expect(worker.closed, isTrue);
    expect(await again, isNull, reason: 'close 必须释放挂起的等待者');
  });

  test('排队的预取被可见请求提权（facade 层）', () async {
    final _RecordingWorker worker = _RecordingWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: () async => tempDir.path,
      worker: worker,
    );
    addTearDown(cache.close);
    const String url = 'https://cover.test/queue-promote.png';
    final Future<String?> prefetch =
        cache.localPath(url, priority: BasicArtRequestPriority.prefetch);
    await _settle();
    expect(worker.priorities, <BasicArtRequestPriority>[
      BasicArtRequestPriority.prefetch,
    ]);
    final Future<String?> visible = cache.localPath(url);
    await _settle();
    expect(worker.promotedUrls, <String>[url],
        reason: '可见请求必须把排队的预取提权，而不是再排一次');
    expect(worker.localPathCalls, 1);
    await cache.close();
    expect(await prefetch, isNull);
    expect(await visible, isNull);
  });

  test('主 isolate 只解析一次平台目录，之后复用', () async {
    final _CountingDirectory directory = _CountingDirectory(tempDir);
    final BasicArtCache cache = BasicArtCache(directory: directory.call);
    addTearDown(cache.close);
    expect(await cache.localPath(urlFor('one.jpg')), isNotNull);
    expect(await cache.localPath(urlFor('two.jpg')), isNotNull);
    expect(directory.calls, 1, reason: '目录解析成功后就缓存，不再重复回调平台');
  });

  test('并发冷启动：不同 URL 首次请求共用一次目录解析', () async {
    final _GatedDirectory directory = _GatedDirectory(tempDir);
    final _ImmediateWorker worker = _ImmediateWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: directory.call,
      worker: worker,
    );
    addTearDown(cache.close);
    // 三个不同 URL 同时发起首次请求；目录回调被闸门卡住，让三个都真正进入
    // "还没有目录"的那一帧。
    final List<Future<String?>> pending = <Future<String?>>[
      cache.localPath('https://cover.test/a.jpg'),
      cache.localPath('https://cover.test/b.jpg'),
      cache.localPath('https://cover.test/c.jpg'),
    ];
    await _settle();
    expect(directory.calls, 1,
        reason: '并发首次请求必须共享同一次平台目录回调');
    directory.release();
    expect(await Future.wait(pending), <String?>[null, null, null]);
    expect(worker.localPathCalls, 3, reason: '目录单飞不合并不同 URL 的抓取');
    expect(directory.calls, 1);
  });

  test('worker 启动单飞：并发冷启动只启动一个 worker', () async {
    final _CountingDirectory directory = _CountingDirectory(tempDir);
    final _ImmediateWorker worker = _ImmediateWorker();
    final _CountingWorkerFactory factory = _CountingWorkerFactory(worker);
    final BasicArtCache cache = BasicArtCache(
      directory: directory.call,
      workerFactory: factory.call,
    );
    addTearDown(cache.close);
    final List<Future<String?>> pending = <Future<String?>>[
      cache.localPath('https://cover.test/a.jpg'),
      cache.localPath('https://cover.test/b.jpg'),
      cache.localPath('https://cover.test/c.jpg'),
    ];
    expect(await Future.wait(pending), <String?>[null, null, null]);
    expect(factory.calls, 1,
        reason: '三个并发首次请求必须共享同一次 worker 启动');
    expect(worker.localPathCalls, 3, reason: '单飞只合并启动，不合并不同 URL');
    expect(directory.calls, 1);
    await cache.close();
    expect(worker.closed, isTrue, reason: 'close 必须关掉共享启动出来的 worker');
  });

  test('close 与启动竞争：启动出来的 worker 必须被关掉，不泄漏 isolate', () async {
    final _CountingDirectory directory = _CountingDirectory(tempDir);
    final _ImmediateWorker worker = _ImmediateWorker();
    final _GatedWorkerFactory factory = _GatedWorkerFactory(worker);
    final BasicArtCache cache = BasicArtCache(
      directory: directory.call,
      workerFactory: factory.call,
    );
    final Future<String?> pending = cache.localPath(urlFor('race.jpg'));
    await _settle();
    expect(factory.calls, 1, reason: '请求已经进入启动阶段');
    await cache.close();
    factory.release();
    expect(await pending, isNull, reason: 'close 之后迟到结果必须是 null');
    expect(worker.closed, isTrue, reason: 'close 期间启动出来的 worker 也要关掉');
    expect(directory.calls, 0, reason: 'close 之后不再解析平台目录');
  });

  test('冷启动竞态：预取在 boot 期间被提权，worker 首次收到的是 visible', () async {
    final _RecordingWorker worker = _RecordingWorker();
    final _GatedWorkerFactory factory = _GatedWorkerFactory(worker);
    final BasicArtCache cache = BasicArtCache(
      directory: () async => tempDir.path,
      workerFactory: factory.call,
    );
    addTearDown(cache.close);
    const String url = 'https://cover.test/cold-start-promote.png';

    final Future<String?> prefetch =
        cache.localPath(url, priority: BasicArtRequestPriority.prefetch);
    await _settle();
    expect(factory.calls, 1,
        reason: '预取已经进入 worker 启动阶段，但 worker 还没就绪');
    // 这一帧真的要画它了：此时 `_startedWorker`/`_worker` 都还是 null，
    // promote 只能记在门面里，跨不过 isolate 边界。
    final Future<String?> visible = cache.localPath(url);
    await _settle();
    expect(worker.priorities, isEmpty, reason: 'worker 还没就绪，一条都没收到');

    factory.release();
    await _settle();
    expect(worker.localPathCalls, 1, reason: '合并后只抓一次，不得重复 fetch');
    expect(worker.priorities, <BasicArtRequestPriority>[
      BasicArtRequestPriority.visible,
    ], reason: 'boot 期间发生的提权不能丢：worker 首次接单就必须是 visible');

    await cache.close();
    expect(await prefetch, isNull);
    expect(await visible, isNull);
  });

  test('prefetch 被挤出得到 null 之后，用户滚回来必须还能重试', () async {
    final _FlakyWorker worker = _FlakyWorker(1);
    final BasicArtCache cache = BasicArtCache(
      directory: () async => tempDir.path,
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    addTearDown(() async {
      covers.dispose();
      await cache.close();
    });
    const String url = 'https://cover.test/evicted-prefetch.png';

    covers.prime(<String>[url]);
    await _settle();
    expect(worker.localPathCalls, 1);
    expect(worker.priorities.single, BasicArtRequestPriority.prefetch);

    // 逐出后返回 null：这一帧仍然画空槽，但**不能**被永久记成"没有封面"。
    expect(covers.imageFor(url), isNull);
    await _settle();
    expect(worker.localPathCalls, 2,
        reason: 'null 不是永久结论：可见请求必须重新发起一次加载');
    expect(worker.priorities.last, BasicArtRequestPriority.visible,
        reason: '重试必须是 visible 优先级');
  });

  test('重试有上限：连续 null 到上限后不再重复抓取', () async {
    final _FlakyWorker worker = _FlakyWorker(1000);
    final BasicArtCache cache = BasicArtCache(
      directory: () async => tempDir.path,
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    addTearDown(() async {
      covers.dispose();
      await cache.close();
    });
    const String url = 'https://cover.test/always-null.png';
    covers.prime(<String>[url]);
    await _settle();
    for (int i = 0; i < 10; i += 1) {
      expect(covers.imageFor(url), isNull);
      await _settle();
    }
    expect(worker.localPathCalls, kBasicCoverImageMaxFailures,
        reason: '失败重试必须有上限，不能让每一帧都重新抓一次');
  });

  test('worker isolate 意外退出：pending waiters 以 null 结算，不永久挂起', () async {
    final BasicArtIsolateProxy proxy = await BasicArtIsolateProxy.start(
      maxEntries: kBasicArtMaxEntries,
      maxTotalBytes: kBasicArtMaxTotalBytes,
      maxEntryBytes: kBasicArtMaxEntryBytes,
      timeout: const Duration(seconds: 12),
      // 第一个请求正常跑完（404），第二个请求发出后 isolate 立刻自杀。
      debugExitAfterRequests: 2,
    );
    addTearDown(proxy.close);
    expect(await proxy.localPath(urlFor('missing.jpg'),
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible),
        isNull,
        reason: '404 过 worker 如实返回 null');
    final Future<String?> blockedPath = proxy.localPath(urlFor('crash.jpg'),
        baseDirectory: tempDir.path, priority: BasicArtRequestPriority.visible);
    expect(await blockedPath.timeout(const Duration(seconds: 3)), isNull,
        reason: 'isolate 死了，挂起的 path 请求必须以 null 结算，不能永久挂起');
    expect(
        await proxy
            .readBytes('${tempDir.path}/basic_art/nothing.img')
            .timeout(const Duration(seconds: 3)),
        isNull,
        reason: '挂起的 readBytes 同样必须结算');
    expect(
        await proxy
            .localPath(urlFor('after-crash.jpg'),
                baseDirectory: tempDir.path,
                priority: BasicArtRequestPriority.visible)
            .timeout(const Duration(seconds: 3)),
        isNull,
        reason: '代理已随 isolate 一起失效：必须立刻失败，而不是把请求发给死端口');
  });

  test('worker isolate 意外退出之后，门面下一次请求重新懒启动并恢复取封面', () async {
    final BasicArtCache cache = BasicArtCache(
      directory: () async => tempDir.path,
      // 第一个请求发出后 worker 自杀：门面必须把它结算成 null 并回收。
      debugExitAfterRequests: 1,
    );
    addTearDown(cache.close);
    expect(await cache.localPath(urlFor('cover.jpg')).timeout(const Duration(seconds: 3)),
        isNull,
        reason: '崩溃时挂起的请求以 null 结算，不能抛也不能永久挂起');
    final String? recovered =
        await cache.localPath(urlFor('cover-again.jpg')).timeout(const Duration(seconds: 5));
    expect(recovered, isNotNull, reason: '下一次请求必须重新启动 worker 并真的抓到封面');
    expect(File(recovered!).existsSync(), isTrue);
    final TransferableTypedData? transferred =
        await cache.readBytes(recovered).timeout(const Duration(seconds: 3));
    expect(transferred, isNotNull);
    expect(transferred!.materialize().asUint8List(), bytes);
  });

  test('worker 不可达（基目录不可写）时 facade 不抛', () async {
    final Directory ro = Directory('${tempDir.path}${Platform.pathSeparator}ro');
    ro.createSync();
    // 用一个文件冒充目录：worker 侧建 basic_art 会失败，必须收敛成 null。
    final File blocker = File('${ro.path}${Platform.pathSeparator}basic_art');
    blocker.writeAsStringSync('not a directory');
    final BasicArtCache cache = BasicArtCache(directory: () async => ro.path);
    addTearDown(cache.close);
    expect(await cache.localPath(urlFor('cover.jpg')), isNull);
  });
}
