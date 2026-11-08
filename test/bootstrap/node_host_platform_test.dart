import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bootstrap/node_host_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, Object?> preparedMap() => <String, Object?>{
        'root': '/data/user/0/rhine/files/node',
        'scriptPath': '/data/user/0/rhine/files/node/ios-runtime.cjs',
        'workerPath': '/data/user/0/rhine/files/node/worker.cjs',
        'tmpDir': '/data/user/0/rhine/cache/node-tmp',
        'qqStatePath': '/data/user/0/rhine/files/qq-device-state.json',
        'kugouStatePath': '/data/user/0/rhine/files/kugou-device-state.json',
        'bundleVersion': '1.2.3',
        'versionCode': 42,
        'state': 'ready',
      };

  Map<String, Object?> statusMap() => <String, Object?>{
        'state': 'running',
        'nativeLoaded': true,
        'nativeRunning': true,
        'lastExitCode': 7,
        'port': 32123,
        'bundleVersion': '1.2.3',
        'versionCode': 42,
        'root': '/data/user/0/rhine/files/node',
        'scriptPath': '/data/user/0/rhine/files/node/ios-runtime.cjs',
      };

  group('NodeHostNativePrepared', () {
    test('parses every native field', () {
      final NodeHostNativePrepared prepared = NodeHostNativePrepared.fromMap(preparedMap());
      expect(prepared.root, '/data/user/0/rhine/files/node');
      expect(prepared.scriptPath, endsWith('ios-runtime.cjs'));
      expect(prepared.workerPath, endsWith('worker.cjs'));
      expect(prepared.tmpDir, endsWith('node-tmp'));
      expect(prepared.qqStatePath, endsWith('qq-device-state.json'));
      expect(prepared.kugouStatePath, endsWith('kugou-device-state.json'));
      expect(prepared.bundleVersion, '1.2.3');
      expect(prepared.versionCode, 42);
      expect(prepared.state, NodeHostNativeState.ready);
      expect(prepared.isComplete, isTrue);
    });

    test('rejects a missing or blank path instead of inventing one', () {
      final Map<String, Object?> missing = preparedMap()..remove('workerPath');
      expect(
        () => NodeHostNativePrepared.fromMap(missing),
        throwsA(isA<NodeHostPlatformException>()
            .having((NodeHostPlatformException e) => e.code, 'code', 'invalid_response')),
      );
      final Map<String, Object?> blank = preparedMap()..['tmpDir'] = '   ';
      expect(() => NodeHostNativePrepared.fromMap(blank), throwsA(isA<NodeHostPlatformException>()));
    });

    test('isComplete is false when a path is empty', () {
      const NodeHostNativePrepared prepared = NodeHostNativePrepared(
        root: '/r',
        scriptPath: '/r/ios-runtime.cjs',
        workerPath: '',
        tmpDir: '/r/tmp',
        qqStatePath: '/r/qq.json',
        kugouStatePath: '/r/kugou.json',
        bundleVersion: '1.0.0',
        versionCode: 1,
      );
      expect(prepared.isComplete, isFalse);
    });

    test('toMap round-trips the native fields including the optional state', () {
      final NodeHostNativePrepared prepared = NodeHostNativePrepared.fromMap(preparedMap());
      expect(prepared.toMap(), preparedMap());
    });

    test('first successful prepare has no state and is still complete', () {
      final Map<String, Object?> first = preparedMap()..remove('state');
      final NodeHostNativePrepared prepared = NodeHostNativePrepared.fromMap(first);
      expect(prepared.state, isNull);
      expect(prepared.isComplete, isTrue);
      expect(prepared.toMap().containsKey('state'), isFalse);
    });

    test('rejects an unknown optional state', () {
      final Map<String, Object?> bad = preparedMap()..['state'] = 'zombie';
      expect(
        () => NodeHostNativePrepared.fromMap(bad),
        throwsA(isA<NodeHostPlatformException>()),
      );
    });
  });

  group('NodeHostNativeStatus', () {
    test('parses running status', () {
      final NodeHostNativeStatus status = NodeHostNativeStatus.fromMap(statusMap());
      expect(status.state, NodeHostNativeState.running);
      expect(status.nativeLoaded, isTrue);
      expect(status.nativeRunning, isTrue);
      expect(status.lastExitCode, 7);
      expect(status.port, 32123);
      expect(status.bundleVersion, '1.2.3');
      expect(status.versionCode, 42);
      expect(status.canStart, isFalse);
      expect(status.isTerminal, isFalse);
    });

    test('canStart is true only for READY with native loaded and not running', () {
      NodeHostNativeStatus statusOf(String state) => NodeHostNativeStatus.fromMap(<String, Object?>{
            'state': state,
            'nativeLoaded': true,
            'nativeRunning': false,
          });
      expect(statusOf('ready').canStart, isTrue);
      expect(statusOf('preparing').canStart, isFalse);
      expect(statusOf('not_prepared').canStart, isFalse);
      expect(statusOf('failed').canStart, isFalse);
      expect(statusOf('exited').canStart, isFalse);
      expect(
        NodeHostNativeStatus.fromMap(<String, Object?>{
          'state': 'running',
          'nativeLoaded': true,
          'nativeRunning': true,
        }).canStart,
        isFalse,
      );
      expect(
        NodeHostNativeStatus.fromMap(<String, Object?>{
          'state': 'ready',
          'nativeLoaded': false,
          'nativeRunning': false,
        }).canStart,
        isFalse,
      );
    });

    test('accepts the sparse status native returns before prepare', () {
      final NodeHostNativeStatus status = NodeHostNativeStatus.fromMap(<String, Object?>{
        'state': 'not_prepared',
        'nativeLoaded': false,
        'nativeRunning': false,
        'lastExitCode': null,
        'port': null,
      });
      expect(status.state, NodeHostNativeState.notPrepared);
      expect(status.bundleVersion, '');
      expect(status.root, '');
      expect(status.lastExitCode, isNull);
      expect(status.canStart, isFalse);
    });

    test('exited is terminal and cannot start in-process', () {
      final NodeHostNativeStatus status = NodeHostNativeStatus.fromMap(<String, Object?>{
        'state': 'exited',
        'nativeLoaded': true,
        'nativeRunning': false,
      });
      expect(status.isTerminal, isTrue);
      expect(status.canStart, isFalse);
    });

    test('rejects unknown states and missing booleans', () {
      expect(
        () => NodeHostNativeStatus.fromMap(<String, Object?>{'state': 'zombie'}),
        throwsA(isA<NodeHostPlatformException>()),
      );
      expect(
        () => NodeHostNativeStatus.fromMap(<String, Object?>{
          'state': 'ready',
          'nativeRunning': false,
        }),
        throwsA(isA<NodeHostPlatformException>()),
      );
    });
  });

  group('NodeHostRuntimeEvent', () {
    test('runtime-exited reads the native code field', () {
      final NodeHostRuntimeEvent event = NodeHostRuntimeEvent.fromEvent(<String, Object?>{
        'type': 'runtime-exited',
        'code': 134,
      });
      expect(event.type, NodeHostEventType.runtimeExited);
      expect(event.exitCode, 134);
    });

    test('runtime-started carries the port and unknown types stay unknown', () {
      final NodeHostRuntimeEvent started = NodeHostRuntimeEvent.fromEvent(<String, Object?>{
        'type': 'runtime-started',
        'port': 41234,
      });
      expect(started.type, NodeHostEventType.runtimeStarted);
      expect(started.port, 41234);
      expect(
        NodeHostRuntimeEvent.fromEvent(<String, Object?>{'type': 'future-event'}).type,
        NodeHostEventType.unknown,
      );
      expect(NodeHostRuntimeEvent.fromEvent(null).type, NodeHostEventType.unknown);
    });
  });

  group('NodeHostNativeToken', () {
    test('generates base64url tokens accepted by the Kotlin rules', () {
      final String token = NodeHostNativeToken.generate();
      expect(token.length, 43);
      expect(token.contains('='), isFalse);
      expect(NodeHostNativeToken.isValid(token), isTrue);
    });

    test('generates distinct tokens', () {
      final Set<String> tokens = <String>{
        for (int i = 0; i < 16; i++) NodeHostNativeToken.generate(),
      };
      expect(tokens.length, 16);
    });

    test('enforces length 16..512 and printable ASCII 0x21..0x7E', () {
      expect(NodeHostNativeToken.isValid(List<String>.filled(15, 'a').join()), isFalse);
      expect(NodeHostNativeToken.isValid(List<String>.filled(16, 'a').join()), isTrue);
      expect(NodeHostNativeToken.isValid(List<String>.filled(512, 'a').join()), isTrue);
      expect(NodeHostNativeToken.isValid(List<String>.filled(513, 'a').join()), isFalse);
      final String fifteen = List<String>.filled(15, 'a').join();
      expect(NodeHostNativeToken.isValid('${fifteen} '), isFalse);
      expect(NodeHostNativeToken.isValid('${fifteen}\x7f'), isFalse);
      expect(NodeHostNativeToken.isValid('${fifteen}\u0080'), isFalse);
      expect(NodeHostNativeToken.isValid(List<String>.filled(16, '~').join()), isTrue);
      expect(() => NodeHostNativeToken.generate(bytes: 0), throwsArgumentError);
      final String largest = NodeHostNativeToken.generate(bytes: NodeHostNativeToken.maxBytes);
      expect(largest.length, 512);
      expect(NodeHostNativeToken.isValid(largest), isTrue);
      expect(() => NodeHostNativeToken.generate(bytes: 385), throwsArgumentError);
    });
  });

  group('MethodChannelNodeHostPlatform', () {
    test('uses the Kotlin channel and method names verbatim', () {
      expect(MethodChannelNodeHostPlatform.methodChannelName, 'rhine.music.database/nodehost');
      expect(MethodChannelNodeHostPlatform.eventChannelName, 'rhine.music.database/nodehost/events');
      expect(MethodChannelNodeHostPlatform.prepareMethod, 'prepare');
      expect(MethodChannelNodeHostPlatform.startMethod, 'start');
      expect(MethodChannelNodeHostPlatform.statusMethod, 'status');
    });

    const MethodChannel channel = MethodChannel('test/nodehost');
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('prepare maps the native payload', () async {
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        expect(call.method, 'prepare');
        return preparedMap();
      });
      final MethodChannelNodeHostPlatform platform =
          MethodChannelNodeHostPlatform(methodChannel: channel);
      final NodeHostNativePrepared prepared = await platform.prepare();
      expect(prepared.workerPath, endsWith('worker.cjs'));
    });

    test('start sends exactly port and token', () async {
      int? seenPort;
      String? seenToken;
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == 'start') {
          final Map<Object?, Object?> arguments = call.arguments as Map<Object?, Object?>;
          seenPort = arguments['port'] as int?;
          seenToken = arguments['token'] as String?;
          return true;
        }
        return null;
      });
      final MethodChannelNodeHostPlatform platform =
          MethodChannelNodeHostPlatform(methodChannel: channel);
      await platform.start(port: 39321, token: 'abcdefghijklmnop');
      expect(seenPort, 39321);
      expect(seenToken, 'abcdefghijklmnop');
    });

    test('status maps the native payload', () async {
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        expect(call.method, 'status');
        return statusMap();
      });
      final MethodChannelNodeHostPlatform platform =
          MethodChannelNodeHostPlatform(methodChannel: channel);
      final NodeHostNativeStatus status = await platform.status();
      expect(status.state, NodeHostNativeState.running);
      expect(status.port, 32123);
    });

    test('preserves PlatformException codes', () async {
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        throw PlatformException(code: 'already_running', message: 'worker alive');
      });
      final MethodChannelNodeHostPlatform platform =
          MethodChannelNodeHostPlatform(methodChannel: channel);
      await expectLater(
        platform.start(port: 39321, token: 'abcdefghijklmnop'),
        throwsA(isA<NodeHostPlatformException>()
            .having((NodeHostPlatformException e) => e.code, 'code', 'already_running')),
      );
    });

    test('maps EventChannel errors to the typed platform exception', () async {
      const EventChannel eventChannel = EventChannel('test/nodehost/events');
      messenger.setMockStreamHandler(
        eventChannel,
        MockStreamHandler.inline(
          onListen: (Object? arguments, MockStreamHandlerEventSink events) {
            events.error(code: 'native_unavailable', message: 'libnode missing');
          },
        ),
      );
      addTearDown(() => messenger.setMockStreamHandler(eventChannel, null));
      final MethodChannelNodeHostPlatform platform = MethodChannelNodeHostPlatform(
        methodChannel: channel,
        eventChannel: eventChannel,
      );
      await expectLater(
        platform.events.first,
        throwsA(isA<NodeHostPlatformException>()
            .having((NodeHostPlatformException e) => e.code, 'code', 'native_unavailable')),
      );
    });

    test('maps MissingPluginException to not_attached', () async {
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        throw MissingPluginException();
      });
      final MethodChannelNodeHostPlatform platform =
          MethodChannelNodeHostPlatform(methodChannel: channel);
      await expectLater(
        platform.prepare(),
        throwsA(isA<NodeHostPlatformException>()
            .having((NodeHostPlatformException e) => e.code, 'code', 'not_attached')),
      );
    });

    test('rejects a start result other than true', () async {
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async => false);
      final MethodChannelNodeHostPlatform platform =
          MethodChannelNodeHostPlatform(methodChannel: channel);
      await expectLater(
        platform.start(port: 39321, token: 'abcdefghijklmnop'),
        throwsA(isA<NodeHostPlatformException>()
            .having((NodeHostPlatformException e) => e.code, 'code', 'start_failed')),
      );
    });
  });
}