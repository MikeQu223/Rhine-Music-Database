/// 登录失败文案，逐条对齐 Qt `loginFailureMessage()`。
library;

import '../../../domain/music_failure.dart';
import '../../../domain/provider.dart';
import 'login_method.dart';

abstract final class LoginFailureMessages {
  static const String deviceLimit =
      '登录设备数量已达上限，请在 QQ 音乐设备管理中删除无用设备';

  /// 非 QQ 方式触发设备上限时使用，不假设用户在用 QQ 音乐客户端。
  static const String deviceLimitGeneric =
      '登录设备数量已达上限，请在平台官方客户端删除无用设备';

  static const String qqDeviceNote = 'QQ 音乐 7 天内最多登录 5 台设备';

  static const String mobileQqChannel =
      '请使用手机 QQ 扫描手机 QQ 通道二维码，再尝试登录';

  /// 限流可能发生在任一平台，文案不能假设用户在用 QQ。
  static const String rateLimited = '登录操作过于频繁，请等待冷却后重试';

  static const String qrExpired = '二维码已过期，请重新生成';

  static const String qrTimeout = '二维码超时，请重新生成';

  static const String cancelled = '已取消扫码登录';

  static const String loginExpired = '登录已失效，请重新登录';

  static const String generic = '登录失败，请重试';

  /// 上游登录结果缺少 uid/authenticated；不能当成已登录账号。
  static const String invalidAccount = '登录返回的账号信息无效，请重试';

  static String forFailure(MusicFailure failure, {LoginMethod? method}) {
    final details = failure.details;
    final code = _intValue(details['upstreamCode']) ??
        _intValue(details['upstreamGlobalCode']) ??
        failure.code;
    final errorKey = _stringValue(details['errorKey']) ??
        _stringValue(details['upstreamErrorKey']) ??
        '';
    final reason = _stringValue(details['failureReason']) ?? '';

    if (code == 20279 || errorKey == 'auth.device-limit') {
      // 20279 是 QQ 专用码；其它方式即使收到同类错误也不该提示 QQ 音乐入口。
      return method != null && method.provider != MusicProvider.qq
          ? deviceLimitGeneric
          : deviceLimit;
    }
    if (code == 50006) {
      return mobileQqChannel;
    }
    if (code == 104604 ||
        errorKey == 'auth.rate-limited' ||
        failure.kind == MusicFailureKind.rateLimited) {
      return rateLimited;
    }
    if (errorKey == 'auth.account-restricted' ||
        errorKey == 'auth.banned' ||
        errorKey == 'auth.binding') {
      return '账号状态异常，请在平台官方客户端处理后再登录';
    }
    if (reason == 'qr-timeout' || failure.kind == MusicFailureKind.loginExpired) {
      return qrExpired;
    }
    if (reason == 'user-canceled') {
      return cancelled;
    }
    if (failure.kind == MusicFailureKind.authExpired) {
      return loginExpired;
    }
    if (failure.message.trim().isNotEmpty) {
      return failure.message;
    }
    return generic;
  }

  static Duration retryAfter(MusicFailure failure) => failure.retryAfter ?? Duration.zero;

  static int? _intValue(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }

  static String? _stringValue(Object? value) {
    if (value is String && value.isNotEmpty) {
      return value;
    }
    return null;
  }
}
