/// Android NodeHost 的 Dart 侧原生通道：只映射 Kotlin 已实现的方法与事件，不伪造
/// 任何未接线的能力。
///
/// 契约来源（只读，不在本文件改动）：
/// - `android/app/src/main/kotlin/rhine/music/database/node/NodeHost.kt`
///   方法通道 `rhine.music.database/nodehost`，事件通道
///   `rhine.music.database/nodehost/events`，方法只有 prepare/start/status。
/// - `NodeStartRequest.kt`：port 1–65535；token 长度 16–512，且每个 code unit
///   都在可打印 ASCII 0x21–0x7E。
/// - `NodeHost.kt`：prepare() 阻塞到资源就绪；status() 的 state 取值为
///   not_prepared/preparing/ready/running/exited/failed；runtime-exited 事件字段
///   是 `code` 而不是 `exitCode`。
///
/// 本文件只定义可注入的原生接口 [NodeHostPlatform] 与 MethodChannel 实现，便于
/// 桥接通道在测试中使用不接触 Android 的替身。
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// NodeHost 生命周期状态；[wire] 与 Kotlin 侧逐字一致。
enum NodeHostNativeState {
  notPrepared('not_prepared'),
  preparing('preparing'),
  ready('ready'),
  running('running'),
  exited('exited'),
  failed('failed');

  const NodeHostNativeState(this.wire);

  final String wire;

  static NodeHostNativeState? tryParse(Object? value) {
    if (value is NodeHostNativeState) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    for (final NodeHostNativeState state in NodeHostNativeState.values) {
      if (state.wire == value) {
        return state;
      }
    }
    return null;
  }
}

/// `prepare()` 的成功结果。
///
/// 路径全部来自原生；Dart 不拼接、不硬编码 `/data/user/0/...`。`scriptPath` 是
/// ios-runtime.cjs（交给原生启动），`workerPath` 是 worker.cjs（写进 start 帧）。
///
/// [state] 只在原生命中 READY/RUNNING 幂等分支时返回；首次解压成功时不带
/// state。READY 并不意味着 libnode 已加载（原生会吞掉 UnsatisfiedLinkError 后
/// 继续解压），所以 [isComplete] 只表示路径齐全，不能当作“可以 start”的依据；
/// 调用方必须再用 status().nativeLoaded/nativeRunning 复核。
@immutable
final class NodeHostNativePrepared {
  const NodeHostNativePrepared({
    required this.root,
    required this.scriptPath,
    required this.workerPath,
    required this.tmpDir,
    required this.qqStatePath,
    required this.kugouStatePath,
    required this.bundleVersion,
    required this.versionCode,
    this.state,
  });

  factory NodeHostNativePrepared.fromMap(Object? value) {
    final Map<String, Object?> map = _asStringKeyedMap(value, 'prepare');
    NodeHostNativeState? state;
    if (map['state'] != null) {
      state = NodeHostNativeState.tryParse(map['state']);
      if (state == null) {
        throw NodeHostPlatformException(
          'invalid_response',
          'prepare() 返回未知 state: ${map['state']}',
        );
      }
    }
    return NodeHostNativePrepared(
      root: _requiredString(map, 'root'),
      scriptPath: _requiredString(map, 'scriptPath'),
      workerPath: _requiredString(map, 'workerPath'),
      tmpDir: _requiredString(map, 'tmpDir'),
      qqStatePath: _requiredString(map, 'qqStatePath'),
      kugouStatePath: _requiredString(map, 'kugouStatePath'),
      bundleVersion: _requiredString(map, 'bundleVersion'),
      versionCode: _requiredInt(map, 'versionCode'),
      state: state,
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

  /// 原生幂等 prepare 分支带回的状态；首次成功为 null。
  final NodeHostNativeState? state;

  /// 所有路径与版本都必须存在；空值意味着原生返回了半成品，不能继续启动。
  ///
  /// 这不检查 [state] 与 nativeLoaded，调用前仍必须做 status() 复核。
  bool get isComplete =>
      root.trim().isNotEmpty &&
      scriptPath.trim().isNotEmpty &&
      workerPath.trim().isNotEmpty &&
      tmpDir.trim().isNotEmpty &&
      qqStatePath.trim().isNotEmpty &&
      kugouStatePath.trim().isNotEmpty &&
      bundleVersion.trim().isNotEmpty;

  Map<String, Object?> toMap() => <String, Object?>{
        'root': root,
        'scriptPath': scriptPath,
        'workerPath': workerPath,
        'tmpDir': tmpDir,
        'qqStatePath': qqStatePath,
        'kugouStatePath': kugouStatePath,
        'bundleVersion': bundleVersion,
        'versionCode': versionCode,
        if (state != null) 'state': state!.wire,
      };

  @override
  String toString() =>
      'NodeHostNativePrepared(bundleVersion: $bundleVersion, versionCode: $versionCode)';
}

/// `status()` 的结果；未 prepare 时原生可能省略若干字段，因此这里允许空串/null。
@immutable
final class NodeHostNativeStatus {
  const NodeHostNativeStatus({
    required this.state,
    required this.nativeLoaded,
    required this.nativeRunning,
    required this.lastExitCode,
    required this.port,
    required this.bundleVersion,
    required this.versionCode,
    required this.root,
    required this.scriptPath,
  });

  factory NodeHostNativeStatus.fromMap(Object? value) {
    final Map<String, Object?> map = _asStringKeyedMap(value, 'status');
    final NodeHostNativeState? state = NodeHostNativeState.tryParse(map['state']);
    if (state == null) {
      throw NodeHostPlatformException(
        'invalid_response',
        'status() 返回未知 state: ${map['state']}',
      );
    }
    return NodeHostNativeStatus(
      state: state,
      nativeLoaded: _requiredBool(map, 'nativeLoaded'),
      nativeRunning: _requiredBool(map, 'nativeRunning'),
      lastExitCode: _optionalInt(map, 'lastExitCode'),
      port: _optionalInt(map, 'port'),
      bundleVersion: _optionalString(map, 'bundleVersion'),
      versionCode: _optionalInt(map, 'versionCode') ?? 0,
      root: _optionalString(map, 'root'),
      scriptPath: _optionalString(map, 'scriptPath'),
    );
  }

  final NodeHostNativeState state;
  final bool nativeLoaded;
  final bool nativeRunning;
  final int? lastExitCode;
  final int? port;
  final String bundleVersion;
  final int versionCode;
  final String root;
  final String scriptPath;

  /// 原生库已加载、没有可复用运行时，且 state 正好是 READY。
  ///
  /// Kotlin start() 只接受 READY && nativeLoaded；PREPARING 虽然可能已加载
  /// libnode，仍会以 not_prepared 失败，NOT_PREPARED/FAILED 同理；RUNNING 和
  /// EXITED 会被 Kotlin 显式拒绝。Dart 额外要求 !nativeRunning，是为了在原生
  /// 字段不一致时 fail-closed，而不是重复 Kotlin 的判据。
  bool get canStart =>
      nativeLoaded && !nativeRunning && state == NodeHostNativeState.ready;

  /// libnode 已退出或原生加载失败，同进程无法恢复。
  bool get isTerminal => state == NodeHostNativeState.exited || state == NodeHostNativeState.failed;

  @override
  String toString() => 'NodeHostNativeStatus(state: ${state.wire}, nativeLoaded: $nativeLoaded)';
}

/// EventChannel 的 type 取值；未知类型保留为 [unknown]，不猜测语义。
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
    if (value is NodeHostEventType) {
      return value;
    }
    if (value is! String) {
      return NodeHostEventType.unknown;
    }
    for (final NodeHostEventType type in NodeHostEventType.values) {
      if (type.wire == value) {
        return type;
      }
    }
    return NodeHostEventType.unknown;
  }
}

/// 原生推送的事件。
@immutable
final class NodeHostRuntimeEvent {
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
    final Map<String, Object?> map = _asStringKeyedMap(value, 'event');
    return NodeHostRuntimeEvent(
      type: NodeHostEventType.parse(map['type']),
      bytes: _eventInt(map, 'bytes'),
      total: _eventInt(map, 'total'),
      bundleVersion: _optionalString(map, 'bundleVersion'),
      message: _optionalString(map, 'message'),
      port: _eventInt(map, 'port'),
      // Kotlin 的 runtime-exited 字段是 code；旧代码曾误读 exitCode。
      exitCode: _eventInt(map, 'code'),
    );
  }

  final NodeHostEventType type;
  final int? bytes;
  final int? total;
  final String bundleVersion;
  final String message;
  final int? port;
  final int? exitCode;

  @override
  String toString() => 'NodeHostRuntimeEvent(type: ${type.wire}, code: $exitCode)';
}

/// 原生方法失败；[code] 保留 Kotlin 的 not_attached/prepare_failed/... 错误码。
@immutable
final class NodeHostPlatformException implements Exception {
  const NodeHostPlatformException(this.code, this.message, [this.details]);

  final String code;
  final String message;
  final Object? details;

  @override
  String toString() => 'NodeHostPlatformException($code): $message';
}

/// 可注入的原生通道；生产使用 [MethodChannelNodeHostPlatform]，测试可使用替身。
abstract interface class NodeHostPlatform {
  /// 解包 Node 运行时；Kotlin 侧幂等，阻塞到资源就绪或失败。
  Future<NodeHostNativePrepared> prepare();

  /// 把 Dart 已绑定的回环端口与一次性令牌交给原生。
  Future<void> start({required int port, required String token});

  /// 当前原生状态；用于 start 前检查 nativeLoaded 与诊断。
  Future<NodeHostNativeStatus> status();

  /// 原生事件流；runtime-exited 是进程内终态。
  Stream<NodeHostRuntimeEvent> get events;
}

/// Android MethodChannel 实现；其他平台会以 `not_attached` 失败。
final class MethodChannelNodeHostPlatform implements NodeHostPlatform {
  MethodChannelNodeHostPlatform({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _method = methodChannel ?? const MethodChannel(methodChannelName),
        _event = eventChannel ?? const EventChannel(eventChannelName);

  static const String methodChannelName = 'rhine.music.database/nodehost';
  static const String eventChannelName = 'rhine.music.database/nodehost/events';

  static const String prepareMethod = 'prepare';
  static const String startMethod = 'start';
  static const String statusMethod = 'status';

  final MethodChannel _method;
  final EventChannel _event;

  /// EventChannel 每次 receiveBroadcastStream 都会新建原生订阅；这里只建一次。
  ///
  /// 注意：EventChannel 的原生 handler 按通道名全局注册，同一通道名只应存在
  /// 一个 [MethodChannelNodeHostPlatform] 实例并只 listen 一次。
  late final Stream<NodeHostRuntimeEvent> _events = _event
      .receiveBroadcastStream()
      .map<NodeHostRuntimeEvent>(NodeHostRuntimeEvent.fromEvent)
      .handleError((Object error, StackTrace stackTrace) {
    Error.throwWithStackTrace(_mapPlatformError(error), stackTrace);
  });

  @override
  Future<NodeHostNativePrepared> prepare() async {
    final Object? raw = await _guard(
      () => _method.invokeMethod<Object?>(prepareMethod),
    );
    final Map<String, Object?> map = _asStringKeyedMap(raw, 'prepare');
    if (map.isEmpty) {
      throw const NodeHostPlatformException('invalid_response', 'prepare() 未返回运行时信息');
    }
    return NodeHostNativePrepared.fromMap(map);
  }

  @override
  Future<void> start({required int port, required String token}) async {
    final bool? started = await _guard(
      () => _method.invokeMethod<bool>(startMethod, <String, Object?>{
        'port': port,
        'token': token,
      }),
    );
    if (started != true) {
      throw const NodeHostPlatformException('start_failed', 'Node 运行时未确认启动');
    }
  }

  @override
  Future<NodeHostNativeStatus> status() async {
    final Object? raw = await _guard(
      () => _method.invokeMethod<Object?>(statusMethod),
    );
    final Map<String, Object?> map = _asStringKeyedMap(raw, 'status');
    if (map.isEmpty) {
      throw const NodeHostPlatformException('invalid_response', 'status() 未返回原生状态');
    }
    return NodeHostNativeStatus.fromMap(map);
  }

  @override
  Stream<NodeHostRuntimeEvent> get events => _events;

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on MissingPluginException {
      throw const NodeHostPlatformException('not_attached', 'NodeHost 仅在 Android 宿主中可用');
    } on PlatformException catch (error) {
      throw NodeHostPlatformException(error.code, error.message ?? '', error.details);
    }
  }
}

/// token 生成与校验；与 NodeStartRequest.kt 的约束逐条对应。
abstract final class NodeHostNativeToken {
  static const int tokenBytes = 32;
  static const int minLength = 16;
  static const int maxLength = 512;

  /// 384 字节经 base64url 恰好是 512 个字符；再大会生成自己都校验不过的 token。
  static const int maxBytes = 384;
  static const int printableMin = 0x21;
  static const int printableMax = 0x7e;

  static final Random _random = Random.secure();

  /// 生成 base64url（去 `=` 填充）；默认 32 字节即 43 个可打印字符。
  static String generate({int bytes = tokenBytes}) {
    if (bytes < 1) {
      throw ArgumentError.value(bytes, 'bytes', 'token 字节数必须为正数');
    }
    if (bytes > maxBytes) {
      throw ArgumentError.value(
        bytes,
        'bytes',
        'token 字节数不能超过 $maxBytes，否则长度会超过 $maxLength',
      );
    }
    final List<int> data = List<int>.generate(bytes, (_) => _random.nextInt(256));
    return base64UrlEncode(data).replaceAll('=', '');
  }

  /// 与原生同规则：长度 16–512，且每个 code unit 都在 0x21–0x7E。
  static bool isValid(String token) {
    if (token.length < minLength || token.length > maxLength) {
      return false;
    }
    for (final int unit in token.codeUnits) {
      if (unit < printableMin || unit > printableMax) {
        return false;
      }
    }
    return true;
  }
}

Object _mapPlatformError(Object error) {
  if (error is NodeHostPlatformException) {
    return error;
  }
  if (error is MissingPluginException) {
    return const NodeHostPlatformException('not_attached', 'NodeHost 仅在 Android 宿主中可用');
  }
  if (error is PlatformException) {
    return NodeHostPlatformException(error.code, error.message ?? '', error.details);
  }
  return error;
}

Map<String, Object?> _asStringKeyedMap(Object? value, String what) {
  if (value is! Map) {
    throw NodeHostPlatformException(
      'invalid_response',
      '$what 结果不是 Map: ${value.runtimeType}',
    );
  }
  final Map<String, Object?> result = <String, Object?>{};
  value.forEach((Object? key, Object? item) {
    result[key.toString()] = item;
  });
  return result;
}

String _requiredString(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is String && value.trim().isNotEmpty) {
    return value;
  }
  throw NodeHostPlatformException('invalid_response', '缺少字符串字段 $key');
}

String _optionalString(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  return value is String ? value : '';
}

int _requiredInt(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  final int? parsed = _asInt(value);
  if (parsed != null) {
    return parsed;
  }
  throw NodeHostPlatformException('invalid_response', '缺少整数字段 $key');
}

int? _optionalInt(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) {
    return null;
  }
  final int? parsed = _asInt(value);
  if (parsed == null) {
    throw NodeHostPlatformException('invalid_response', '字段 $key 不是整数');
  }
  return parsed;
}

int? _eventInt(Map<String, Object?> map, String key) => _optionalInt(map, key);

bool _requiredBool(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is bool) {
    return value;
  }
  throw NodeHostPlatformException('invalid_response', '缺少布尔字段 $key');
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    final double asDouble = value.toDouble();
    if (asDouble.isFinite && asDouble == asDouble.roundToDouble()) {
      return asDouble.toInt();
    }
  }
  return null;
}
