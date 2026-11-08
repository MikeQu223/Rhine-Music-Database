/// 登录状态机的不可变状态；UI 只读，所有迁移由 LoginController 完成。
library;

import '../../../domain/models/account.dart';
import 'login_method.dart';

enum LoginPhase {
  idle,
  preparing,
  waiting,
  scanned,
  confirming,
  success,
  failed,
  expired,
  cancelled,
}

extension LoginPhaseX on LoginPhase {
  bool get isBusy =>
      this == LoginPhase.preparing ||
      this == LoginPhase.waiting ||
      this == LoginPhase.scanned ||
      this == LoginPhase.confirming;

  bool get isTerminal =>
      this == LoginPhase.success ||
      this == LoginPhase.failed ||
      this == LoginPhase.expired ||
      this == LoginPhase.cancelled;

  bool get isQrVisible => this == LoginPhase.waiting || this == LoginPhase.scanned;
}

const Object _unset = Object();

class LoginState {
  const LoginState({
    this.method,
    this.phase = LoginPhase.idle,
    this.qrImage = '',
    this.qrPayload = '',
    this.qrKey = '',
    this.status = '',
    this.error,
    this.account,
    this.pollCount = 0,
    this.cooldown = Duration.zero,
    this.smsCooldown = Duration.zero,
    this.phone = '',
  });

  final LoginMethod? method;
  final LoginPhase phase;

  /// 二维码图片：上游返回的 `data:image/...;base64,...` 原样保存；
  /// 网易云为空（由 [qrPayload] 本地渲染）。
  final String qrImage;

  /// 本地二维码载荷（网易云扫码）：完整 URL，由面板本地编码成二维码。
  final String qrPayload;
  final String qrKey;
  final String status;
  final String? error;
  final Account? account;

  /// 已发起的二维码轮询次数（最多 300）。
  final int pollCount;

  /// 二维码失败后的冷却；>0 时禁止重新生成。
  final Duration cooldown;

  /// 短信重发冷却；应用侧 60 秒。
  final Duration smsCooldown;

  final String phone;

  bool get isQr => method?.isQr ?? false;

  bool get isSms => method?.isSms ?? false;

  bool get isBusy => phase.isBusy;

  bool get isSuccess => phase == LoginPhase.success;

  bool get canRegenerate =>
      method?.isQr == true &&
      cooldown == Duration.zero &&
      !phase.isBusy &&
      phase != LoginPhase.success;

  bool get canSendSms =>
      method?.isSms == true &&
      smsCooldown == Duration.zero &&
      phase != LoginPhase.confirming;

  String get effectiveStatus {
    final message = error;
    if (message != null && message.isNotEmpty) {
      return message;
    }
    return status;
  }

  String get cooldownLabel {
    if (cooldown <= Duration.zero) {
      return '';
    }
    return '请等待 ${cooldown.inSeconds} 秒';
  }

  String get smsCooldownLabel {
    if (smsCooldown <= Duration.zero) {
      return '';
    }
    return '${smsCooldown.inSeconds} 秒后可重发';
  }

  LoginState copyWith({
    Object? method = _unset,
    LoginPhase? phase,
    String? qrImage,
    String? qrPayload,
    String? qrKey,
    String? status,
    Object? error = _unset,
    Object? account = _unset,
    int? pollCount,
    Duration? cooldown,
    Duration? smsCooldown,
    String? phone,
  }) =>
      LoginState(
        method: identical(method, _unset) ? this.method : method as LoginMethod?,
        phase: phase ?? this.phase,
        qrImage: qrImage ?? this.qrImage,
        qrPayload: qrPayload ?? this.qrPayload,
        qrKey: qrKey ?? this.qrKey,
        status: status ?? this.status,
        error: identical(error, _unset) ? this.error : error as String?,
        account: identical(account, _unset) ? this.account : account as Account?,
        pollCount: pollCount ?? this.pollCount,
        cooldown: cooldown ?? this.cooldown,
        smsCooldown: smsCooldown ?? this.smsCooldown,
        phone: phone ?? this.phone,
      );
}
