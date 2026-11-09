/// NodeHostBridgeChannel 的行为测试：真实 loopback socket + 可注入假原生平台。
///
/// 只写不跑；本文件不依赖 Android，也不启动真实 NodeHost。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:rhine_music_database/bootstrap/node_host_bridge_channel.dart';
import 'package:rhine_music_database/bootstrap/node_host_platform.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';

void main() {
  late _FakeNodeHostPlatform platform;
  late NodeHostBridgeChannel channel;
  late List<String> logs;
  late StreamController<String> logStream;

  setUp(() {
    platform = _FakeNodeHostPlatform();
    logs = <String>[];
    logStream = StreamController<String>.broadcast();
    channel = NodeHostBridgeChannel(
      platform: platform,
      edition: KugouEdition.standard,
      log: (String message) {
        logs.add(message);
        logStream.add(message);
      },
    );
  });

  tearDown(() async {
    await channel.close();
    await platform.close();
    await logStream.close();
  });

  test('start 绑定回环端口，先认证 token，再发送 start/env', () async {
    final Future<BridgeLifecycleEvent> ready = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) => event.kind == BridgeLifecycleKind.ready,
    );
    final Future<void> startFuture = channel.start();
    final _StartRequest request =
        await platform.firstStart.future.timeout(const Duration(seconds: 2));
    expect(request.port, inInclusiveRange(1, 65535));
    expect(NodeHostNativeToken.isValid(request.token), isTrue);

    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(socket.destroy);
    final _LineReader reader = _LineReader(socket);
    socket.add(_frame(<String, Object?>{'token': request.token}));

    final Map<String, Object?> startFrame = await reader.next();
    expect(startFrame['type'], 'start');
    expect(startFrame['script'], platform.prepared.workerPath);
    final Map<String, Object?> env = _stringMap(startFrame['env']);
    expect(env, <String, Object?>{
      'TMPDIR': platform.prepared.tmpDir,
      'RHINE_QQ_DEVICE_STATE_PATH': platform.prepared.qqStatePath,
      'RHINE_KUGOU_DEVICE_STATE_PATH': platform.prepared.kugouStatePath,
      'RHINE_KUGOU_EDITION': 'standard',
    });
    final Object? session = startFrame['session'];
    expect(session, isA<String>());
    expect(channel.sessionId, session);
    expect(channel.generation, 1);

    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': session,
    }));
    await startFuture.timeout(const Duration(seconds: 2));
    await ready.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    expect(platform.startRequests, hasLength(1));
    await reader.cancel();
  });

  test('错误 token 被丢弃，且不发送 start；随后合法连接仍可握手', () async {
    final Future<void> startFuture = channel.start();
    final _StartRequest request =
        await platform.firstStart.future.timeout(const Duration(seconds: 2));

    final Socket bad = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(bad.destroy);
    final _LineReader badReader = _LineReader(bad);
    bad.add(_frame(<String, Object?>{
      'token': 'x' * request.token.length,
    }));
    expect(
      await badReader.nextOrDone(timeout: const Duration(seconds: 2)),
      isFalse,
      reason: '错误 token 的 candidate 必须被关闭，不能收到 start',
    );
    await badReader.cancel();

    final Socket good = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(good.destroy);
    final _LineReader goodReader = _LineReader(good);
    good.add(_frame(<String, Object?>{'token': request.token}));
    final Map<String, Object?> startFrame = await goodReader.next();
    expect(startFrame['type'], 'start');
    final Object? session = startFrame['session'];
    expect(session, isA<String>());
    good.add(_frame(<String, Object?>{
      'type': 'started',
      'session': session,
    }));
    await startFuture.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    await goodReader.cancel();
  });

  test('send 编码 base64(JSON + 换行)', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    channel.send(<String, Object?>{
      'id': 7,
      'route': 'song',
      'params': <String, Object?>{'id': 'abc'},
    });
    final Map<String, Object?> frame = await ready.reader.next();
    expect(frame['type'], 'input');
    expect(frame['session'], ready.session);
    final String data = frame['data']! as String;
    final String decoded = utf8.decode(base64Decode(data));
    expect(decoded.endsWith('\n'), isTrue);
    expect(jsonDecode(decoded), <String, Object?>{
      'id': 7,
      'route': 'song',
      'params': <String, Object?>{'id': 'abc'},
    });
    await ready.reader.cancel();
  });

  test('output 跨帧拼接为完整 NDJSON 后才交付 envelope', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<BridgeEnvelope> envelopeFuture = channel.envelopes.first;

    // 第一段没有换行，第二段补齐 body 与换行后才应交付。
    ready.socket.add(_outputFrame(ready.session, '{"id":1,'));
    ready.socket.add(_outputFrame(ready.session, '"body":{"ok":true}}\n'));

    final BridgeEnvelope envelope = await envelopeFuture.timeout(
      const Duration(seconds: 2),
    );
    expect(envelope.id, 1);
    expect(envelope.body['ok'], isTrue);
    await ready.reader.cancel();
  });

  test('worker 退出后保留 runtime；再次 start 只重发 start，不重开原生', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<BridgeLifecycleEvent> exited = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) =>
          event.kind == BridgeLifecycleKind.workerExited,
    );
    ready.socket.add(_frame(<String, Object?>{
      'type': 'finished',
      'session': ready.session,
      'exitCode': 1,
    }));
    await exited.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isFalse);
    expect(channel.isFatal, isFalse);

    final Future<BridgeLifecycleEvent> readyAgain =
        channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) => event.kind == BridgeLifecycleKind.ready,
    );
    final Future<void> startAgain = channel.start();
    final Map<String, Object?> startFrame = await ready.reader.next();
    expect(startFrame['type'], 'start');
    expect(startFrame['session'], ready.session);
    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': ready.session,
    }));
    await startAgain.timeout(const Duration(seconds: 2));
    await readyAgain.timeout(const Duration(seconds: 2));
    expect(platform.startRequests, hasLength(1));
    expect(channel.isReady, isTrue);
    await ready.reader.cancel();
  });

  test('worker 退出时 flush 未换行尾行，下一次 start 不拼接旧尾部', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<BridgeEnvelope> tail = channel.envelopes.first;
    final Future<BridgeLifecycleEvent> exited = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) =>
          event.kind == BridgeLifecycleKind.workerExited,
    );
    // 没有换行的完整 JSON：只有 worker 退出时的 flush 才能交付。
    ready.socket.add(_outputFrame(
      ready.session,
      '{"id":41,"body":{"ok":true}}',
    ));
    ready.socket.add(_frame(<String, Object?>{
      'type': 'finished',
      'session': ready.session,
      'exitCode': 0,
    }));
    final BridgeEnvelope tailEnvelope =
        await tail.timeout(const Duration(seconds: 2));
    expect(tailEnvelope.id, 41);
    await exited.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isFalse);

    final Future<void> startAgain = channel.start();
    final Map<String, Object?> startFrame = await ready.reader.next();
    expect(startFrame['type'], 'start');
    expect(startFrame['session'], ready.session);
    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': ready.session,
    }));
    await startAgain.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);

    final Future<BridgeEnvelope> next = channel.envelopes.first;
    ready.socket.add(_outputFrame(
      ready.session,
      '{"id":42,"body":{"ok":true}}\n',
    ));
    final BridgeEnvelope nextEnvelope =
        await next.timeout(const Duration(seconds: 2));
    expect(nextEnvelope.id, 42, reason: '旧尾行不得拼接到新 worker 输出');
    expect(platform.startRequests, hasLength(1));
    await ready.reader.cancel();
  });

  test('restart 发送旧 session 的 stop，再发送新 session 的 start', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<BridgeLifecycleEvent> readyAgain =
        channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) => event.kind == BridgeLifecycleKind.ready,
    );

    final Future<void> restartFuture = channel.restart();
    final Map<String, Object?> stopFrame = await ready.reader.next();
    expect(stopFrame['type'], 'stop');
    expect(stopFrame['session'], ready.session);

    final Map<String, Object?> startFrame = await ready.reader.next();
    expect(startFrame['type'], 'start');
    final Object? nextSession = startFrame['session'];
    expect(nextSession, isA<String>());
    expect(nextSession, isNot(ready.session));

    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': nextSession,
    }));
    await restartFuture.timeout(const Duration(seconds: 2));
    await readyAgain.timeout(const Duration(seconds: 2));
    expect(channel.generation, 2);
    expect(channel.sessionId, nextSession);
    await ready.reader.cancel();
  });

  test('setEdition 未启动时只更新配置，不调用原生 start', () async {
    await channel.setEdition(KugouEdition.concept);
    expect(platform.startRequests, isEmpty);
    expect(channel.generation, 0);
    expect(channel.isReady, isFalse);
  });

  test('setEdition 在同一 runtime 切 edition，新 start 带 lite', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<BridgeLifecycleEvent> readyAgain =
        channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) => event.kind == BridgeLifecycleKind.ready,
    );

    final Future<void> editionFuture = channel.setEdition(KugouEdition.concept);
    final Map<String, Object?> stopFrame = await ready.reader.next();
    expect(stopFrame['type'], 'stop');
    expect(stopFrame['session'], ready.session);

    final Map<String, Object?> startFrame = await ready.reader.next();
    expect(startFrame['type'], 'start');
    final Map<String, Object?> env = _stringMap(startFrame['env']);
    expect(env['RHINE_KUGOU_EDITION'], 'lite');
    final Object? nextSession = startFrame['session'];
    expect(nextSession, isA<String>());
    expect(nextSession, isNot(ready.session));

    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': nextSession,
    }));
    await editionFuture.timeout(const Duration(seconds: 2));
    await readyAgain.timeout(const Duration(seconds: 2));
    expect(channel.generation, 2);
    expect(channel.sessionId, nextSession);
    await ready.reader.cancel();
  });

  test('restart 在途时 setEdition 会补一次切代，不丢新 edition', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<void> restartFuture = channel.restart();
    final Map<String, Object?> firstStop = await ready.reader.next();
    expect(firstStop['type'], 'stop');
    expect(firstStop['session'], ready.session);

    final Map<String, Object?> firstStart = await ready.reader.next();
    expect(firstStart['type'], 'start');
    expect(
      _stringMap(firstStart['env'])['RHINE_KUGOU_EDITION'],
      'standard',
    );
    final Object? firstSession = firstStart['session'];
    expect(firstSession, isA<String>());

    final Future<void> editionFuture = channel.setEdition(KugouEdition.concept);
    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': firstSession,
    }));
    await restartFuture.timeout(const Duration(seconds: 2));

    final Map<String, Object?> secondStop = await ready.reader.next();
    expect(secondStop['type'], 'stop');
    expect(secondStop['session'], firstSession);
    final Map<String, Object?> secondStart = await ready.reader.next();
    expect(secondStart['type'], 'start');
    expect(
      _stringMap(secondStart['env'])['RHINE_KUGOU_EDITION'],
      'lite',
    );
    final Object? secondSession = secondStart['session'];
    expect(secondSession, isA<String>());
    expect(secondSession, isNot(firstSession));

    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': secondSession,
    }));
    await editionFuture.timeout(const Duration(seconds: 2));
    expect(channel.generation, 3);
    expect(channel.sessionId, secondSession);
    expect(platform.startRequests, hasLength(1));
    await ready.reader.cancel();
  });

  test('prepare 返回 runtime_exited 时进入 fatal，不再调用原生 start', () async {
    platform.prepareFailure =
        const NodeHostPlatformException('runtime_exited', 'libnode 已退出');
    final Future<BridgeLifecycleEvent> fatalEvent = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) =>
          event.kind == BridgeLifecycleKind.runtimeExited,
    );
    final Future<void> failed = expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>()
            .having((NodeHostBridgeException error) => error.code, 'code', 'runtime_exited'),
      ),
    );
    await failed.timeout(const Duration(seconds: 2));
    await fatalEvent.timeout(const Duration(seconds: 2));
    expect(channel.isFatal, isTrue);
    expect(platform.startRequests, isEmpty);
    expect(platform.prepareCalls, 1);
  });

  test('恶意候选占槽不会阻塞真实 runtime 握手', () async {
    final Future<void> startFuture = channel.start();
    final _StartRequest request =
        await platform.firstStart.future.timeout(const Duration(seconds: 2));

    final Socket rogue = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(rogue.destroy);
    // 只发半行、不完成握手：旧实现会一直占住唯一 candidate 槽。
    rogue.add(utf8.encode('{"token":'));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final Socket good = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(good.destroy);
    final _LineReader reader = _LineReader(good);
    good.add(_frame(<String, Object?>{'token': request.token}));
    final Map<String, Object?> startFrame = await reader.next();
    expect(startFrame['type'], 'start');
    final Object? session = startFrame['session'];
    expect(session, isA<String>());
    good.add(_frame(<String, Object?>{
      'type': 'started',
      'session': session,
    }));
    await startFuture.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    await reader.cancel();
  });

  test('restart 前旧 worker 半行不会污染新 worker 的第一帧', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    // 旧 decoder 持有半行（没有换行）；旧实现只在 restart 时改 session，
    // 不会清掉 _pending，新 worker 的第一帧会被拼坏。
    ready.socket.add(utf8.encode(
      '{"type":"output","session":"' + ready.session + '","data":"',
    ));
    // 给事件循环一次机会，让旧 decoder 真正吃到这半行。
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final Future<void> restartFuture = channel.restart();
    final Map<String, Object?> stopFrame = await ready.reader.next();
    expect(stopFrame['type'], 'stop');
    expect(stopFrame['session'], ready.session);
    final Map<String, Object?> startFrame = await ready.reader.next();
    expect(startFrame['type'], 'start');
    final Object? nextSession = startFrame['session'];
    expect(nextSession, isA<String>());
    expect(nextSession, isNot(ready.session));

    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': nextSession,
    }));
    await restartFuture.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);

    final Future<BridgeEnvelope> envelopeFuture = channel.envelopes.first;
    ready.socket.add(_outputFrame(
      nextSession! as String,
      '{"id":88,"body":{"ok":true}}\n',
    ));
    final BridgeEnvelope envelope =
        await envelopeFuture.timeout(const Duration(seconds: 2));
    expect(envelope.id, 88);
    await ready.reader.cancel();
  });

  test('在途 restart 失败后 setEdition 会补一次 restart 并暴露结果', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<void> restartFuture = channel.restart();
    final Map<String, Object?> firstStop = await ready.reader.next();
    expect(firstStop['type'], 'stop');
    final Map<String, Object?> firstStart = await ready.reader.next();
    expect(firstStart['type'], 'start');
    final Object? firstSession = firstStart['session'];
    expect(firstSession, isA<String>());

    final Future<void> failedRestart = expectLater(
      restartFuture,
      throwsA(
        isA<NodeHostBridgeException>()
            .having((NodeHostBridgeException error) => error.code, 'code', 'worker_exited'),
      ),
    );
    final Future<void> editionFuture = channel.setEdition(KugouEdition.concept);
    ready.socket.add(_frame(<String, Object?>{
      'type': 'finished',
      'session': firstSession,
      'exitCode': 1,
    }));
    await failedRestart.timeout(const Duration(seconds: 2));

    final Map<String, Object?> secondStop = await ready.reader.next();
    expect(secondStop['type'], 'stop');
    expect(secondStop['session'], firstSession);
    final Map<String, Object?> secondStart = await ready.reader.next();
    expect(secondStart['type'], 'start');
    expect(
      _stringMap(secondStart['env'])['RHINE_KUGOU_EDITION'],
      'lite',
    );
    final Object? secondSession = secondStart['session'];
    expect(secondSession, isA<String>());
    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': secondSession,
    }));
    await editionFuture.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    expect(platform.startRequests, hasLength(1));
    await ready.reader.cancel();
  });

  test('已 ready 时再次 start 不重复发 ready', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final List<BridgeLifecycleKind> kinds = <BridgeLifecycleKind>[];
    final StreamSubscription<BridgeLifecycleEvent> subscription =
        channel.lifecycle.listen((BridgeLifecycleEvent event) {
      kinds.add(event.kind);
    });
    await channel.start();
    await Future<void>.delayed(Duration.zero);
    expect(
      kinds.where((BridgeLifecycleKind kind) => kind == BridgeLifecycleKind.ready),
      isEmpty,
    );
    await subscription.cancel();
    await ready.reader.cancel();
  });

  test('native runtime-exited 进入 fatal，永久拒绝 start', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<BridgeLifecycleEvent> fatal = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) =>
          event.kind == BridgeLifecycleKind.runtimeExited,
    );
    platform.emit(const NodeHostRuntimeEvent(
      type: NodeHostEventType.runtimeExited,
      exitCode: 137,
    ));
    await fatal.timeout(const Duration(seconds: 2));
    expect(channel.isFatal, isTrue);
    expect(channel.isReady, isFalse);

    await expectLater(
      Future<void>.sync(() async {
        await channel.start();
      }),
      throwsA(
        isA<NodeHostBridgeException>()
            .having((NodeHostBridgeException error) => error.code, 'code', 'runtime_exited'),
      ),
    );
    await ready.reader.cancel();
  });

  test('close 幂等，并使后续 start 以 closed 失败', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    await channel.close();
    await channel.close();
    expect(channel.isClosed, isTrue);
    await expectLater(
      Future<void>.sync(() async {
        await channel.start();
      }),
      throwsA(
        isA<NodeHostBridgeException>()
            .having((NodeHostBridgeException error) => error.code, 'code', 'closed'),
      ),
    );
    await ready.reader.cancel();
  });

  test('system-trust 请求解析，respond 回传当前 session/id', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<NodeHostSystemTrustRequest> requestFuture =
        channel.systemTrustRequests.first;
    ready.socket.add(_frame(<String, Object?>{
      'type': 'system-trust',
      'session': ready.session,
      'id': 'trust-1',
      'hostname': 'example.com',
      'certificates': <String>['CERT'],
    }));
    final NodeHostSystemTrustRequest request = await requestFuture.timeout(
      const Duration(seconds: 2),
    );
    expect(request.session, ready.session);
    expect(request.id, 'trust-1');
    expect(request.hostname, 'example.com');
    expect(request.certificates, <String>['CERT']);

    channel.respondSystemTrust(request, trusted: true);
    final Map<String, Object?> response = await ready.reader.next();
    expect(response['type'], 'system-trust-result');
    expect(response['session'], ready.session);
    expect(response['id'], 'trust-1');
    expect(response['trusted'], isTrue);
    await ready.reader.cancel();
  });

  test('stderr 脱敏 token 与 Authorization/Cookie/密码，不打印原文', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final String token = platform.startRequests.single.token;
    final Future<String> logLine = logStream.stream.firstWhere(
      (String line) => line.contains('nodehost worker stderr:'),
    );
    ready.socket.add(_stderrFrame(
      ready.session,
      'Authorization: Bearer supersecret\n'
      'Cookie: MUSIC_U=abc; qqmusic_key=def\n'
      'password=hunter2\n'
      'opaque ' + token + '\n',
    ));
    final String line = await logLine.timeout(const Duration(seconds: 2));
    expect(line, contains('Authorization=[redacted]'));
    expect(line, contains('Cookie=[redacted]'));
    expect(line, contains('password=[redacted]'));
    expect(line, contains('[redacted-token]'));
    expect(logs.join('\n'), isNot(contains('supersecret')));
    expect(logs.join('\n'), isNot(contains('hunter2')));
    await ready.reader.cancel();
  });

  test('status 不是 READY 时不调用原生 start', () async {
    platform.nativeStatus = _status(
      state: NodeHostNativeState.preparing,
      nativeLoaded: true,
    );
    await expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>()
            .having((NodeHostBridgeException error) => error.code, 'code', 'not_prepared'),
      ),
    );
    expect(platform.startRequests, isEmpty);
    expect(channel.wiringStatus, '启动失败');
  });

  test('status 为 exited/failed 时进入 fatal', () async {
    platform.nativeStatus = _status(
      state: NodeHostNativeState.exited,
      nativeLoaded: true,
    );
    await expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>()
            .having((NodeHostBridgeException error) => error.code, 'code', 'runtime_exited'),
      ),
    );
    expect(channel.isFatal, isTrue);
    expect(platform.startRequests, isEmpty);
  });

  test('status 已有 runtime 运行：进入 fatal，不调用原生 start', () async {
    platform.nativeStatus = _status(nativeRunning: true);
    await expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'runtime_exited',
        ),
      ),
    );
    expect(channel.isFatal, isTrue);
    expect(platform.startRequests, isEmpty);
  });

  test('原生 start 成功后握手超时：进入 fatal，不再重复启动原生', () async {
    await channel.close();
    channel = NodeHostBridgeChannel(
      platform: platform,
      edition: KugouEdition.standard,
      log: logs.add,
      connectionTimeout: const Duration(milliseconds: 100),
      handshakeTimeout: const Duration(milliseconds: 100),
    );
    final Future<BridgeLifecycleEvent> fatalEvent = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) =>
          event.kind == BridgeLifecycleKind.runtimeExited,
    );
    final Future<void> startFuture = channel.start();
    final Future<void> failed = expectLater(
      startFuture,
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'runtime_exited',
        ),
      ),
    );
    await platform.firstStart.future.timeout(const Duration(seconds: 2));
    await failed.timeout(const Duration(seconds: 2));
    final BridgeLifecycleEvent event =
        await fatalEvent.timeout(const Duration(seconds: 2));
    expect(event.kind, BridgeLifecycleKind.runtimeExited);
    expect(channel.isFatal, isTrue);
    expect(channel.isClosed, isFalse);
    expect(platform.startRequests, hasLength(1));

    await expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'runtime_exited',
        ),
      ),
    );
    expect(platform.startRequests, hasLength(1), reason: 'fatal 后不得再次 node::Start');
  });

  test('原生 start 报 already_running：进入 fatal，不再重试', () async {
    await channel.close();
    channel = NodeHostBridgeChannel(
      platform: platform,
      edition: KugouEdition.standard,
      log: logs.add,
      connectionTimeout: const Duration(milliseconds: 200),
      handshakeTimeout: const Duration(milliseconds: 200),
    );
    platform.startFailure =
        const NodeHostPlatformException('already_running', '已有 runtime');
    final Future<BridgeLifecycleEvent> fatalEvent = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) =>
          event.kind == BridgeLifecycleKind.runtimeExited,
    );
    final Future<void> failed = expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'runtime_exited',
        ),
      ),
    );
    await platform.firstStart.future.timeout(const Duration(seconds: 2));
    await failed.timeout(const Duration(seconds: 2));
    await fatalEvent.timeout(const Duration(seconds: 2));
    expect(channel.isFatal, isTrue);
    expect(platform.startRequests, hasLength(1));

    await expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'runtime_exited',
        ),
      ),
    );
    expect(platform.startRequests, hasLength(1), reason: 'already_running 后不得重试');
  });

  test('原生 start 超时：按可能已启动处理，进入 fatal 且不重试', () async {
    await channel.close();
    platform.startGate = Completer<void>();
    channel = NodeHostBridgeChannel(
      platform: platform,
      edition: KugouEdition.standard,
      log: logs.add,
      connectionTimeout: const Duration(milliseconds: 100),
      handshakeTimeout: const Duration(milliseconds: 100),
    );
    final Future<BridgeLifecycleEvent> fatalEvent = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) =>
          event.kind == BridgeLifecycleKind.runtimeExited,
    );
    final Future<void> failed = expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'runtime_exited',
        ),
      ),
    );
    await platform.firstStart.future.timeout(const Duration(seconds: 2));
    await failed.timeout(const Duration(seconds: 2));
    await fatalEvent.timeout(const Duration(seconds: 2));
    expect(channel.isFatal, isTrue);
    expect(platform.startRequests, hasLength(1));
    platform.startGate!.complete();
    platform.startGate = null;

    await expectLater(
      Future<void>.sync(() => channel.start()),
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'runtime_exited',
        ),
      ),
    );
    expect(platform.startRequests, hasLength(1), reason: 'start 超时后不得重试');
  });

  test('worker_start_timeout 后旧 worker 仍存活：重试 stop 旧 session，换新 session', () async {
    await channel.close();
    channel = NodeHostBridgeChannel(
      platform: platform,
      edition: KugouEdition.standard,
      log: logs.add,
      workerStartTimeout: const Duration(milliseconds: 200),
    );
    final Future<void> firstStart = channel.start();
    final Future<void> firstFailure = expectLater(
      firstStart,
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'worker_start_timeout',
        ),
      ),
    );
    final _StartRequest request =
        await platform.firstStart.future.timeout(const Duration(seconds: 2));
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(socket.destroy);
    final _LineReader reader = _LineReader(socket);
    socket.add(_frame(<String, Object?>{'token': request.token}));
    final Map<String, Object?> firstStartFrame = await reader.next();
    expect(firstStartFrame['type'], 'start');
    final String firstSession = firstStartFrame['session']! as String;
    // 旧 worker 留一条未完成半行；换 session 后不得拼到新 worker 输出。
    socket.add(utf8.encode(
      '{"type":"output","session":"' + firstSession + '","data":"',
    ));
    await firstFailure.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isFalse);
    expect(channel.isFatal, isFalse, reason: 'worker 启动超时不得升级为原生 fatal');
    expect(platform.startRequests, hasLength(1), reason: '重试不得重开物理 runtime');

    final Future<void> retryStart = channel.start();
    final Map<String, Object?> stopFrame = await reader.next();
    expect(stopFrame['type'], 'stop');
    expect(stopFrame['session'], firstSession);
    final Map<String, Object?> secondStartFrame = await reader.next();
    expect(secondStartFrame['type'], 'start');
    final String secondSession = secondStartFrame['session']! as String;
    expect(secondSession, isNot(firstSession));
    expect(channel.generation, 2);

    // runtime terminate 旧 worker 后会以旧 session 回 finished；旧帧必须被丢弃，
    // 旧 session 的迟到 started 也不能完成新尝试（新 decoder 按 session 过滤）。
    socket.add(_frame(<String, Object?>{
      'type': 'finished',
      'session': firstSession,
      'exitCode': 0,
    }));
    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': firstSession,
    }));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(channel.isReady, isFalse);
    expect(channel.isFatal, isFalse);

    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': secondSession,
    }));
    await retryStart.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    expect(platform.startRequests, hasLength(1), reason: '新 worker 复用同一原生 runtime');

    final Future<BridgeEnvelope> envelopeFuture = channel.envelopes.first;
    socket.add(_outputFrame(
      secondSession,
      '{"id":91,"body":{"ok":true}}\n',
    ));
    final BridgeEnvelope envelope =
        await envelopeFuture.timeout(const Duration(seconds: 2));
    expect(envelope.id, 91, reason: '旧半行不得污染新 worker 的第一帧');
    await reader.cancel();
  });

  test('worker_error 后旧 worker 仍存活：重试 stop 旧 session，换新 session', () async {
    await channel.close();
    channel = NodeHostBridgeChannel(
      platform: platform,
      edition: KugouEdition.standard,
      log: logs.add,
      workerStartTimeout: const Duration(seconds: 5),
    );
    final Future<void> firstStart = channel.start();
    final Future<void> firstFailure = expectLater(
      firstStart,
      throwsA(
        isA<NodeHostBridgeException>().having(
          (NodeHostBridgeException error) => error.code,
          'code',
          'worker_error',
        ),
      ),
    );
    final _StartRequest request =
        await platform.firstStart.future.timeout(const Duration(seconds: 2));
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(socket.destroy);
    final _LineReader reader = _LineReader(socket);
    socket.add(_frame(<String, Object?>{'token': request.token}));
    final Map<String, Object?> firstStartFrame = await reader.next();
    expect(firstStartFrame['type'], 'start');
    final String firstSession = firstStartFrame['session']! as String;
    socket.add(_frame(<String, Object?>{
      'type': 'error',
      'session': firstSession,
      'detail': 'worker boom',
    }));
    await firstFailure.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isFalse);
    expect(channel.isFatal, isFalse, reason: 'worker_error 不得升级为原生 fatal');
    expect(platform.startRequests, hasLength(1));

    final Future<void> retryStart = channel.start();
    final Map<String, Object?> stopFrame = await reader.next();
    expect(stopFrame['type'], 'stop');
    expect(stopFrame['session'], firstSession);
    final Map<String, Object?> secondStartFrame = await reader.next();
    expect(secondStartFrame['type'], 'start');
    final String secondSession = secondStartFrame['session']! as String;
    expect(secondSession, isNot(firstSession));

    socket.add(_frame(<String, Object?>{
      'type': 'finished',
      'session': firstSession,
      'exitCode': 1,
    }));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(channel.isFatal, isFalse);
    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': secondSession,
    }));
    await retryStart.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    expect(platform.startRequests, hasLength(1));
    await reader.cancel();
  });

  test('正常 finished 后再次 start 复用同一 session，不发 stop、不重开原生', () async {
    final _ReadySocket ready = await _openReady();
    addTearDown(ready.socket.destroy);
    final Future<BridgeLifecycleEvent> exited = channel.lifecycle.firstWhere(
      (BridgeLifecycleEvent event) =>
          event.kind == BridgeLifecycleKind.workerExited,
    );
    ready.socket.add(_frame(<String, Object?>{
      'type': 'finished',
      'session': ready.session,
      'exitCode': 0,
    }));
    await exited.timeout(const Duration(seconds: 2));
    final int generation = channel.generation;

    final Future<void> startAgain = channel.start();
    final Map<String, Object?> startFrame = await ready.reader.next();
    expect(startFrame['type'], 'start', reason: '正常退出后只重发 start，不得发送 stop');
    expect(startFrame['session'], ready.session);
    expect(channel.generation, generation);
    ready.socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': ready.session,
    }));
    await startAgain.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    expect(platform.startRequests, hasLength(1));
    await ready.reader.cancel();
  });

  test('并发 start/restart 共享 future，物理 native start 只发生一次', () async {
    final Future<void> firstStart = channel.start();
    final Future<void> secondStart = channel.start();
    expect(identical(firstStart, secondStart), isTrue);
    final _StartRequest request =
        await platform.firstStart.future.timeout(const Duration(seconds: 2));
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(socket.destroy);
    final _LineReader reader = _LineReader(socket);
    socket.add(_frame(<String, Object?>{'token': request.token}));
    final Map<String, Object?> firstStartFrame = await reader.next();
    expect(firstStartFrame['type'], 'start');
    final String session = firstStartFrame['session']! as String;
    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': session,
    }));
    await Future.wait(<Future<void>>[firstStart, secondStart])
        .timeout(const Duration(seconds: 2));
    expect(platform.startRequests, hasLength(1));
    expect(platform.prepareCalls, 1);

    final Future<void> restartFirst = channel.restart();
    final Future<void> restartSecond = channel.restart();
    final Future<void> startDuringRestart = channel.start();
    expect(identical(restartFirst, restartSecond), isTrue);
    expect(identical(restartFirst, startDuringRestart), isTrue);

    final Map<String, Object?> stopFrame = await reader.next();
    expect(stopFrame['type'], 'stop');
    expect(stopFrame['session'], session);
    final Map<String, Object?> secondStartFrame = await reader.next();
    expect(secondStartFrame['type'], 'start');
    final String nextSession = secondStartFrame['session']! as String;
    expect(nextSession, isNot(session));
    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': nextSession,
    }));
    await Future.wait(<Future<void>>[
      restartFirst,
      restartSecond,
      startDuringRestart,
    ]).timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    expect(platform.startRequests, hasLength(1), reason: 'restart 复用同一原生 runtime');
    await reader.cancel();
  });

  test('start 在途时 restart 等 start 结束后才 stop/start，不重复原生 start', () async {
    final Future<void> startFuture = channel.start();
    final _StartRequest request =
        await platform.firstStart.future.timeout(const Duration(seconds: 2));
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    addTearDown(socket.destroy);
    final _LineReader reader = _LineReader(socket);
    socket.add(_frame(<String, Object?>{'token': request.token}));
    final Map<String, Object?> firstStartFrame = await reader.next();
    expect(firstStartFrame['type'], 'start');
    final String session = firstStartFrame['session']! as String;

    final Future<void> restartFuture = channel.restart();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(channel.isReady, isFalse);

    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': session,
    }));
    await startFuture.timeout(const Duration(seconds: 2));

    final Map<String, Object?> stopFrame = await reader.next();
    expect(stopFrame['type'], 'stop');
    expect(stopFrame['session'], session);
    final Map<String, Object?> secondStartFrame = await reader.next();
    expect(secondStartFrame['type'], 'start');
    final String nextSession = secondStartFrame['session']! as String;
    expect(nextSession, isNot(session));
    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': nextSession,
    }));
    await restartFuture.timeout(const Duration(seconds: 2));
    expect(channel.isReady, isTrue);
    expect(platform.startRequests, hasLength(1), reason: 'start 在途时 restart 不得重开原生');
    await reader.cancel();
  });

  Future<_ReadySocket> _openReady() async {
    final Future<void> startFuture = channel.start();
    final _StartRequest request =
        await platform.firstStart.future.timeout(const Duration(seconds: 2));
    final Socket socket = await Socket.connect(
      InternetAddress.loopbackIPv4,
      request.port,
    );
    final _LineReader reader = _LineReader(socket);
    socket.add(_frame(<String, Object?>{'token': request.token}));
    final Map<String, Object?> startFrame = await reader.next();
    final Object? session = startFrame['session'];
    expect(session, isA<String>());
    socket.add(_frame(<String, Object?>{
      'type': 'started',
      'session': session,
    }));
    await startFuture.timeout(const Duration(seconds: 2));
    return _ReadySocket(socket, reader, session as String);
  }
}

final class _FakeNodeHostPlatform implements NodeHostPlatform {
  _FakeNodeHostPlatform()
      : prepared = _prepared(),
        nativeStatus = _status();

  NodeHostNativePrepared prepared;
  NodeHostNativeStatus nativeStatus;
  final List<_StartRequest> startRequests = <_StartRequest>[];
  final Completer<_StartRequest> firstStart = Completer<_StartRequest>();
  final StreamController<NodeHostRuntimeEvent> _events =
      StreamController<NodeHostRuntimeEvent>.broadcast();
  Object? startFailure;
  Object? prepareFailure;
  Completer<void>? startGate;

  int prepareCalls = 0;

  @override
  Future<NodeHostNativePrepared> prepare() async {
    prepareCalls += 1;
    final Object? failure = prepareFailure;
    if (failure != null) {
      throw failure;
    }
    return prepared;
  }

  @override
  Future<void> start({required int port, required String token}) async {
    final _StartRequest request = _StartRequest(port, token);
    startRequests.add(request);
    if (!firstStart.isCompleted) {
      firstStart.complete(request);
    }
    final Object? failure = startFailure;
    if (failure != null) {
      throw failure;
    }
    final Completer<void>? gate = startGate;
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<NodeHostNativeStatus> status() async => nativeStatus;

  @override
  Stream<NodeHostRuntimeEvent> get events => _events.stream;

  void emit(NodeHostRuntimeEvent event) {
    _events.add(event);
  }

  Future<void> close() => _events.close();
}

final class _StartRequest {
  const _StartRequest(this.port, this.token);

  final int port;
  final String token;
}

final class _ReadySocket {
  const _ReadySocket(this.socket, this.reader, this.session);

  final Socket socket;
  final _LineReader reader;
  final String session;
}

final class _LineReader {
  _LineReader(Socket socket)
      : _iterator = StreamIterator<String>(
          utf8.decoder.bind(socket).transform(const LineSplitter()),
        );

  final StreamIterator<String> _iterator;

  Future<Map<String, Object?>> next({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final bool hasNext =
        await _iterator.moveNext().timeout(timeout);
    expect(hasNext, isTrue, reason: '连接提前关闭或没有等到下一帧');
    final Object? decoded = jsonDecode(_iterator.current);
    expect(decoded, isA<Map<Object?, Object?>>());
    return _stringMap(decoded);
  }

  Future<bool> nextOrDone({
    Duration timeout = const Duration(seconds: 3),
  }) =>
      _iterator.moveNext().timeout(timeout);

  Future<void> cancel() => _iterator.cancel();
}

NodeHostNativePrepared _prepared() => const NodeHostNativePrepared(
      root: '/data/root',
      scriptPath: '/data/root/ios-runtime.cjs',
      workerPath: '/data/root/worker.cjs',
      tmpDir: '/data/root/tmp',
      qqStatePath: '/data/root/qq-state',
      kugouStatePath: '/data/root/kugou-state',
      bundleVersion: '1.0.0',
      versionCode: 1,
    );

NodeHostNativeStatus _status({
  NodeHostNativeState state = NodeHostNativeState.ready,
  bool nativeLoaded = true,
  bool nativeRunning = false,
}) =>
    NodeHostNativeStatus(
      state: state,
      nativeLoaded: nativeLoaded,
      nativeRunning: nativeRunning,
      lastExitCode: null,
      port: null,
      bundleVersion: '1.0.0',
      versionCode: 1,
      root: '/data/root',
      scriptPath: '/data/root/ios-runtime.cjs',
    );

Uint8List _frame(Map<String, Object?> message) =>
    Uint8List.fromList(utf8.encode(jsonEncode(message) + '\n'));

Uint8List _outputFrame(String session, String text) => _frame(<String, Object?>{
      'type': 'output',
      'session': session,
      'data': base64Encode(utf8.encode(text)),
    });

Uint8List _stderrFrame(String session, String text) => _frame(<String, Object?>{
      'type': 'stderr',
      'session': session,
      'data': base64Encode(utf8.encode(text)),
    });

Map<String, Object?> _stringMap(Object? value) {
  expect(value, isA<Map<Object?, Object?>>());
  final Map<Object?, Object?> map = value! as Map<Object?, Object?>;
  return map.map<String, Object?>(
    (Object? key, Object? item) => MapEntry<String, Object?>(key.toString(), item),
  );
}
