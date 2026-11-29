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
