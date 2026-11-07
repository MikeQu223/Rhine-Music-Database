/// 统一错误分类：网络、鉴权过期、地区、试听、限流、风控、上游格式等。
library;

import '../core/json.dart';

enum MusicFailureKind {
  network('network'),
  timeout('timeout'),
  cancelled('cancelled'),
  authExpired('auth-expired'),
  loginExpired('login-expired'),
  regionRestricted('region-restricted'),
  previewUnavailable('preview-unavailable'),
  rateLimited('rate-limited'),
  riskControl('risk-control'),
  upstreamFormat('upstream-format'),
  unsupported('unsupported'),
  workerExited('worker-exited'),
  runtimeUnavailable('runtime-unavailable'),
  writeUnconfirmed('write-unconfirmed'),
  provider('provider'),
  unknown('unknown');

  const MusicFailureKind(this.wire);

  final String wire;
}

class MusicFailure implements Exception {
  const MusicFailure({
    required this.kind,
    required this.message,
    this.code,
    this.retryable = false,
    this.retryAfter,
    this.details = const <String, Object?>{},
    this.cause,
  });

  final MusicFailureKind kind;
  final String message;
  final int? code;
  final bool retryable;
  final Duration? retryAfter;

  /// 只保留可公开的上游失败摘要，不携带 cookie/token。
  final Map<String, Object?> details;
  final Object? cause;

  bool get isAuthExpired =>
      kind == MusicFailureKind.authExpired || kind == MusicFailureKind.loginExpired;

  bool get isNetwork => kind == MusicFailureKind.network || kind == MusicFailureKind.timeout;

  bool get isFatal => kind == MusicFailureKind.runtimeUnavailable;

  bool get isUnconfirmedWrite => kind == MusicFailureKind.writeUnconfirmed;

  factory MusicFailure.network([String message = '网络连接失败，请检查网络后重试', Object? cause]) =>
      MusicFailure(kind: MusicFailureKind.network, message: message, retryable: true, cause: cause);

  factory MusicFailure.timeout([Duration timeout = const Duration(seconds: 30)]) => MusicFailure(
        kind: MusicFailureKind.timeout,
        message: '音乐请求超时，请重试',
        retryable: true,
        details: <String, Object?>{'timeoutMs': timeout.inMilliseconds},
      );

  factory MusicFailure.cancelled([String reason = '请求已取消']) =>
      MusicFailure(kind: MusicFailureKind.cancelled, message: reason);

  factory MusicFailure.workerExited() => MusicFailure(
        kind: MusicFailureKind.workerExited,
        message: '音乐服务已退出，请重试',
        retryable: true,
      );

  factory MusicFailure.runtimeUnavailable() => const MusicFailure(
        kind: MusicFailureKind.runtimeUnavailable,
        message: '音乐服务不可用，请重启应用',
        retryable: false,
      );

  factory MusicFailure.unsupported([String message = '此来源不支持该功能']) =>
      MusicFailure(kind: MusicFailureKind.unsupported, message: message);

  factory MusicFailure.writeUnconfirmed(String message) => MusicFailure(
        kind: MusicFailureKind.writeUnconfirmed,
        message: message,
        retryable: false,
        details: const <String, Object?>{'verification': 'unconfirmed'},
      );

  /// 从桥接响应体分类；未知错误保留原始 code 与安全摘要。
  factory MusicFailure.fromBody(Object? value, {MusicFailureKind fallback = MusicFailureKind.provider}) {
    final map = asJsonMap(value);
    if (map == null) {
      return MusicFailure(kind: fallback, message: '元数据格式无效');
    }
    final code = map['code'] is num ? asInt(map['code']) : null;
    final message = _firstNonEmpty(<Object?>[map['message'], map['msg']]) ?? '请稍后重试';
    final details = safeFailureDetails(map);
    final retryAfterMs = details['retryAfterMs'];
    final retryAfter =
        retryAfterMs is num ? Duration(milliseconds: retryAfterMs.toInt()) : null;
    final authExpired = map['authExpired'] == true || details['authExpired'] == true;
    final kind = _classify(
      code: code,
      message: message,
      authExpired: authExpired,
      details: details,
      fallback: fallback,
    );
    return MusicFailure(
      kind: kind,
      message: message,
      code: code,
      retryable: kind == MusicFailureKind.rateLimited ||
          kind == MusicFailureKind.network ||
          kind == MusicFailureKind.timeout,
      retryAfter: retryAfter,
      details: details,
    );
  }

  MusicFailure copyWith({
    MusicFailureKind? kind,
    String? message,
    int? code,
    bool? retryable,
    Duration? retryAfter,
    Map<String, Object?>? details,
    Object? cause,
  }) =>
      MusicFailure(
        kind: kind ?? this.kind,
        message: message ?? this.message,
        code: code ?? this.code,
        retryable: retryable ?? this.retryable,
        retryAfter: retryAfter ?? this.retryAfter,
        details: details ?? this.details,
        cause: cause ?? this.cause,
      );

  /// 供日志使用；details 已脱敏，异常描述里不会出现凭据。
  Map<String, Object?> toJson() => <String, Object?>{
        'kind': kind.wire,
        'message': message,
        'code': code,
        'retryable': retryable,
        'retryAfterMs': retryAfter?.inMilliseconds,
        'details': details,
      };

  @override
  String toString() => 'MusicFailure(${kind.wire}${code == null ? '' : ', $code'}: $message)';

  static MusicFailureKind _classify({
    required int? code,
    required String message,
    required bool authExpired,
    required Map<String, Object?> details,
    required MusicFailureKind fallback,
  }) {
    if (details['verification'] == 'unconfirmed' || details['writeAttempted'] == true) {
      return MusicFailureKind.writeUnconfirmed;
    }
    if (authExpired || code == 301 || code == 401) {
      return MusicFailureKind.authExpired;
    }
    if (code == 800) {
      return MusicFailureKind.loginExpired;
    }
    if (code == 405 || code == 429 || code == 509 || message.contains('频繁')) {
      return MusicFailureKind.rateLimited;
    }
    if (message.contains('地区') || message.contains('region')) {
      return MusicFailureKind.regionRestricted;
    }
    if (message.contains('试听')) {
      return MusicFailureKind.previewUnavailable;
    }
    if (message.contains('风控') || message.contains('验证') || message.contains('risk')) {
      return MusicFailureKind.riskControl;
    }
    if (message.contains('格式') || message.contains('解析')) {
      return MusicFailureKind.upstreamFormat;
    }
    return fallback;
  }

  static String? _firstNonEmpty(List<Object?> values) {
    for (final value in values) {
      if (value is String && value.isNotEmpty) {
        return value;
      }
    }
    return null;
  }

  /// 对齐 MusicApi::safeFailure 的白名单，避免把上游响应整体带进日志或 UI。
  static Map<String, Object?> safeFailureDetails(Object? value) {
    final map = asJsonMap(value);
    if (map == null) {
      return const <String, Object?>{};
    }
    return _safeFailure(map, allowNested: true);
  }

  static Map<String, Object?> _safeFailure(
    Map<String, Object?> map, {
    required bool allowNested,
  }) {
    final result = <String, Object?>{};
    for (final key in const <String>[
      'failureStage',
      'failureReason',
      'errorKey',
      'upstreamErrorKey',
    ]) {
      final item = map[key];
      if (item is String && RegExp(r'^[a-z.-]{1,80}$').hasMatch(item)) {
        result[key] = item;
      }
    }
    for (final key in const <String>[
      'code',
      'retryAfterMs',
      'upstreamHttpStatus',
      'upstreamCode',
      'upstreamGlobalCode',
      'upstreamSubCode',
    ]) {
      final item = map[key];
      if (item is num && item.isFinite) {
        result[key] = item;
      }
    }
    for (final key in const <String>['retryable', 'writeAttempted']) {
      final item = map[key];
      if (item is bool) {
        result[key] = item;
      }
    }
    if (map['authExpired'] == true) {
      result['authExpired'] = true;
    }
    if (map['verification'] == 'unconfirmed') {
      result['verification'] = 'unconfirmed';
    }
    if (allowNested) {
      for (final key in const <String>['lastFailure', 'primaryFailure']) {
        final nested = asJsonMap(map[key]);
        if (nested != null) {
          final safe = _safeFailure(nested, allowNested: false);
          if (safe.isNotEmpty) {
            result[key] = safe;
          }
        }
      }
    }
    return result;
  }
}
