import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// NodeHost 生命周期状态；线字符串与 Kotlin 侧一致。
enum NodeHostState {
  notPrepared('not_prepared'),
  preparing('preparing'),
  ready('ready'),
  running('running'),
  exited('exited'),
  failed('failed'),
  unknown('unknown');

  const NodeHostState(this.wire);

  final String wire;

  static NodeHostState parse(Object? value) {
    if (value is! String) {
      return NodeHostState.unknown;
    }
    for (final state in NodeHostState.values) {
      if (state.wire == value) {
        return state;
      }
    }
    return NodeHostState.unknown;
  }
}

/// `prepare()` 返回的已解包运行时信息。
@immutable
class NodeHostPrepared {
  const NodeHostPrepared({
    required this.root,
    required this.scriptPath,
    required this.workerPath,
    required this.tmpDir,
    required this.qqStatePath,
    required this.kugouStatePath,
    required this.bundleVersion,
    required this.versionCode,
  });

  factory NodeHostPrepared.fromMap(Map<Object?, Object?> map) {
    return NodeHostPrepared(
      root: _string(map, 'root'),
      scriptPath: _string(map, 'scriptPath'),
      workerPath: _string(map, 'workerPath'),
      tmpDir: _string(map, 'tmpDir'),
      qqStatePath: _string(map, 'qqStatePath'),
      kugouStatePath: _string(map, 'kugouStatePath'),
      bundleVersion: _string(map, 'bundleVersion'),
      versionCode: _int(map, 'versionCode'),
    );
  }

  final String root;
  final String scriptPath;
  final String workerPath;
  final String tmpDir;
  final String qqStatePath;
  final String kugouStatePath;
  final String bundleVersion;
  final int versionCode;

  bool get isComplete =>
      root.isNotEmpty &&
      scriptPath.isNotEmpty &&
      workerPath.isNotEmpty &&
      tmpDir.isNotEmpty &&
      qqStatePath.isNotEmpty &&
      kugouStatePath.isNotEmpty;

  @override
  String toString() =>
      'NodeHostPrepared(bundleVersion: $bundleVersion, versionCode: $versionCode)';
}

/// `status()` 返回的原生运行时状态。
@immutable
class NodeHostStatus {
  const NodeHostStatus({
    required this.state,
    required this.nativeLoaded,
    required this.nativeRunning,
    required this.lastExitCode,
    required this.bundleVersion,
    required this.versionCode,
    required this.root,
    required this.scriptPath,
  });

  factory NodeHostStatus.fromMap(Map<Object?, Object?> map) {
    return NodeHostStatus(
      state: NodeHostState.parse(map['state']),
      nativeLoaded: map['nativeLoaded'] == true,
      nativeRunning: map['nativeRunning'] == true,
      lastExitCode: map['lastExitCode'] is int ? map['lastExitCode']! as int : null,
      bundleVersion: _string(map, 'bundleVersion'),
      versionCode: _int(map, 'versionCode'),
      root: _string(map, 'root'),
      scriptPath: _string(map, 'scriptPath'),
    );
  }

  final NodeHostState state;
  final bool nativeLoaded;
  final bool nativeRunning;
  final int? lastExitCode;
  final String bundleVersion;
  final int versionCode;
  final String root;
  final String scriptPath;

  @override
  String toString() => 'NodeHostStatus(state: ${state.wire})';
}

/// EventChannel 事件的类型。
enum NodeHostEventType {
  prepareStarted('prepare-started'),
  extractProgress('extract-progress'),
  prepareFinished('prepare-finished'),
  prepareFailed('prepare-failed'),
  runtimeStarted('runtime-started'),
  runtimeExited('runtime-exited'),
  unknown('unknown');

  const NodeHostEventType(this.wire);

  final String wire;

  static NodeHostEventType parse(Object? value) {
    if (value is! String) {
      return NodeHostEventType.unknown;
    }
    for (final type in NodeHostEventType.values) {
      if (type.wire == value) {
        return type;
      }
    }
    return NodeHostEventType.unknown;
  }
}

/// 原生 NodeHost 推送的事件；按类型携带不同字段。
@immutable
class NodeHostRuntimeEvent {
  const NodeHostRuntimeEvent({
    required this.type,
    this.bytes,
    this.total,
    this.bundleVersion = '',
    this.message = '',
    this.port,
    this.exitCode,
  });

  factory NodeHostRuntimeEvent.fromEvent(Object? value) {
    if (value is! Map) {
      return const NodeHostRuntimeEvent(type: NodeHostEventType.unknown);
    }
    return NodeHostRuntimeEvent(
      type: NodeHostEventType.parse(value['type']),
      bytes: value['bytes'] is int ? value['bytes']! as int : null,
      total: value['total'] is int ? value['total']! as int : null,
      bundleVersion: _string(value, 'bundleVersion'),
      message: _string(value, 'message'),
      port: value['port'] is int ? value['port']! as int : null,
      // Kotlin 的 runtime-exited 使用 'code'，不是 'exitCode'。
      exitCode: value['code'] is int ? value['code']! as int : null,
    );
  }

  final NodeHostEventType type;
  final int? bytes;
  final int? total;
  final String bundleVersion;
  final String message;
  final int? port;
  final int? exitCode;
}

/// NodeHost 调用失败；[code] 保留 Kotlin 侧错误码（not_attached/prepare_failed 等）。
class NodeHostException implements Exception {
  const NodeHostException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'NodeHostException($code): $message';
}

/// Flutter 侧对 Android NodeHost 的最小接口。
///
/// 只暴露 prepare/start/status/events；不包含任何平台实现细节，便于测试替身。
abstract interface class NodeHostChannel {
  /// 解包 Node 运行时；可重复调用，Kotlin 侧幂等。
  Future<NodeHostPrepared> prepare();

  /// 把 Dart 已绑定的回环端口与一次性令牌交给 NodeHost。
  Future<void> start({required int port, required String token});

  /// 当前原生状态，用于诊断页与失败恢复。
  Future<NodeHostStatus> status();

  /// 解包与运行时生命周期事件。
  Stream<NodeHostRuntimeEvent> get events;
}

/// Android MethodChannel 实现；prepare/start/status 在其他平台会以
/// `not_attached` 失败，[events] 仅返回空事件流。
class MethodChannelNodeHost implements NodeHostChannel {
  MethodChannelNodeHost({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _method = methodChannel ?? const MethodChannel(channelName),
        _event = eventChannel ?? const EventChannel(eventChannelName);

  static const String channelName = 'rhine.music.database/nodehost';
  static const String eventChannelName = 'rhine.music.database/nodehost/events';

  final MethodChannel _method;
  final EventChannel _event;

  /// EventChannel 每次 receiveBroadcastStream 都会新建订阅并覆盖 native sink；
  /// 这里只创建一次，保证多个消费者共享同一条流。
  late final Stream<NodeHostRuntimeEvent> _events = _event
      .receiveBroadcastStream()
      .map<NodeHostRuntimeEvent>(NodeHostRuntimeEvent.fromEvent);

  @override
  Future<NodeHostPrepared> prepare() async {
    final Map<String, Object?>? map = await _guard(
      () => _method.invokeMapMethod<String, Object?>('prepare'),
    );
    if (map == null || map.isEmpty) {
      throw const NodeHostException('prepare_failed', 'prepare() 未返回运行时信息');
    }
    return NodeHostPrepared.fromMap(map);
  }

  @override
  Future<void> start({required int port, required String token}) async {
    final bool? started = await _guard(
      () => _method.invokeMethod<bool>('start', <String, Object?>{
        'port': port,
        'token': token,
      }),
    );
    if (started != true) {
      throw const NodeHostException('start_failed', 'Node 运行时未确认启动');
    }
  }

  @override
  Future<NodeHostStatus> status() async {
    final Map<String, Object?>? map = await _guard(
      () => _method.invokeMapMethod<String, Object?>('status'),
    );
    if (map == null || map.isEmpty) {
      throw const NodeHostException('not_prepared', 'status() 无原生状态');
    }
    return NodeHostStatus.fromMap(map);
  }

  @override
  Stream<NodeHostRuntimeEvent> get events => _events;

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on MissingPluginException {
      throw const NodeHostException(
        'not_attached',
        'NodeHost 仅在 Android 宿主中可用',
      );
    } on PlatformException catch (error) {
      throw NodeHostException(error.code, error.message ?? '');
    }
  }
}

String _string(Map<Object?, Object?> map, String key) {
  final Object? value = map[key];
  return value is String ? value : '';
}

int _int(Map<Object?, Object?> map, String key) {
  final Object? value = map[key];
  return value is int ? value : 0;
}
