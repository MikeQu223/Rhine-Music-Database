/// Qt → Flutter 迁移（T36 / 个人库登录面板）：登录二维码呈现与重生成。
///
/// 本层只负责“画真实位图 + 暴露真实动作”，**不产生二维码图案本身**。
///
/// ## 1. 真实 raster port（核心契约）
/// Qt 侧二维码永远是**位图**，经 image key 进入 HUD 绘制 op：
///  * `NativeHud::image(key, x, y, w, h)` 仅在 key 非空时产出 `{"image", key, ...}`；
///    空 key 不产出任何绘制（Qt/src/NativeHud.cpp:130-134）。
///  * 网易云：`Host::qr(key)` 由本地编码器生成真实 QImage 后入缓存
///    （Qt/src/Host.cpp:846-850，载荷 `https://music.163.com/login?codekey=` + key；
///    Qt/src/Platform.cpp:7-26，qrcodegen 字节模式 / ECC MEDIUM / border 4 / scale 8）。
///  * QQ 与微信：后端下发 `data:image/(png|jpeg|gif|webp);base64,`，经 `Host::qrImage(data)`
///    解码校验后入缓存（Qt/src/MusicAccount.cpp:606-613；Qt/src/Host.cpp:832-845：
///    超过 8 MiB 或前缀不匹配直接拒绝）。
/// 因此 Flutter 侧等价物是 `Image.memory` / `Image.file` 语义的**注入位图**：
/// 本层绝不自绘矩阵 / 方块 / 占位图案；未注入位图时该区域**不产出任何绘制**（与空 key 同义），
/// 也绝不用“假二维码”兜底。
///
/// ## 2. 横屏几何（HUD 绝对坐标，1:1 对齐 Qt）
/// 画布约定：`x` / `y` 为登录弹层原点，`panelWidth` 为可用宽度（Qt `usable`）。
///  * 显示条件：`loginMethod ∈ {"qr", "wechat"}`（Qt/src/NativeHudLibrary.cpp:297）。
///  * 位图：`(x + panelWidth / 2 - 120, y + 260, 240, 240)`（Qt/src/NativeHudLibrary.cpp:298）。
///  * QQ 设备提示（仅 provider == "qq"）：`(x + 53, y + 520 + i * 18)`，13px，宽 `panelWidth - 106`
///    （Qt/src/NativeHudLibrary.cpp:299-305）。
///  * 重生成按钮：`(x + 53, y + 626, 260, 40)`，action `music:qr`，15px
///    （Qt/src/NativeHudLibrary.cpp:308）。登录弹层在模态上下文中绘制
///    （Qt/src/NativeHudModal.cpp:174 置 `m_modalControls = true` → :251 调用 `loginPanel`），
///    故按钮按模态规则：内缩 `min(10, 260 / 8) = 10`、半透明底、标签按 `260 - 20 = 240` 截断
///    （Qt/src/NativeHud.cpp:110-120）。命中矩形仍是整块 260 × 40
///    （Qt/src/NativeHud.cpp:112 `hit(x, y, width, height, action, label)`）。
///  * 倒计时 / 忙碌行：`(x + 53, y + 636)`，15px（Qt/src/NativeHudLibrary.cpp:310-313）。
///  * 状态行：`(x + 53, y + 600)`，15px，宽 `panelWidth - 106`
///    （Qt/src/NativeHudLibrary.cpp:320 `limited(music.loginStatus, x + 53, y + 600, 15, width - 106)`）。
///
/// ## 3. 状态语义与只读契约
/// 六阶段取自 Qt：`idle / preparing / waiting / confirming / complete / failed`
/// （Qt/src/MusicLibrary.h:174 默认 `"idle"`；Qt/src/MusicAccount.cpp:357 / 465 / 515 / 542 / 588 / 654 / 659）。
///  * 可重生成：`loginRetrySeconds() == 0 && loginPhase != "preparing" && loginPhase != "confirming"`
///    （Qt/src/MusicAccount.cpp:304-306）。
///  * 倒计时文案：`请等待 N 秒后重新生成`，否则 `正在处理扫码登录…`
///    （Qt/src/NativeHudLibrary.cpp:310-313）。
///  * code 800（二维码失效 / 登录失败）：Qt 清空 `qr`；非 QQ 置
///    `二维码已过期，请重新生成`，QQ 走 `reportLoginFailure` → 默认
///    `二维码会话已失效或登录失败，请重新生成`
///    （Qt/src/MusicAccount.cpp:643-651 / :9-58）。本层按 provider 选择默认文案
///    （[kLoginQrExpiredText] / [kLoginQrQqExpiredText]），并**不再绘制位图**
///    （与 Qt 清空 qr 一致）。
///  * QQ 取消屏障：`cancelLogin()` 先清 `qrKey` / `qr`、自增 generation，并对
///    `provider == "qq"` 真正等待 `/login/qr/cancel` 返回（`waitCancellation`）后才允许
///    `prepareQR`（Qt/src/MusicAccount.cpp:351-379 与 :539-557）。该窗口内 Qt 的
///    `loginPhase` 为 `preparing`，`canRegenerateLogin()` 因 phase 为 false。
///    [LoginQrSnapshot.cancelBarrierPending] 只是给调用方的提示字段，**不参与**本层
///    `canRegenerateLogin` 谓词；调用方仍须把 phase 置为 `preparing` 才能得到 Qt 的
///    “忙碌且无按钮”呈现。
///
/// ## 4. 竖屏（响应式新增，**无 Qt 竖屏像素证据**）
/// Qt 只定义横屏 stage，没有竖屏像素 / 几何可依据。竖屏分支为新增全语义：
/// 位图水平居中、动作与文案按文档流纵向排列、按可用宽度收敛（不放大超过 240，避免伪造分辨率）。
/// 本文件不声明任何竖屏 Qt 像素一致性。
///
/// ## 5. 条件性接线（不做端到端声明）
/// 网易云的“真实编码”在 Flutter 侧需要集成层注入编码器；本层只消费**已解码的位图**。
/// [resolveNeteaseQrRaster] 是唯一接线入口：未接线（encoder == null）时返回 null，
/// 绝不合成占位位图。本文件不声明任何端到端（抓码 → 扫码 → 登录）可用性。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

// ─────────────────── 1. Qt 证据常量（横屏 1:1，逐条带出处） ───────────────────

/// 二维码绘制条件：`loginMethod ∈ {"qr", "wechat"}`。
/// Qt: Qt/src/NativeHudLibrary.cpp:297
const Set<String> kLoginQrMethods = <String>{'qr', 'wechat'};

/// Qt `MusicLibrary::loginMethod` 的默认值。
/// Qt: Qt/src/MusicLibrary.h:175
const String kLoginQrDefaultMethod = 'qr';

/// 只有 QQ 才有微信扫码分支与设备提示。
/// Qt: Qt/src/NativeHudLibrary.cpp:299
const String kLoginQrQqProvider = 'qq';

/// 位图边长（正方形）。
/// Qt: Qt/src/NativeHudLibrary.cpp:298
const double kLoginQrSide = 240;

/// 位图相对弹层水平中心的左偏移。
/// Qt: Qt/src/NativeHudLibrary.cpp:298
const double kLoginQrCenterInset = 120;

/// 位图顶（相对弹层 y）。
/// Qt: Qt/src/NativeHudLibrary.cpp:298
const double kLoginQrTop = 260;

/// 文本与控件左内缩。
/// Qt: Qt/src/NativeHudLibrary.cpp:308 / 310 / 313 / 320
const double kLoginQrLeftInset = 53;

/// 内容宽度内缩（即 `width - 106`）。
/// Qt: Qt/src/NativeHudLibrary.cpp:302 / 320
const double kLoginQrTextInset = 106;

/// QQ 设备提示：顶 520、行高 18、字号 13。
/// Qt: Qt/src/NativeHudLibrary.cpp:300-304
const double kLoginQrQqNoticeTop = 520;
const double kLoginQrQqNoticeLineHeight = 18;
const double kLoginQrQqNoticeFontSize = 13;

/// QQ 设备提示逐字原文。
/// Qt: Qt/src/NativeHudLibrary.cpp:301
const String kLoginQrQqDeviceNotice = 'QQ 音乐账号只允许本人 7 天内在最多 5 台设备上登录，如登录失败，请在设备管理中删除无用设备。';

/// 重生成按钮矩形 `(x + 53, y + 626, 260, 40)`，字号 15。
/// Qt: Qt/src/NativeHudLibrary.cpp:308
const double kLoginQrRegenerateTop = 626;
const double kLoginQrRegenerateWidth = 260;
const double kLoginQrRegenerateHeight = 40;
const double kLoginQrRegenerateFontSize = 15;

/// 模态按钮内缩 = `min(10, width / 8) = min(10, 32.5) = 10`。
/// Qt: Qt/src/NativeHud.cpp:113
const double kLoginQrRegenerateInset = 10;

/// 按钮标签笔原点纵向偏移 = `(40 - 15) / 2 - 4 = 8.5`。
/// Qt: Qt/src/NativeHud.cpp:118-119
const double kLoginQrRegenerateLabelTop = 8.5;

/// 重生成按钮标签。
/// Qt: Qt/src/NativeHudLibrary.cpp:308
const String kLoginQrRegenerateLabel = '重新生成二维码';

/// 重生成按钮 action id（HUD 命中表的 action 字段）。
/// Qt: Qt/src/NativeHudLibrary.cpp:308
const String kLoginQrRegenerateActionId = 'music:qr';

/// 倒计时 / 忙碌行 `(x + 53, y + 636)`，字号 15。
/// Qt: Qt/src/NativeHudLibrary.cpp:310-313
const double kLoginQrTrailingTop = 636;
const double kLoginQrTrailingFontSize = 15;

/// `请等待 N 秒后重新生成`。
/// Qt: Qt/src/NativeHudLibrary.cpp:312
const String kLoginQrWaitPrefix = '请等待 ';
const String kLoginQrWaitSuffix = ' 秒后重新生成';

/// `正在处理扫码登录…`。
/// Qt: Qt/src/NativeHudLibrary.cpp:312
const String kLoginQrBusyText = '正在处理扫码登录…';

/// 状态行 `(x + 53, y + 600)`，字号 15，宽 `width - 106`。
/// Qt: Qt/src/NativeHudLibrary.cpp:320
const double kLoginQrStatusTop = 600;
const double kLoginQrStatusFontSize = 15;

/// code 800 的默认失效文案：非 QQ（网易云 / 酷狗）分支。
/// Qt/src/MusicAccount.cpp:643-651 `failLogin("二维码已过期，请重新生成")`。
const String kLoginQrExpiredText = '二维码已过期，请重新生成';

/// code 800 的默认失效文案：QQ 分支，`reportLoginFailure` 的兜底文案。
/// Qt/src/MusicAccount.cpp:9-58（loginFailureMessage，code 800）与 :643-651。
const String kLoginQrQqExpiredText = '二维码会话已失效或登录失败，请重新生成';

/// 模态按钮底（Qt 亮色 {0.44, 0.49, 0.36, 0.1}、暗色 {0.55, 0.59, 0.46, 0.13}，0..1 浮点 RGBA）。
/// Qt: Qt/src/NativeHud.cpp:114-116
const Color kLoginQrRegenerateFillLight = Color.fromRGBO(112, 125, 92, 0.1);
const Color kLoginQrRegenerateFillDark = Color.fromRGBO(140, 150, 117, 0.13);

/// Qt ink()：dark {0.92, 0.92, 0.92, 1, "calibratedWhite"}、
/// light {0.08, 0.085, 0.075, 1, "calibratedRGB"}（Qt/src/NativeHud.cpp:10-15）。
/// Qt 的 text() 从不读环境默认色；本层所有 Text 必须显式带此色。
const Color kLoginQrInkDark = Color.fromRGBO(235, 235, 235, 1);
const Color kLoginQrInkLight = Color.fromRGBO(20, 22, 19, 1);

/// 竖屏布局常量（**响应式新增，无 Qt 竖屏像素证据**）。
const double kLoginQrPortraitTop = 24;
const double kLoginQrPortraitInset = 24;
const double kLoginQrPortraitRowGap = 24;
const double kLoginQrPortraitButtonHeight = 48;

// ───────────────────────────── 2. 状态与快照模型 ─────────────────────────────

/// 六阶段，与 Qt `loginPhase` 一一对应。
/// Qt: Qt/src/MusicLibrary.h:174；Qt/src/MusicAccount.cpp:357 / 465 / 515 / 542 / 588 / 654 / 659
enum LoginQrPhase {
  /// `"idle"`：未开始或已取消。
  idle,

  /// `"preparing"`：取消屏障 / 取 key / 取图。此阶段不可重生成。
  preparing,

  /// `"waiting"`：已有码，等待扫描。
  waiting,

  /// `"confirming"`：已扫描（802）/ 已确认（803）。此阶段不可重生成。
  confirming,

  /// `"complete"`：已登录。
  complete,

  /// `"failed"`：失败（含取消失败、二维码生成失败、code 800）。
  failed;

  /// 由 Qt `loginPhase` 字符串映射；未识别 → null（不臆造 Qt 之外的阶段）。
  static LoginQrPhase? fromWire(String raw) {
    switch (raw) {
      case 'idle':
        return LoginQrPhase.idle;
      case 'preparing':
        return LoginQrPhase.preparing;
      case 'waiting':
        return LoginQrPhase.waiting;
      case 'confirming':
        return LoginQrPhase.confirming;
      case 'complete':
        return LoginQrPhase.complete;
      case 'failed':
        return LoginQrPhase.failed;
      default:
        return null;
    }
  }
}

/// 注入的真实位图。两个变体即 Qt 的两条 raster 来源。
@immutable
abstract class LoginQrRaster {
  const LoginQrRaster();

  /// 空位图等价于 Qt 的空 image key（不绘制）。
  bool get isEmpty;
}

/// 内存位图：后端 `data:image/...;base64,` 解码后的字节（`Image.memory` 语义）。
/// Qt: Qt/src/MusicAccount.cpp:606-613 → Qt/src/Host.cpp:832-845
@immutable
class LoginQrMemoryRaster extends LoginQrRaster {
  const LoginQrMemoryRaster(this.bytes);

  final Uint8List bytes;

  @override
  bool get isEmpty => bytes.isEmpty;
}

/// 文件位图：本地落盘的 raster 路径（`Image.file` 语义）。
@immutable
class LoginQrFileRaster extends LoginQrRaster {
  const LoginQrFileRaster(this.path);

  final String path;

  @override
  bool get isEmpty => path.isEmpty;
}

/// 登录二维码区的一次快照（只读，由集成层注入）。
@immutable
class LoginQrSnapshot {
  const LoginQrSnapshot({
    this.phase = LoginQrPhase.idle,
    this.raster,
    this.retrySeconds = 0,
    this.cancelBarrierPending = false,
    this.sessionExpired = false,
    this.statusText,
  });

  /// 六阶段之一。
  final LoginQrPhase phase;

  /// 已解码的真实位图；null 表示没有可绘制位图。
  final LoginQrRaster? raster;

  /// Qt `loginRetrySeconds()`：剩余冷却秒（向上取整）。
  /// Qt: Qt/src/MusicAccount.cpp:299-302
  final int retrySeconds;

  /// QQ 取消屏障窗口：上一 `qrKey` 的 `/login/qr/cancel` 尚未返回。
  /// 仅供调用方决定 phase/status；本层谓词不读它（Qt 只看 phase 与冷却）。
  /// Qt: Qt/src/MusicAccount.cpp:343-379 / 539-557
  final bool cancelBarrierPending;

  /// code 800：会话已失效（Qt 会清空 `qr`）。
  /// Qt: Qt/src/MusicAccount.cpp:643-651
  final bool sessionExpired;

  /// Qt `loginStatus` 原文；null 时按状态推导（失效文案）。
  final String? statusText;

  /// 是否存在可绘制的真实位图。
  bool get hasRaster {
    final LoginQrRaster? value = raster;
    return value != null && !value.isEmpty;
  }

  /// Qt `canRegenerateLogin()`：`loginRetrySeconds() == 0 && loginPhase != "preparing"
  /// && loginPhase != "confirming"`（Qt/src/MusicAccount.cpp:304-306）。
  /// QQ 取消屏障不是该谓词的一部分：cancelLogin 同步把 phase 置 "idle"（:352-361），
  /// 屏障窗口由调用方的 phase/status 表达；这里不额外收紧按钮可见性。
  bool get canRegenerateLogin =>
      retrySeconds <= 0 &&
      phase != LoginQrPhase.preparing &&
      phase != LoginQrPhase.confirming;
}

/// 由快照推导的纯呈现决策（便于逐分支断言，不含任何绘制）。
@immutable
class LoginQrPresentation {
  const LoginQrPresentation({
    required this.renderRaster,
    required this.showRegenerateButton,
    required this.trailingLabel,
    required this.statusLabel,
  });

  /// 是否绘制真实位图。
  final bool renderRaster;

  /// 是否显示 `重新生成二维码` 按钮（Qt 的 `if (music.canRegenerateLogin())` 分支）。
  final bool showRegenerateButton;

  /// 倒计时 / 忙碌行文案；显示按钮时为 null。
  final String? trailingLabel;

  /// 状态行文案；null 表示该行不绘制。
  final String? statusLabel;

  /// 纯函数推导，不含副作用。
  /// Qt: Qt/src/NativeHudLibrary.cpp:307-320
  static LoginQrPresentation of(
    LoginQrSnapshot snapshot, {
    String provider = '',
  }) {
    final bool renderRaster = snapshot.hasRaster && !snapshot.sessionExpired;
    final bool canRegenerate = snapshot.canRegenerateLogin;

    final String? trailing;
    if (canRegenerate) {
      trailing = null;
    } else if (snapshot.retrySeconds > 0) {
      trailing = kLoginQrWaitPrefix + snapshot.retrySeconds.toString() + kLoginQrWaitSuffix;
    } else {
      trailing = kLoginQrBusyText;
    }

    // code 800 的默认文案按 provider 分流（QQ 走 loginFailureMessage 兜底）。
    final String expiredText = provider == kLoginQrQqProvider
        ? kLoginQrQqExpiredText
        : kLoginQrExpiredText;
    final String? status = snapshot.statusText ??
        (snapshot.sessionExpired ? expiredText : null);

    return LoginQrPresentation(
      renderRaster: renderRaster,
      showRegenerateButton: canRegenerate,
      trailingLabel: trailing,
      statusLabel: status,
    );
  }
}

/// 横屏几何：Qt 唯一有像素证据的方向，逐点 1:1。
@immutable
class LoginQrGeometry {
  const LoginQrGeometry({
    required this.rasterRect,
    required this.regenerateRect,
    required this.trailingTextOrigin,
    required this.statusTextOrigin,
    required this.qqNoticeOrigin,
    required this.statusTextWidth,
    required this.qqNoticeWidth,
  });

  /// 以弹层原点 `(x, y)` 与可用宽度 `width` 生成横屏几何。
  factory LoginQrGeometry.landscape({
    required double x,
    required double y,
    required double width,
  }) {
    return LoginQrGeometry(
      rasterRect: Rect.fromLTWH(
        x + width / 2 - kLoginQrCenterInset,
        y + kLoginQrTop,
        kLoginQrSide,
        kLoginQrSide,
      ),
      regenerateRect: Rect.fromLTWH(
        x + kLoginQrLeftInset,
        y + kLoginQrRegenerateTop,
        kLoginQrRegenerateWidth,
        kLoginQrRegenerateHeight,
      ),
      trailingTextOrigin: Offset(x + kLoginQrLeftInset, y + kLoginQrTrailingTop),
      statusTextOrigin: Offset(x + kLoginQrLeftInset, y + kLoginQrStatusTop),
      qqNoticeOrigin: Offset(x + kLoginQrLeftInset, y + kLoginQrQqNoticeTop),
      statusTextWidth: width - kLoginQrTextInset,
      qqNoticeWidth: width - kLoginQrTextInset,
    );
  }

  /// 位图矩形。
  /// Qt: Qt/src/NativeHudLibrary.cpp:298
  final Rect rasterRect;

  /// 重生成按钮矩形（同时也是命中矩形）。
  /// Qt: Qt/src/NativeHudLibrary.cpp:308 / Qt/src/NativeHud.cpp:112
  final Rect regenerateRect;

  /// 倒计时 / 忙碌行笔原点。
  /// Qt: Qt/src/NativeHudLibrary.cpp:310-313
  final Offset trailingTextOrigin;

  /// 状态行笔原点。
  /// Qt: Qt/src/NativeHudLibrary.cpp:320
  final Offset statusTextOrigin;

  /// QQ 设备提示首行笔原点。
  /// Qt: Qt/src/NativeHudLibrary.cpp:300-304
  final Offset qqNoticeOrigin;

  /// 状态行可用宽度。
  final double statusTextWidth;

  /// QQ 设备提示可用宽度。
  final double qqNoticeWidth;
}

/// widget 键（仅用于测试定位，不参与绘制）。
abstract final class LoginQrKeys {
  static const Key raster = ValueKey<String>('login-qr.raster');
  static const Key regenerate = ValueKey<String>('login-qr.regenerate');
  static const Key trailingText = ValueKey<String>('login-qr.trailing');
  static const Key statusText = ValueKey<String>('login-qr.status');
  static const Key qqNotice = ValueKey<String>('login-qr.qq-notice');
}

/// 动作回调：直接携带 Qt action id，便于 1:1 接到 HUD 命中表。
typedef LoginQrActionHandler = void Function(String actionId);

/// 真实编码器端口（条件性接线）。
/// 网易云由本地编码产生 raster（Qt: Qt/src/Host.cpp:846-850 → Qt/src/Platform.cpp:7-26）；
/// Flutter 侧等价编码器由集成层注入。
typedef LoginQrRasterEncoder = Future<LoginQrMemoryRaster?> Function(String qrKey);

/// 二维码区是否出现。
/// Qt: Qt/src/NativeHudLibrary.cpp:297
bool showsLoginQr(String loginMethod) => kLoginQrMethods.contains(loginMethod);

/// 条件性接线的唯一入口：把注入编码器的结果转成 raster。
///
/// 未接线（[encoder] 为 null）或 [qrKey] 为空时返回 null —— **绝不合成占位位图**。
/// 只有集成层调用本函数；[LoginQrLayer] 自身永不调用编码器。
Future<LoginQrRaster?> resolveNeteaseQrRaster({
  required LoginQrRasterEncoder? encoder,
  required String qrKey,
}) async {
  if (encoder == null || qrKey.isEmpty) {
    return null;
  }
  return encoder(qrKey);
}

// ─────────────────────────────── 3. 呈现层 ───────────────────────────────

/// 登录弹层中的二维码区（横屏 1:1 / 竖屏响应式新增）。
///
/// 使用 HUD 绝对坐标：调用方应把它放在坐标原点（例如全屏 Stack 的 `Positioned.fill`），
/// 与 Qt 的 op 坐标系一致。
class LoginQrLayer extends StatelessWidget {
  const LoginQrLayer({
    super.key,
    required this.x,
    required this.y,
    required this.panelWidth,
    required this.snapshot,
    this.loginMethod = kLoginQrDefaultMethod,
    this.provider = '',
    this.onAction,
    this.portrait = false,
    this.dark = false,
    this.textOriginInset = 0,
  });

  /// 弹层原点 x（Qt `x`）。
  final double x;

  /// 弹层原点 y（Qt `y`）。
  final double y;

  /// 弹层可用宽度（Qt `usable` / `width`）。
  final double panelWidth;

  /// 只读快照。
  final LoginQrSnapshot snapshot;

  /// Qt `music.loginMethod`；非 `qr` / `wechat` 时本层不产出任何绘制。
  final String loginMethod;

  /// Qt `music.provider`；仅 `qq` 有设备提示。
  final String provider;

  /// 动作回调（带 Qt action id）。
  final LoginQrActionHandler? onAction;

  /// 竖屏分支（**响应式新增，无 Qt 竖屏像素证据**）。
  final bool portrait;

  /// 暗色主题（只影响模态按钮底色）。
  final bool dark;

  /// Qt `text()` 的 y 是笔原点，盒顶 = y + bounds.y（Qt/src/NativeHud.cpp:80-85）；
  /// 本层以文本盒顶对齐该 y，集成时用本参数叠加 glyph 层的基线校正（baseline 1.044 契约）。
  /// 仅作用于横屏绝对布局。
  final double textOriginInset;

  @override
  Widget build(BuildContext context) {
    // Qt: Qt/src/NativeHudLibrary.cpp:297
    if (!showsLoginQr(loginMethod)) {
      return const SizedBox.shrink();
    }
    final LoginQrPresentation presentation =
        LoginQrPresentation.of(snapshot, provider: provider);
    return portrait ? _portrait(presentation) : _landscape(presentation);
  }

  // ── 横屏：绝对坐标，1:1 ──

  Widget _landscape(LoginQrPresentation presentation) {
    final LoginQrGeometry geometry =
        LoginQrGeometry.landscape(x: x, y: y, width: panelWidth);
    final List<Widget> children = <Widget>[];

    if (presentation.renderRaster) {
      // Qt: Qt/src/NativeHudLibrary.cpp:298
      children.add(Positioned.fromRect(
        rect: geometry.rasterRect,
        child: _rasterWidget(),
      ));
    }

    if (provider == kLoginQrQqProvider) {
      // Qt: Qt/src/NativeHudLibrary.cpp:299-305
      children.add(Positioned(
        left: geometry.qqNoticeOrigin.dx,
        top: geometry.qqNoticeOrigin.dy + textOriginInset,
        width: geometry.qqNoticeWidth,
        child: Text(
          kLoginQrQqDeviceNotice,
          key: LoginQrKeys.qqNotice,
          // 行距 18 / 字号 13，保持 Qt 的 18px 行距。
          style: TextStyle(
            fontSize: kLoginQrQqNoticeFontSize,
            height: kLoginQrQqNoticeLineHeight / kLoginQrQqNoticeFontSize,
            color: dark ? kLoginQrInkDark : kLoginQrInkLight,
          ),
        ),
      ));
    }

    if (presentation.showRegenerateButton) {
      // Qt: Qt/src/NativeHudLibrary.cpp:308
      children.add(Positioned.fromRect(
        rect: geometry.regenerateRect,
        child: _regenerate(),
      ));
    } else {
      final String? trailing = presentation.trailingLabel;
      if (trailing != null) {
        // Qt: Qt/src/NativeHudLibrary.cpp:310-313
        children.add(Positioned(
          left: geometry.trailingTextOrigin.dx,
          top: geometry.trailingTextOrigin.dy + textOriginInset,
          child: Text(
            trailing,
            key: LoginQrKeys.trailingText,
            style: TextStyle(
              fontSize: kLoginQrTrailingFontSize,
              color: dark ? kLoginQrInkDark : kLoginQrInkLight,
            ),
          ),
        ));
      }
    }

    final String? status = presentation.statusLabel;
    if (status != null) {
      // Qt: Qt/src/NativeHudLibrary.cpp:320，limited() 单行 + "…"
      children.add(Positioned(
        left: geometry.statusTextOrigin.dx,
        top: geometry.statusTextOrigin.dy + textOriginInset,
        width: geometry.statusTextWidth,
        child: Text(
          status,
          key: LoginQrKeys.statusText,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: kLoginQrStatusFontSize,
            color: dark ? kLoginQrInkDark : kLoginQrInkLight,
          ),
        ),
      ));
    }

    return Stack(clipBehavior: Clip.none, children: children);
  }

  // ── 竖屏：文档流，响应式新增（无 Qt 竖屏像素证据） ──

  Widget _portrait(LoginQrPresentation presentation) {
    final double available = math.max(0.0, panelWidth - kLoginQrPortraitInset * 2);
    final double side = math.min(kLoginQrSide, available);
    final List<Widget> rows = <Widget>[];

    if (presentation.renderRaster) {
      rows.add(Center(
        child: SizedBox(width: side, height: side, child: _rasterWidget()),
      ));
    }

    if (provider == kLoginQrQqProvider) {
      rows.add(Text(
        kLoginQrQqDeviceNotice,
        key: LoginQrKeys.qqNotice,
        style: TextStyle(
          fontSize: kLoginQrQqNoticeFontSize,
          height: kLoginQrQqNoticeLineHeight / kLoginQrQqNoticeFontSize,
          color: dark ? kLoginQrInkDark : kLoginQrInkLight,
        ),
      ));
    }

    if (presentation.showRegenerateButton) {
      rows.add(SizedBox(height: kLoginQrPortraitButtonHeight, child: _regenerate()));
    } else {
      final String? trailing = presentation.trailingLabel;
      if (trailing != null) {
        rows.add(Text(
          trailing,
          key: LoginQrKeys.trailingText,
          style: TextStyle(
            fontSize: kLoginQrTrailingFontSize,
            color: dark ? kLoginQrInkDark : kLoginQrInkLight,
          ),
        ));
      }
    }

    final String? status = presentation.statusLabel;
    if (status != null) {
      rows.add(Text(
        status,
        key: LoginQrKeys.statusText,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: kLoginQrStatusFontSize,
          color: dark ? kLoginQrInkDark : kLoginQrInkLight,
        ),
      ));
    }

    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned(
          left: x + kLoginQrPortraitInset,
          top: y + kLoginQrPortraitTop,
          width: available,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _spaced(rows),
          ),
        ),
      ],
    );
  }

  static List<Widget> _spaced(List<Widget> rows) {
    if (rows.length < 2) {
      return rows;
    }
    final List<Widget> out = <Widget>[];
    for (int i = 0; i < rows.length; i++) {
      if (i > 0) {
        out.add(const SizedBox(height: kLoginQrPortraitRowGap));
      }
      out.add(rows[i]);
    }
    return out;
  }

  // ── 真实位图（唯一绘制来源） ──

  Widget _rasterWidget() {
    final LoginQrRaster? value = snapshot.raster;
    if (value == null || value.isEmpty) {
      // Qt: Qt/src/NativeHud.cpp:130-134 —— 空 key 不产出任何绘制；
      // 这里同样不画任何东西，绝不合成占位二维码。
      return const SizedBox.shrink();
    }
    if (value is LoginQrMemoryRaster) {
      // Qt `image(key, x, y, w, h)` 把位图拉伸到目标矩形；Flutter 默认
      // scaleDown 不会放大，必须显式 BoxFit.fill。
      return Image.memory(
        value.bytes,
        key: LoginQrKeys.raster,
        fit: BoxFit.fill,
        gaplessPlayback: true,
        errorBuilder: _noFakeQr,
      );
    }
    if (value is LoginQrFileRaster) {
      return Image.file(
        File(value.path),
        key: LoginQrKeys.raster,
        fit: BoxFit.fill,
        gaplessPlayback: true,
        errorBuilder: _noFakeQr,
      );
    }
    return const SizedBox.shrink();
  }

  /// 解码失败 → 什么都不画；绝不用图案兜底。
  static Widget _noFakeQr(BuildContext context, Object error, StackTrace? stackTrace) {
    return const SizedBox.shrink();
  }

  // ── 重生成按钮（模态规则） ──

  Widget _regenerate() {
    final LoginQrActionHandler? handler = onAction;
    return Semantics(
      key: LoginQrKeys.regenerate,
      button: true,
      enabled: true,
      label: kLoginQrRegenerateLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: handler == null ? null : () => handler(kLoginQrRegenerateActionId),
        child: ColoredBox(
          // Qt: Qt/src/NativeHud.cpp:114-116
          color: dark ? kLoginQrRegenerateFillDark : kLoginQrRegenerateFillLight,
          child: Padding(
            // 左内缩 + 右侧同宽内缩 ⇒ 标签可用宽度 260 - 20 = 240（Qt fit(..., width - inset * 2)）。
            padding: const EdgeInsets.only(
              left: kLoginQrRegenerateInset,
              right: kLoginQrRegenerateInset,
              top: kLoginQrRegenerateLabelTop,
            ),
            child: Text(
              kLoginQrRegenerateLabel,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: kLoginQrRegenerateFontSize,
                color: dark ? kLoginQrInkDark : kLoginQrInkLight,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
