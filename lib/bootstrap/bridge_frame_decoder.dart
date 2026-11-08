/// NodeHost 运行时 → 宿主的控制帧解码器：字节层 0x0a 分帧、UTF-8 解码、JSON 解码、
/// base64 还原 stdout/stderr、按会话过滤。
///
/// 协议来源（只读参考，本文件不改动它们；字段名逐条对齐，没有臆造）：
/// - `MusicBridge/ios-runtime.cjs:12`–`14`：运行时用 `JSON.stringify(message) + '\n'`
///   写回环 socket，一帧一行。
/// - `MusicBridge/ios-runtime.cjs:16`：连接后第一帧是 `{token: <argv[3]>}`。
/// - `MusicBridge/ios-runtime.cjs:53`–`80`：`output` / `stderr` 的 `data` 是
///   `Buffer#toString('base64')`；`started` 只带 `session`；`error` 带 `detail`；
///   `finished` 带 `exitCode`；`system-trust` 是 worker 消息加上 `session`。
/// - `Qt/src/BridgeProcessAndroid.cpp:71`–`96`：字节攒在缓冲里按 `'\n'` 切；缓冲
///   超过 48 MiB 直接 abort；首帧必须是令牌，否则 abort。
/// - `Qt/src/BridgeProcessAndroid.cpp:246`–`281`：`stderr` 在会话过滤**之前**处理
///   （设备上没有控制台，旧 Worker 崩溃的最后一行只能靠它进 logcat）；其余帧只要
///   `message["session"] != m_session` 一律丢弃，且丢弃发生在 base64 解码之前。
/// - `android/app/src/main/kotlin/rhine/music/database/node/NodeHost.kt:230`：Android
///   与 iOS 跑同一份 `ios-runtime.cjs`，因此分帧规则只有一套。
///
/// 边界：本类只做「字节 → 帧」。不发任何帧、不比较握手令牌（连接认证是传输层的
/// 职责，见上一条 Qt 的 abort 语义）、也不把 `output` 的字节再按行切分（worker 自己
/// 用 NDJSON 写请求/响应，见 `MusicBridge/worker.cjs:420`，切行属于传输层）。
///
/// 与 Qt 的一处刻意差异：Qt 在每次读取后先看**整个**缓冲（含已完整但尚未处理的帧）
/// 是否越界；这里按**单帧**计界，避免一次合法的大批小帧被误判，同时仍然保证解码器
/// 不会保留超过上限的未完成帧。
library;

import 'dart:convert';
import 'dart:typed_data';

/// 运行时 → 宿主的线格式常量；只收录入站字段，出站帧仍由传输层组装。
abstract final class BridgeFrameProtocol {
  /// 帧分隔符：`JSON.stringify(message) + '\n'`（ios-runtime.cjs:13）。
  static const int delimiter = 0x0a;

  /// 单帧字节上限（不含分隔符）。与 Qt 宿主同值：`input.size() > 48 * 1024 * 1024`
  /// 即 abort（BridgeProcessAndroid.cpp:73）。
  static const int maxFrameBytes = 48 * 1024 * 1024;

  /// 握手帧字段：首帧 `{token}`（ios-runtime.cjs:16）。
  static const String tokenField = 'token';

  static const String typeField = 'type';
  static const String sessionField = 'session';
  static const String dataField = 'data';
  static const String detailField = 'detail';
  static const String exitCodeField = 'exitCode';

  /// 运行时发出的类型（ios-runtime.cjs:53–80）。
  static const String started = 'started';
  static const String output = 'output';
  static const String stderr = 'stderr';
  static const String error = 'error';
  static const String finished = 'finished';
  static const String systemTrust = 'system-trust';
}

/// 一帧已解码的运行时消息。
///
/// 帧内 `session` 必须等于 [BridgeFrameDecoder.session] 才会交付的，是
/// [BridgeStartedFrame] / [BridgeOutputFrame] / [BridgeErrorFrame] /
/// [BridgeFinishedFrame] 以及**所有未知类型**。两类例外：
/// - [BridgeStderrFrame]：Qt 在会话过滤之前处理它（BridgeProcessAndroid.cpp:248–253），
///   旧 Worker 崩溃的最后一行只能靠它留下来。
/// - [BridgeSystemTrustFrame]：iOS 宿主在交给会话逻辑之前单独处理，且不比较 session，
///   只把帧自带的 session 原样回包（BridgeProcessIOS.cpp:70–77）；这里若按会话丢弃，
///   一次信任评估会静默消失，只剩 25 s 超时（ios-system-trust.cjs:18）后判不信任。
sealed class BridgeRuntimeFrame {
  const BridgeRuntimeFrame();

  /// 帧内的 `session`；握手帧、缺字段或字段非字符串时为 null。
  String? get session;
}

/// 连接首帧：`{token}`。令牌比较由传输层完成（Qt 侧不匹配即 abort）。
final class BridgeHandshakeFrame extends BridgeRuntimeFrame {
  const BridgeHandshakeFrame(this.token);

  final String token;

  @override
  String? get session => null;
}

/// `type=started`：worker 已上线。
final class BridgeStartedFrame extends BridgeRuntimeFrame {
  const BridgeStartedFrame(this.session);

  @override
  final String? session;
}

/// `type=output`：worker stdout 的原始字节（base64 已解码），未被再次按行切分。
final class BridgeOutputFrame extends BridgeRuntimeFrame {
  const BridgeOutputFrame({required this.session, required this.bytes});

  @override
  final String? session;

  final Uint8List bytes;
}

/// `type=stderr`：worker stderr 的原始字节；会话过滤之前交付，旧 Worker 的崩溃现场
/// 只能靠它留下来（BridgeProcessAndroid.cpp:248–253）。注意 iOS 宿主没有 stderr 分支
/// （BridgeProcessIOS.cpp 里不存在），且 ios-runtime.cjs:62 只在 stderrLog 为真时才转发，
/// 所以这条帧实际只出现在 Android / 显式开启 stderrLog 的链路上。
final class BridgeStderrFrame extends BridgeRuntimeFrame {
  const BridgeStderrFrame({required this.session, required this.bytes});

  @override
  final String? session;

  final Uint8List bytes;
}

/// `type=error`：运行时把 worker 的错误栈透传过来（ios-runtime.cjs:72–74）。
final class BridgeErrorFrame extends BridgeRuntimeFrame {
  const BridgeErrorFrame({required this.session, required this.detail});

  @override
  final String? session;

  final String detail;
}

/// `type=finished`：worker 退出；`exitCode` 只有在被信号杀死时才是 null（Node 的
/// `worker.on('exit', code)` 语义）。
final class BridgeFinishedFrame extends BridgeRuntimeFrame {
  const BridgeFinishedFrame({required this.session, required this.exitCode});

  @override
  final String? session;

  final int? exitCode;
}

/// `type=system-trust`：iOS 的系统信任评估请求/结果，原样交付给传输层。与 stderr
/// 同属会话过滤的例外：iOS 宿主在会话逻辑之前单独处理它、也不比较会话（见 [BridgeRuntimeFrame]）。
final class BridgeSystemTrustFrame extends BridgeRuntimeFrame {
  const BridgeSystemTrustFrame({required this.session, required this.payload});

  @override
  final String? session;

  final Map<String, Object?> payload;
}

/// 协议里没有的类型：不猜测语义，原样交付供传输层记录（会话过滤照常生效）。
final class BridgeUnsupportedFrame extends BridgeRuntimeFrame {
  const BridgeUnsupportedFrame({
    required this.type,
    required this.session,
    required this.payload,
  });

  final String type;

  @override
  final String? session;

  final Map<String, Object?> payload;
}

/// 单帧解码失败。[terminal] 为 true 表示分帧器已终止，传输层必须关闭 socket
/// （Qt 侧对应 abort），其余情况只丢这一帧、继续读下一帧。
final class BridgeFrameRejected extends BridgeRuntimeFrame {
  const BridgeFrameRejected({
    required this.reason,
    this.type,
    this.terminal = false,
  });

  final String reason;

  /// 已知的帧 `type`；帧本身没解出来时为 null。
  final String? type;

  final bool terminal;

  @override
  String? get session => null;
}

/// 增量分帧器：`add` 收字节、吐帧。
///
/// 用法（传输层 socket 数据回调的节选；`_subscription` / `_socket` 由传输层持有）：
/// ```dart
/// void onData(List<int> chunk) {
///   for (final BridgeRuntimeFrame frame in decoder.add(chunk)) {
///     switch (frame) {
///       case BridgeFrameRejected(terminal: true):
///         // 等同 Qt 的 socket->abort()：先取消订阅再关连接；终止后不要再调 add。
///         _subscription.cancel();
///         _socket.destroy();
///       case BridgeOutputFrame(:final bytes):
///         _sink.add(bytes);
///       default:
///         break;
///     }
///   }
/// }
/// ```
///
/// 字节层切分必须在这里做：一帧可能在任意字节处被 TCP 拆开，多字节 UTF-8 序列也
/// 可能跨两次读取，所以只有攒满到 0x0a 才解码。一帧内的 0x0a 不会出现在多字节
/// UTF-8 序列里（续字节都 ≥ 0x80），按字节切不会切坏字符。
final class BridgeFrameDecoder {
  BridgeFrameDecoder({
    this.session,
    this.maxFrameBytes = BridgeFrameProtocol.maxFrameBytes,
    this.requireHandshake = true,
  }) {
    if (maxFrameBytes < 1) {
      throw ArgumentError.value(maxFrameBytes, 'maxFrameBytes', '单帧上限必须为正数');
    }
  }

  /// 当前会话 id；传输层在发出 start 帧时赋值，旧会话的帧因此被丢弃。
  String? session;

  /// 单帧上限（字节，不含分隔符）。
  final int maxFrameBytes;

  /// 是否识别首帧 `{token}` 握手。生产链路必须为 true（ios-runtime.cjs:16 必发令牌）；
  /// 置 false 时握手帧不被识别，`{token}` 会落到「缺少 type 字段」，仅供离线用例。
  final bool requireHandshake;

  List<int> _pending = <int>[];
  int _scanned = 0;
  bool _handshakeComplete = false;
  bool _terminated = false;
  String? _terminalReason;
  int _droppedStaleFrames = 0;

  /// 尚未见到 0x0a 的字节数；正常情况下永远 ≤ [maxFrameBytes]。
  int get pendingBytes => _pending.length;

  bool get handshakeComplete => _handshakeComplete;

  bool get isTerminated => _terminated;

  /// 终止原因；未终止时为 null。
  String? get terminalReason => _terminalReason;

  /// 因会话不匹配（含尚未建立会话）被丢弃的帧数；Qt 侧是静默丢弃，这里留一个计数器。
  int get droppedStaleFrames => _droppedStaleFrames;

  /// 追加一段字节，返回这一批里解出的帧（含被拒绝的帧，不含被丢弃的旧会话帧）。
  ///
  /// 数据面问题不会抛异常；只有 [isTerminated] 之后继续调用才是编程错误。
  List<BridgeRuntimeFrame> add(List<int> chunk) {
    if (_terminated) {
      throw StateError('分帧器已终止：${_terminalReason ?? '原因未记录'}');
    }
    final List<BridgeRuntimeFrame> frames = <BridgeRuntimeFrame>[];
    if (chunk.isEmpty) {
      return frames;
    }
    _pending.addAll(chunk);
    int consumed = 0;
    int scan = _scanned;
    while (true) {
      final int newline = _indexOfDelimiter(_pending, scan);
      if (newline < 0) {
        scan = _pending.length;
        if (_pending.length - consumed > maxFrameBytes) {
          frames.add(
            _fail('未结束的帧超过单帧上限 $maxFrameBytes 字节'),
          );
        }
        break;
      }
      if (newline - consumed > maxFrameBytes) {
        frames.add(
          _fail('帧长 ${newline - consumed} 超过单帧上限 $maxFrameBytes 字节'),
        );
        break;
      }
      final List<int> bytes = _pending.sublist(consumed, newline);
      consumed = newline + 1;
      scan = consumed;
      final BridgeRuntimeFrame? frame = _decode(bytes);
      if (frame != null) {
        frames.add(frame);
      }
      if (_terminated) {
        break;
      }
    }
    if (_terminated) {
      _pending = <int>[];
      _scanned = 0;
      return frames;
    }
    if (consumed > 0) {
      _pending = _pending.sublist(consumed);
      _scanned = scan - consumed;
    } else {
      _scanned = scan;
    }
    return frames;
  }

  /// 重连或换会话时清空缓冲、握手状态与丢弃计数；[maxFrameBytes] /
  /// [requireHandshake] 不变。省略 [session] 表示「当前无会话」，此后所有会话域帧
  /// 都会被丢弃，直到调用方显式赋值。
  void reset({String? session}) {
    this.session = session;
    _pending = <int>[];
    _scanned = 0;
    _handshakeComplete = false;
    _terminated = false;
    _terminalReason = null;
    _droppedStaleFrames = 0;
  }

  /// 返回 null 表示该帧被丢弃（旧会话）。
  BridgeRuntimeFrame? _decode(List<int> bytes) {
    final bool awaitingHandshake = requireHandshake && !_handshakeComplete;
    if (bytes.isEmpty) {
      if (awaitingHandshake) {
        return _fail('首帧为空：缺少 {token} 握手');
      }
      return _reject('空帧', null);
    }
    final String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      // 首帧必须是 {token}：Qt 把首行交给 fromJson().object()，垃圾输入得到空对象，
      // 于是令牌比较必然失败、连接立刻 abort（BridgeProcessAndroid.cpp:79–85）。
      // 这里若只丢一帧，第二行还能补上握手，而 Qt 永远不会接受这种连接。
      if (awaitingHandshake) {
        return _fail('首帧不是合法 UTF-8');
      }
      return _reject('帧不是合法 UTF-8', null);
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      if (awaitingHandshake) {
        return _fail('首帧不是合法 JSON');
      }
      return _reject('帧不是合法 JSON', null);
    }
    if (decoded is! Map) {
      if (awaitingHandshake) {
        return _fail('首帧不是 JSON 对象');
      }
      return _reject('帧不是 JSON 对象', null);
    }
    final Map<String, Object?> message = <String, Object?>{};
    decoded.forEach((key, value) {
      message[key.toString()] = value;
    });
    if (awaitingHandshake) {
      final Object? token = message[BridgeFrameProtocol.tokenField];
      if (token is String && token.isNotEmpty) {
        _handshakeComplete = true;
        return BridgeHandshakeFrame(token);
      }
      return _fail('首帧不是 {token} 握手');
    }
    final Object? rawType = message[BridgeFrameProtocol.typeField];
    if (rawType is! String || rawType.isEmpty) {
      return _reject('缺少 type 字段', null);
    }
    final String type = rawType;
    final String? frameSession = _readSession(message);
    // 过滤口径 = Qt 两平台取并集：除 stderr（过滤之前处理）与 system-trust（iOS 单独
    // 处理且不比较 session）之外，**一切**帧都要判会话，未知类型也不例外 ——
    // 本类对未知类型是「原样交付」，若连过滤也放过，runtime 新增一个 type 就等于
    // 给旧会话开了一条跨会话透传的通道。
    final bool sessionExempt = type == BridgeFrameProtocol.stderr ||
        type == BridgeFrameProtocol.systemTrust;
    if (!sessionExempt && !_matchesCurrentSession(frameSession)) {
      _droppedStaleFrames += 1;
      return null;
    }
    switch (type) {
      case BridgeFrameProtocol.started:
        return BridgeStartedFrame(frameSession);
      case BridgeFrameProtocol.output:
      case BridgeFrameProtocol.stderr:
        return _decodeDataFrame(message, type, frameSession);
      case BridgeFrameProtocol.error:
        return _decodeErrorFrame(message, frameSession);
      case BridgeFrameProtocol.finished:
        return _decodeFinishedFrame(message, frameSession);
      case BridgeFrameProtocol.systemTrust:
        return BridgeSystemTrustFrame(
          session: frameSession,
          payload: Map<String, Object?>.unmodifiable(message),
        );
      default:
        return BridgeUnsupportedFrame(
          type: type,
          session: frameSession,
          payload: Map<String, Object?>.unmodifiable(message),
        );
    }
  }

  /// `output` / `stderr` 共用：`data` 是 base64 的原始字节。
  BridgeRuntimeFrame _decodeDataFrame(
    Map<String, Object?> message,
    String type,
    String? frameSession,
  ) {
    final Object? raw = message[BridgeFrameProtocol.dataField];
    if (raw is! String) {
      return _reject('字段 data 不是字符串', type);
    }
    final Uint8List bytes;
    try {
      bytes = base64.decode(raw);
    } on FormatException {
      return _reject('字段 data 不是合法 base64', type);
    }
    if (type == BridgeFrameProtocol.stderr) {
      return BridgeStderrFrame(session: frameSession, bytes: bytes);
    }
    return BridgeOutputFrame(session: frameSession, bytes: bytes);
  }

  BridgeRuntimeFrame _decodeErrorFrame(
    Map<String, Object?> message,
    String? frameSession,
  ) {
    final Object? detail = message[BridgeFrameProtocol.detailField];
    if (detail != null && detail is! String) {
      return _reject('字段 detail 不是字符串', BridgeFrameProtocol.error);
    }
    return BridgeErrorFrame(
      session: frameSession,
      detail: detail is String ? detail : '',
    );
  }

  BridgeRuntimeFrame _decodeFinishedFrame(
    Map<String, Object?> message,
    String? frameSession,
  ) {
    final Object? exitCode = message[BridgeFrameProtocol.exitCodeField];
    if (exitCode != null && exitCode is! int) {
      return _reject('字段 exitCode 不是整数', BridgeFrameProtocol.finished);
    }
    return BridgeFinishedFrame(
      session: frameSession,
      exitCode: exitCode is int ? exitCode : null,
    );
  }

  bool _matchesCurrentSession(String? frameSession) {
    final String? current = session;
    if (current == null || current.isEmpty) {
      return false;
    }
    return frameSession == current;
  }

  BridgeFrameRejected _reject(String reason, String? type) =>
      BridgeFrameRejected(reason: reason, type: type);

  BridgeFrameRejected _fail(String reason) {
    _terminated = true;
    _terminalReason = reason;
    return BridgeFrameRejected(reason: reason, terminal: true);
  }

  static String? _readSession(Map<String, Object?> message) {
    final Object? value = message[BridgeFrameProtocol.sessionField];
    return value is String ? value : null;
  }

  static int _indexOfDelimiter(List<int> buffer, int from) {
    for (int index = from; index < buffer.length; index += 1) {
      if (buffer[index] == BridgeFrameProtocol.delimiter) {
        return index;
      }
    }
    return -1;
  }
}
