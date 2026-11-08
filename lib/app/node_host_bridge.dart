/// NodeHost 通道：把 `android/app/src/main/kotlin/rhine/music/database/node`
/// 的原生契约固定到 Dart 侧，并把“尚未接线”表达成会抛出的显式失败。
///
/// 契约来源（只读，不在本文件改动）：
/// - NodeHost.kt：方法通道 `rhine.music.database/nodehost`，
///   事件通道 `rhine.music.database/nodehost/events`，方法只有 prepare/start/status。
/// - NodeStartRequest.kt：token 16–512 且全部落在 0x21–0x7E，port 1–65535。
/// - nodehost.cpp：argv = script / port / token；原生不读 env。
/// - MusicBridge/ios-runtime.cjs：Node 反向连接后在首帧发送 `{token}`；随后宿主的
///   `start` 帧携带 session / script / env / stderrLog，运行时把 env 写到 worker
///   脚本旁的 host-env.json（nodejs-mobile 丢弃 Worker 的 env 与 workerData）。
/// - docs/superpowers/reports/flutter-android-m0-checklist.md §5：Dart 先 bind，
///   原生只负责启动，不监听端口。
///
/// 静态阶段的边界：状态页只读 [NodeHostContract.facts] 与 [NodeHostWiring] 口径；
/// 本文件的 token 生成器、prepare/status 解析器与 start 帧仍没有调用方。它们是
/// 下一阶段接线的唯一入口，本阶段不执行、也不伪造任何成功结果。
library;

import 'dart:convert';
import 'dart:math';

import '../bridge/bridge.dart';
import '../features/accounts/domain/account_scope.dart';

/// 原生契约的逐字映射；状态页直接展示这些值，避免文档与实现各写一份。
abstract final class NodeHostContract {
  static const String methodChannel = 'rhine.music.database/nodehost';
  static const String eventChannel = 'rhine.music.database/nodehost/events';

  static const String prepare = 'prepare';
  static const String start = 'start';
  static const String status = 'status';

  /// EventChannel 的 type 取值。
  static const List<String> eventTypes = <String>[
    'prepare-started',
    'extract-progress',
    'prepare-finished',
    'prepare-failed',
    'runtime-started',
    'runtime-exited',
  ];

  /// status() 里 state 的全部取值。
  static const List<String> states = <String>[
    'not_prepared',
    'preparing',
    'ready',
    'running',
    'exited',
    'failed',
  ];

  /// 原生 error code；Dart 侧只透传，不重命名。
  static const List<String> errorCodes = <String>[
    'busy',
    'not_prepared',
    'prepare_failed',
    'not_attached',
    'invalid_arguments',
    'native_unavailable',
    'already_running',
    'runtime_exited',
    'start_failed',
  ];

  /// prepare() 返回的 Map 键。
  static const List<String> preparedKeys = <String>[
    'root',
    'scriptPath',
    'workerPath',
    'tmpDir',
    'qqStatePath',
    'kugouStatePath',
    'bundleVersion',
    'versionCode',
  ];

  /// status() 返回的 Map 键。
  static const List<String> statusKeys = <String>[
    'state',
    'nativeLoaded',
    'nativeRunning',
    'lastExitCode',
    'port',
    'bundleVersion',
    'versionCode',
    'root',
    'scriptPath',
  ];

  static const int tokenMinLength = 16;
  static const int tokenMaxLength = 512;
  static const int tokenBytes = 32;

  /// 原生只接受可打印 ASCII：token 里不能出现空白、NUL 或控制字符。
  static const int printableMin = 0x21;
  static const int printableMax = 0x7e;

  static const int minPort = 1;
  static const int maxPort = 65535;

  /// Dart 侧先 bind 的地址与端口；0 表示由内核分配临时端口后再交给原生。
  static const String loopbackHost = '127.0.0.1';
  static const int ephemeralPort = 0;

  static const String envTmpDir = 'TMPDIR';
  static const String envQqStatePath = 'RHINE_QQ_DEVICE_STATE_PATH';
  static const String envKugouStatePath = 'RHINE_KUGOU_DEVICE_STATE_PATH';
  static const String envKugouEdition = 'RHINE_KUGOU_EDITION';

  /// 运行时落盘的文件名，位置是 worker 脚本同目录。
  static const String hostEnvFileName = 'host-env.json';

  /// 握手与 start 帧的字段名。
  static const String tokenField = 'token';
  static const String startFrameType = 'start';

  /// 状态页展示用；由上面的常量拼出，避免文档与实现各写一份。
  ///
  /// 这里只陈述契约，不代表任何一项已经接线。
  static List<NodeHostContractFact> get facts => <NodeHostContractFact>[
        const NodeHostContractFact('方法通道', methodChannel),
        const NodeHostContractFact('事件通道', eventChannel),
        const NodeHostContractFact('方法', prepare + ' / ' + start + ' / ' + status),
        NodeHostContractFact('事件', eventTypes.join(' / ')),
        NodeHostContractFact(
          'token',
          '握手首帧 {"' +
              tokenField +
              '": …}；长度 ' +
              tokenMinLength.toString() +
              '–' +
              tokenMaxLength.toString() +
              '，仅可打印 ASCII（0x' +
              printableMin.toRadixString(16) +
              '–0x' +
              printableMax.toRadixString(16) +
              '）',
        ),
        NodeHostContractFact(
          '端口',
          'Dart 先 ServerSocket.bind(' +
              loopbackHost +
              ', ' +
              ephemeralPort.toString() +
              ')；原生接受的端口范围 ' +
              minPort.toString() +
              '–' +
              maxPort.toString(),
        ),
        NodeHostContractFact('状态', states.join(' / ')),
        NodeHostContractFact('错误码', errorCodes.join(' / ')),
        NodeHostContractFact('prepare 返回键', preparedKeys.join(' / ')),
        NodeHostContractFact('status 返回键', statusKeys.join(' / ')),
        const NodeHostContractFact(
          'env 键',
          envTmpDir +
              ' / ' +
              envQqStatePath +
              ' / ' +
              envKugouStatePath +
              ' / ' +
              envKugouEdition,
        ),
        NodeHostContractFact(
          'env 传输',
          '随 socket 的 ' +
              startFrameType +
              ' 帧发送；运行时写到 worker 旁的 ' +
              hostEnvFileName,
        ),
      ];
}

/// 一条可展示的契约事实。
final class NodeHostContractFact {
  const NodeHostContractFact(this.title, this.value);

  final String title;
  final String value;
}

/// 契约被违反（原生返回结构与 Dart 期望不一致）时抛出；绝不猜测缺省值。
final class NodeHostContractViolation implements Exception {
  const NodeHostContractViolation(this.message);

  final String message;

  @override
  String toString() => 'NodeHostContractViolation: ' + message;
}

/// 传输层未接线；任何调用都得到它，而不是假的成功。
final class NodeHostNotWired implements Exception {
  const NodeHostNotWired([this.detail = _defaultDetail]);

  static const String _defaultDetail =
      'Dart 侧 NodeHost 传输尚未接线：需要 ServerSocket.bind(127.0.0.1, 0)、'
      'MethodChannel prepare/start，以及随 start 帧发送的 env';

  final String detail;

  @override
  String toString() => 'NodeHostNotWired: ' + detail;
}

/// token 生成与校验；与 NodeStartRequest.kt 的约束逐条对应。
abstract final class NodeHostToken {
  static final Random _random = Random.secure();

  /// 生成 32 字节的 base64url（去掉 '=' 填充，43 个字符），全部落在可打印 ASCII。
  static String generate({int bytes = NodeHostContract.tokenBytes}) {
    final List<int> data = List<int>.generate(bytes, (_) => _random.nextInt(256));
    return base64UrlEncode(data).replaceAll('=', '');
  }

  /// 与原生同规则：长度 16–512，且每个 code unit 都在 0x21–0x7E。
  static bool isValid(String token) {
    if (token.length < NodeHostContract.tokenMinLength ||
        token.length > NodeHostContract.tokenMaxLength) {
      return false;
    }
    for (final int unit in token.codeUnits) {
      if (unit < NodeHostContract.printableMin ||
          unit > NodeHostContract.printableMax) {
        return false;
      }
    }
    return true;
  }
}

/// prepare() 的成功结果；字段与 [NodeHostContract.preparedKeys] 一一对应。
final class NodeHostPrepared {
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

  factory NodeHostPrepared.fromMap(Object? value) {
    final Map<Object?, Object?> map = _asMap(value, 'prepare');
    return NodeHostPrepared(
      root: _asString(map, 'root'),
      scriptPath: _asString(map, 'scriptPath'),
      workerPath: _asString(map, 'workerPath'),
      tmpDir: _asString(map, 'tmpDir'),
      qqStatePath: _asString(map, 'qqStatePath'),
      kugouStatePath: _asString(map, 'kugouStatePath'),
      bundleVersion: _asString(map, 'bundleVersion'),
      versionCode: _asInt(map, 'versionCode'),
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

  Map<String, Object?> toMap() => <String, Object?>{
        'root': root,
        'scriptPath': scriptPath,
        'workerPath': workerPath,
        'tmpDir': tmpDir,
        'qqStatePath': qqStatePath,
        'kugouStatePath': kugouStatePath,
        'bundleVersion': bundleVersion,
        'versionCode': versionCode,
      };
}

/// status() 的 state 枚举，与原生字符串逐字对应。
enum NodeHostState {
  notPrepared('not_prepared'),
  preparing('preparing'),
  ready('ready'),
  running('running'),
  exited('exited'),
  failed('failed');

  const NodeHostState(this.wire);

  final String wire;

  static NodeHostState? tryParse(Object? value) {
    if (value is NodeHostState) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    for (final NodeHostState state in NodeHostState.values) {
      if (state.wire == value) {
        return state;
      }
    }
    return null;
  }
}

/// status() 的成功结果；字段与 [NodeHostContract.statusKeys] 一一对应。
final class NodeHostStatus {
  const NodeHostStatus({
    required this.state,
    required this.nativeLoaded,
    required this.nativeRunning,
    required this.port,
    required this.bundleVersion,
    required this.versionCode,
    required this.root,
    required this.scriptPath,
    this.lastExitCode,
  });

  factory NodeHostStatus.fromMap(Object? value) {
    final Map<Object?, Object?> map = _asMap(value, 'status');
    final NodeHostState? state = NodeHostState.tryParse(map['state']);
    if (state == null) {
      throw NodeHostContractViolation('未知的 NodeHost 状态: ' + map['state'].toString());
    }
    return NodeHostStatus(
      state: state,
      nativeLoaded: _asBool(map, 'nativeLoaded'),
      nativeRunning: _asBool(map, 'nativeRunning'),
      lastExitCode: _asNullableInt(map, 'lastExitCode'),
      port: _asNullableInt(map, 'port'),
      bundleVersion: _asString(map, 'bundleVersion'),
      versionCode: _asInt(map, 'versionCode'),
      root: _asString(map, 'root'),
      scriptPath: _asString(map, 'scriptPath'),
    );
  }

  final NodeHostState state;
  final bool nativeLoaded;
  final bool nativeRunning;
  final int? lastExitCode;
  final int? port;
  final String bundleVersion;
  final int versionCode;
  final String root;
  final String scriptPath;
}

/// start 帧携带的四个环境变量；值来自 prepare() 的结果与当前酷狗版本。
final class NodeHostEnvironment {
  const NodeHostEnvironment({
    required this.tmpDir,
    required this.qqDeviceStatePath,
    required this.kugouDeviceStatePath,
    required this.kugouEdition,
  });

  factory NodeHostEnvironment.fromPrepared(
    NodeHostPrepared prepared, {
    required KugouEdition edition,
  }) =>
      NodeHostEnvironment(
        tmpDir: prepared.tmpDir,
        qqDeviceStatePath: prepared.qqStatePath,
        kugouDeviceStatePath: prepared.kugouStatePath,
        kugouEdition: edition,
      );

  final String tmpDir;
  final String qqDeviceStatePath;
  final String kugouDeviceStatePath;
  final KugouEdition kugouEdition;

  Map<String, String> toMap() => <String, String>{
        NodeHostContract.envTmpDir: tmpDir,
        NodeHostContract.envQqStatePath: qqDeviceStatePath,
        NodeHostContract.envKugouStatePath: kugouDeviceStatePath,
        NodeHostContract.envKugouEdition: kugouEdition.wire,
      };
}

/// 宿主发往 Node 的 start 帧：与 ios-runtime.cjs 读取的字段同名。
final class NodeHostStartFrame {
  const NodeHostStartFrame({
    required this.session,
    required this.script,
    required this.environment,
    this.stderrLog = true,
  });

  final String session;

  /// worker 脚本的绝对路径（prepare() 的 workerPath）。
  final String script;
  final NodeHostEnvironment environment;

  /// true 时运行时才回 `stderr` 事件；Dart 需要把它写进 logcat。
  final bool stderrLog;

  Map<String, Object?> toJson() => <String, Object?>{
        'type': NodeHostContract.startFrameType,
        'session': session,
        'script': script,
        'env': environment.toMap(),
        'stderrLog': stderrLog,
      };

  /// 控制面按行（NDJSON）读取，因此必须自带换行。
  String toLine() => jsonEncode(toJson()) + '\n';
}

/// 桥接运行时的接线口径：只陈述“接线到哪一步”，不推断连通性。
///
/// 组合根把通道交给状态页展示时只读这两个字段，因此不必依赖具体通道类型：
/// 实现了本接口的通道自报口径；没实现的通道由状态页按“未声明启动”呈现。
/// 本库的占位通道永远报告 [NodeHostBridgeChannel.wiring]，绝不会报告已连接。
/// 口径接口暂留在 lib/app：宿主层实现它需要反向 import，后续适合下沉到 lib/bridge。
abstract interface class NodeHostWiring {
  /// 状态页第一列的文案，例如“未接线”。
  String get wiringStatus;

  /// 缺口说明：必须写清缺什么，不能只写“可用”。
  String get wiringDetail;
}

/// 诚实的 NodeHost 通道：契约已对齐，传输未接线。
///
/// [start] / [send] / [restart] 直接抛 [NodeHostNotWired]，不会返回“已连接”；
/// 事件流为空，因此桥接看门狗与音乐网关只会看到“没有数据”，不会看到假事件。
final class NodeHostBridgeChannel implements BridgeChannel, NodeHostWiring {
  const NodeHostBridgeChannel();

  /// 运行状态页的唯一状态文案。
  static const String wiring = '未接线';

  static const String reason =
      'Dart 侧没有消费 rhine.music.database/nodehost：缺少 ServerSocket.bind(127.0.0.1, 0) '
      '与 prepare/start 调用，也没有把 env 随 start 帧发送';

  @override
  String get wiringStatus => wiring;

  @override
  String get wiringDetail => reason;

  @override
  Future<void> start() async {
    throw const NodeHostNotWired();
  }

  @override
  Stream<BridgeEnvelope> get envelopes => Stream<BridgeEnvelope>.empty();

  @override
  Stream<BridgeLifecycleEvent> get lifecycle => Stream<BridgeLifecycleEvent>.empty();

  @override
  void send(Map<String, Object?> payload) {
    throw const NodeHostNotWired();
  }

  @override
  Future<void> restart() async {
    throw const NodeHostNotWired();
  }

  @override
  Future<void> close() async {}
}

Map<Object?, Object?> _asMap(Object? value, String what) {
  if (value is Map) {
    return Map<Object?, Object?>.from(value);
  }
  throw NodeHostContractViolation(what + ' 结果不是 Map: ' + value.runtimeType.toString());
}

String _asString(Map<Object?, Object?> map, String key) {
  final Object? value = map[key];
  if (value is String && value.isNotEmpty) {
    return value;
  }
  throw NodeHostContractViolation('缺少字符串字段 ' + key);
}

int _asInt(Map<Object?, Object?> map, String key) {
  final Object? value = map[key];
  if (value is int) {
    return value;
  }
  throw NodeHostContractViolation('缺少整数字段 ' + key);
}

int? _asNullableInt(Map<Object?, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null || value is int) {
    return value as int?;
  }
  throw NodeHostContractViolation('字段 ' + key + ' 不是整数');
}

bool _asBool(Map<Object?, Object?> map, String key) {
  final Object? value = map[key];
  if (value is bool) {
    return value;
  }
  throw NodeHostContractViolation('缺少布尔字段 ' + key);
}
