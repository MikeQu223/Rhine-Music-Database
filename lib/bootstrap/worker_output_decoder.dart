/// Worker 的 stdout 是**单行 NDJSON**（`MusicBridge/worker.cjs:419`–`421`：
/// `process.stdout.write(JSON.stringify(value) + '\n')`）。Socket 的 `output` 帧把
/// 任意一段 stdout 字节做 base64，因此一条响应可能被拆到多个 chunk，也可能一个
/// chunk 里含多条响应；本类负责把字节流还原为 [BridgeEnvelope]。
///
/// 与 [BridgeFrameDecoder] 的分工：
/// - 后者切的是 **runtime → host** 的控制帧（外层 JSON，一行一帧，含 session）。
/// - 本类切的是 **worker → runtime → host** 的内层 stdout（worker 自己的 NDJSON，
///   不含 session），只在会话已经认证并过滤之后调用。
///
/// 边界与失败策略：
/// - 空行忽略；不向任何日志输出原始行，避免设备状态/凭据进入 logcat。
/// - 非法 UTF-8、非法 JSON、JSON 不是带 int id + Map body 的 worker 响应，都计入
///   [malformedLines] 并丢弃该行，不影响后续行。
/// - 单行超过 [maxLineBytes] 时进入丢弃模式，直到下一个 `\n`；期间只累计字节，
///   不无限增长内存。该行计入 [oversizedLines]，不混入 [malformedLines]。
/// - [reset] 清空跨 chunk 的残留，但计数器保持累计（一次 worker 会话内可观测）。
library;

import 'dart:convert';

import '../bridge/bridge_types.dart';
import 'bridge_frame_decoder.dart';

/// 一条被拒绝的 worker 输出行；[bytes] 是该行原始字节数。
class WorkerOutputRejection {
  const WorkerOutputRejection({required this.reason, required this.bytes});

  final WorkerOutputRejectionReason reason;
  final int bytes;

  @override
  String toString() => 'WorkerOutputRejection(${reason.wire}, $bytes bytes)';
}

/// 拒绝原因；[wire] 用于日志/测试，不带原始内容。
enum WorkerOutputRejectionReason {
  invalidUtf8('invalid_utf8'),
  malformedJson('malformed_json'),
  notEnvelope('not_envelope'),
  oversizedLine('oversized_line');

  const WorkerOutputRejectionReason(this.wire);

  final String wire;
}

/// [WorkerOutputDecoder.add] 的结果。
class WorkerOutputBatch {
  const WorkerOutputBatch({
    this.envelopes = const <BridgeEnvelope>[],
    this.rejections = const <WorkerOutputRejection>[],
  });

  final List<BridgeEnvelope> envelopes;
  final List<WorkerOutputRejection> rejections;

  bool get isEmpty => envelopes.isEmpty && rejections.isEmpty;

  @override
  String toString() =>
      'WorkerOutputBatch(envelopes: ${envelopes.length}, rejections: ${rejections.length})';
}

/// 把 worker stdout 的字节块拼成 NDJSON 行，再解析为 [BridgeEnvelope]。
class WorkerOutputDecoder {
  WorkerOutputDecoder({this.maxLineBytes = defaultMaxLineBytes}) {
    if (maxLineBytes < 1) {
      throw ArgumentError.value(maxLineBytes, 'maxLineBytes', '必须为正数');
    }
  }

  /// 与宿主控制帧上限一致（Qt `BridgeProcessAndroid.cpp` 的 48 MiB）。
  static const int defaultMaxLineBytes = BridgeFrameProtocol.maxFrameBytes;

  final int maxLineBytes;

  final List<int> _pending = <int>[];
  bool _discardingOversized = false;
  int _discardedLineBytes = 0;

  int _malformedLines = 0;
  int _oversizedLines = 0;

  /// 尚未遇到换行的字节数；丢弃超长行期间为 0（那段字节不再保留）。
  int get pendingBytes => _pending.length;

  /// 非法 UTF-8/JSON/非 worker 响应行的累计数量。
  int get malformedLines => _malformedLines;

  /// 因超过 [maxLineBytes] 被整行丢弃的累计数量。
  int get oversizedLines => _oversizedLines;

  /// 追加一段 stdout 字节；返回本次凑齐并解析成功的响应与拒绝记录。
  WorkerOutputBatch add(List<int> bytes) {
    if (bytes.isEmpty) {
      return const WorkerOutputBatch();
    }
    final List<BridgeEnvelope> envelopes = <BridgeEnvelope>[];
    final List<WorkerOutputRejection> rejections = <WorkerOutputRejection>[];
    int cursor = 0;
    while (cursor < bytes.length) {
      if (_discardingOversized) {
        final int newline = bytes.indexOf(0x0a, cursor);
        if (newline < 0) {
          _discardedLineBytes += bytes.length - cursor;
          return WorkerOutputBatch(envelopes: envelopes, rejections: rejections);
        }
        _discardedLineBytes += newline - cursor;
        _discardingOversized = false;
        _oversizedLines++;
        rejections.add(WorkerOutputRejection(
          reason: WorkerOutputRejectionReason.oversizedLine,
          bytes: _discardedLineBytes,
        ));
        _discardedLineBytes = 0;
        cursor = newline + 1;
        continue;
      }

      final int newline = bytes.indexOf(0x0a, cursor);
      if (newline < 0) {
        final int remaining = bytes.length - cursor;
        if (_pending.length + remaining > maxLineBytes) {
          // 本行尚未结束但已越界：先判界，避免把整块 chunk 拷进 buffer 造成
          // maxLineBytes + chunk 的峰值；之后只计数到换行。
          _discardingOversized = true;
          _discardedLineBytes = _pending.length + remaining;
          _pending.clear();
        } else {
          _pending.addAll(bytes.getRange(cursor, bytes.length));
        }
        break;
      }

      final int segment = newline - cursor;
      cursor = newline + 1;
      if (_pending.length + segment > maxLineBytes) {
        final int lineBytes = _pending.length + segment;
        _pending.clear();
        _oversizedLines++;
        rejections.add(WorkerOutputRejection(
          reason: WorkerOutputRejectionReason.oversizedLine,
          bytes: lineBytes,
        ));
        continue;
      }
      if (segment > 0) {
        _pending.addAll(bytes.getRange(cursor - segment - 1, cursor - 1));
      }
      if (_pending.isEmpty) {
        continue;
      }
      _consumeLine(_pending, envelopes, rejections);
      _pending.clear();
    }
    return WorkerOutputBatch(envelopes: envelopes, rejections: rejections);
  }

  /// 会话结束/worker 重启前调用：把尚未遇到换行的尾部字节按一行处理。
  ///
  /// 如果尾部仍处于超长行丢弃模式，也在这里补记一次
  /// [WorkerOutputRejectionReason.oversizedLine] 并增加 [oversizedLines]，
  /// 而不是静默丢掉。返回的 batch 与 [add] 一样只含本次新产生的项。
  WorkerOutputBatch flush() {
    final List<BridgeEnvelope> envelopes = <BridgeEnvelope>[];
    final List<WorkerOutputRejection> rejections = <WorkerOutputRejection>[];
    if (_discardingOversized) {
      final int bytes = _discardedLineBytes;
      _discardingOversized = false;
      _discardedLineBytes = 0;
      if (bytes > 0) {
        _oversizedLines++;
        rejections.add(WorkerOutputRejection(
          reason: WorkerOutputRejectionReason.oversizedLine,
          bytes: bytes,
        ));
      }
      return WorkerOutputBatch(envelopes: envelopes, rejections: rejections);
    }
    if (_pending.isEmpty) {
      return const WorkerOutputBatch();
    }
    _consumeLine(_pending, envelopes, rejections);
    _pending.clear();
    return WorkerOutputBatch(envelopes: envelopes, rejections: rejections);
  }

  /// 丢弃跨 chunk 残留；计数器保留（用于一次会话的总览）。
  ///
  /// 这里不会自动 flush；会话结束前应先调用 [flush]，否则未终止的尾部行会被
  /// 静默丢弃。
  void reset() {
    _pending.clear();
    _discardingOversized = false;
    _discardedLineBytes = 0;
  }

  void _consumeLine(
    List<int> line,
    List<BridgeEnvelope> envelopes,
    List<WorkerOutputRejection> rejections,
  ) {
    String text;
    try {
      text = utf8.decode(line);
    } on FormatException {
      _malformedLines++;
      rejections.add(WorkerOutputRejection(
        reason: WorkerOutputRejectionReason.invalidUtf8,
        bytes: line.length,
      ));
      return;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      _malformedLines++;
      rejections.add(WorkerOutputRejection(
        reason: WorkerOutputRejectionReason.malformedJson,
        bytes: line.length,
      ));
      return;
    }
    final BridgeEnvelope? envelope = BridgeEnvelope.tryParse(decoded);
    if (envelope == null) {
      _malformedLines++;
      rejections.add(WorkerOutputRejection(
        reason: WorkerOutputRejectionReason.notEnvelope,
        bytes: line.length,
      ));
      return;
    }
    envelopes.add(envelope);
  }
}
