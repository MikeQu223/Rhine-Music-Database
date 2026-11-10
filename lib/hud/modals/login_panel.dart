/// Login panel producer for the personal-library login modal.
///
/// 1:1 port of NativeHud::loginPanel (Qt/src/NativeHudLibrary.cpp:270-323), the
/// six login phases and the QR / phone / SMS timeline in
/// Qt/src/MusicAccount.cpp, and the phone form contract in
/// Qt/qml/Overlay.qml:354-483.
///
/// This file is deliberately self-contained. The worktree has no
/// lib/hud/protocol/**, no glyph layer and no hit input layer yet, so the two
/// small ports the panel needs ([LoginPanelSink], [LoginPanelGlyphs]) and the
/// snapshot model ([LoginPanelSnapshot]) are declared here and are meant to be
/// injected by the integrator. Nothing here imports another module, and nothing
/// here invents data for a missing dependency: an absent input stays absent.
///
/// Landscape geometry is the literal Qt pixel set. Portrait geometry is a new
/// responsive surface and has no Qt portrait pixel evidence at all - the Qt HUD
/// only ever lays out at stage width and is landscape on Android - so every
/// portrait number below is marked as an addition rather than a port.
///
/// Modal chrome has two owners, neither in this file
/// (plan:180: 3D → HUD → modal mask → hits → chrome):
/// - the mask slot (before content) owns the full-screen mask and the opaque modal
///   fill (Qt/src/NativeHudModal.cpp:163-165, :171-172);
/// - the chrome layer (after hits) owns the RHINE LAB row / title / subtitle /
///   "← 返回" (Qt/src/NativeHudModal.cpp:198-202) and the single close-modal hit,
///   implemented by the planned lib/hud/pages/chrome.dart (PAGE-ARCHIVE).
/// This producer emits only the login panel content: no fill, no foreground chrome,
/// no duplicate close-modal hit.
library;

// ---------------------------------------------------------------------------
// Providers and the six login paths
// ---------------------------------------------------------------------------

/// Account source ids, exactly the literals Qt stores and compares
/// (Qt/src/MusicAccount.cpp:202, Qt/src/MusicLibrary.h:45-50).
const String loginProviderNetease = 'netease';
const String loginProviderQq = 'qq';
const String loginProviderKugou = 'kugou';
const String loginProviderLocal = 'local';
const String loginProviderSiren = 'siren';

/// Kugou edition ids (Qt/src/NativeHudLibrary.cpp:279,
/// Qt/src/MusicAccount.cpp:201).
const String loginKugouEditionStandard = 'standard';
const String loginKugouEditionLite = 'lite';

/// Edition order of the two kugou buttons (Qt/src/NativeHudLibrary.cpp:279).
const List<String> loginKugouEditions = <String>[
  loginKugouEditionStandard,
  loginKugouEditionLite,
];

/// Provider display name: MusicApi::providerName (Qt/src/MusicApi.cpp:10-24)
/// plus the kugou-lite override from MusicLibrary::providerName
/// (Qt/src/MusicLibrary.cpp:105-110).
///
/// The default arm returns the netease name because that is what Qt's chain
/// falls through to (Qt/src/MusicApi.cpp:23).
String loginProviderName(
  String provider, {
  String kugouEdition = loginKugouEditionStandard,
}) {
  if (provider == loginProviderLocal) {
    return '本地音乐';
  }
  if (provider == loginProviderQq) {
    return 'QQ 音乐';
  }
  if (provider == loginProviderKugou) {
    return kugouEdition == loginKugouEditionLite ? '酷狗概念版' : '酷狗音乐';
  }
  if (provider == loginProviderSiren) {
    return '塞壬唱片';
  }
  return '网易云音乐';
}

/// local and siren have no login at all: startLogin returns before doing
/// anything (Qt/src/MusicAccount.cpp:525-528) and restoreAccount skips both
/// (Qt/src/MusicAccount.cpp:139-145). Siren is a local-favourites shelf, not an
/// account (Qt/src/MusicAccount.cpp:75-76,100-104).
bool loginProviderCanLogin(String provider) =>
    provider != loginProviderLocal && provider != loginProviderSiren;

/// Method ids (Qt/src/NativeHudLibrary.cpp:272-277,288-295).
const String loginMethodQr = 'qr';
const String loginMethodWechat = 'wechat';
const String loginMethodPhone = 'phone';

/// One method pill: the id that goes into the action string and the label Qt
/// paints on it.
final class LoginMethodOption {
  const LoginMethodOption({required this.id, required this.label});

  /// qr, wechat or phone; the action is 'music:login-method:' + id.
  final String id;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is LoginMethodOption && other.id == id && other.label == label;

  @override
  int get hashCode => Object.hash(id, label);

  @override
  String toString() => 'LoginMethodOption(' + id + ', ' + label + ')';
}

/// The method pills for one provider, in Qt order.
///
/// Reproduces Qt/src/NativeHudLibrary.cpp:272-277 exactly:
/// qq -> {qr, wechat}, netease -> {qr, phone} and {qr} for everybody else.
/// Two paths deliberately return nothing:
///
/// - kugou is cleared by the literal methods.clear()
///   (Qt/src/NativeHudLibrary.cpp:286) because kugou selects an *edition*
///   instead of a method. That is the mechanism that makes "kugou has SMS"
///   impossible rather than merely untested, and it is the migration's
///   plan-level Fail condition (docs/superpowers/plans/
///   2026-11-09-qt-to-flutter-parity-plan.md:635).
/// - local / siren never open the login modal; see [loginProviderCanLogin].
///
/// The label of the qr pill is provider-dependent
/// (Qt/src/NativeHudLibrary.cpp:288-291): qq says 手机 QQ 扫码 and every other
/// provider says providerName + 扫码. The wechat label is shared.
List<LoginMethodOption> loginMethodOptions({
  required String provider,
  required String providerName,
}) {
  if (provider == loginProviderQq) {
    return const <LoginMethodOption>[
      LoginMethodOption(id: loginMethodQr, label: '手机 QQ 扫码'),
      LoginMethodOption(id: loginMethodWechat, label: '微信扫码'),
    ];
  }
  if (provider == loginProviderNetease) {
    return <LoginMethodOption>[
      LoginMethodOption(id: loginMethodQr, label: providerName + '扫码'),
      const LoginMethodOption(id: loginMethodPhone, label: '短信验证码'),
    ];
  }
  if (provider == loginProviderKugou) {
    // methods.clear() - see the doc above and NativeHudLibrary.cpp:286.
    return const <LoginMethodOption>[];
  }
  if (!loginProviderCanLogin(provider)) {
    return const <LoginMethodOption>[];
  }
  return <LoginMethodOption>[
    LoginMethodOption(id: loginMethodQr, label: providerName + '扫码'),
  ];
}

/// The label of a single method id, from the same label table Qt builds at
/// Qt/src/NativeHudLibrary.cpp:288-291.
///
/// Throws [ArgumentError] for an id Qt never labels, so an unknown method can
/// never silently render as its own raw id.
String loginMethodLabel({
  required String method,
  required String provider,
  required String providerName,
}) {
  switch (method) {
    case loginMethodQr:
      return provider == loginProviderQq ? '手机 QQ 扫码' : providerName + '扫码';
    case loginMethodWechat:
      return '微信扫码';
    case loginMethodPhone:
      return '短信验证码';
    default:
      throw ArgumentError.value(method, 'method', 'unknown login method');
  }
}

/// Edition label (Qt/src/NativeHudLibrary.cpp:282: lite is the concept edition,
/// everything else the standard one).
String loginKugouEditionLabel(String edition) =>
    edition == loginKugouEditionLite ? '酷狗概念版' : '酷狗标准版';

/// The selection marker Qt prefixes to the active edition label
/// (Qt/src/NativeHudLibrary.cpp:283).
const String loginKugouEditionSelectedPrefix = '✓ ';

// ---------------------------------------------------------------------------
// Six phases
// ---------------------------------------------------------------------------

/// The six login phases MusicLibrary::loginPhase can hold.
///
/// Evidence by literal assignment site: idle Qt/src/MusicAccount.cpp:357,
/// preparing :542 (and the guard at :305), waiting :588, confirming :654,659
/// (and the guard at :305), failed :311,465,532, complete :515.
enum LoginPhase {
  idle('idle'),
  preparing('preparing'),
  waiting('waiting'),
  confirming('confirming'),
  failed('failed'),
  complete('complete');

  const LoginPhase(this.wire);

  /// The literal Qt string.
  final String wire;

  /// The phase for a delivered wire string, or null when the producer sent
  /// something this port does not know. Unknown phases stay unknown instead of
  /// being folded into [LoginPhase.idle].
  static LoginPhase? fromWire(String value) {
    for (final phase in LoginPhase.values) {
      if (phase.wire == value) {
        return phase;
      }
    }
    return null;
  }
}

/// What the QR footer renders: Qt/src/NativeHudLibrary.cpp:307-314 turns the
/// pair (regenerable, remaining seconds) into exactly these three states.
enum LoginRegenerateState {
  /// canRegenerateLogin() - the 重新生成二维码 button.
  regenerateButton,

  /// Not regenerable and the cooldown still runs - 请等待 N 秒后重新生成.
  waitCountdown,

  /// Not regenerable and no seconds left (phase preparing/confirming) -
  /// 正在处理扫码登录…
  processing,
}

/// Which of the three QR footer states [emitLoginPanel] renders
/// (Qt/src/NativeHudLibrary.cpp:307-314).
LoginRegenerateState loginRegenerateState(
  LoginPanelSnapshot snapshot,
  int nowMs,
) {
  if (snapshot.canRegenerateLogin(nowMs)) {
    return LoginRegenerateState.regenerateButton;
  }
  return snapshot.loginRetrySeconds(nowMs) > 0
      ? LoginRegenerateState.waitCountdown
      : LoginRegenerateState.processing;
}

// ---------------------------------------------------------------------------
// Injected clock and the countdowns it drives
// ---------------------------------------------------------------------------

/// The QR cooldown and the SMS resend interval are wall-clock deadlines, not
/// timers: both are derived from QDateTime::currentMSecsSinceEpoch()
/// (Qt/src/MusicAccount.cpp:300,382) at read time. This port takes the same
/// shape - an int millisecond "now" supplied by the caller - so the countdown
/// is testable without a real Timer and without waiting.
///
/// Seconds are rounded up, (remaining + 999) / 1000
/// (Qt/src/MusicAccount.cpp:301,327,383), clamped at zero, so any positive
/// remainder reads as 1 second.
int loginCeilSeconds(int remainingMs) =>
    remainingMs <= 0 ? 0 : (remainingMs + 999) ~/ 1000;

/// SMS resend interval: the app-side 60 s wall clock, which Qt documents as not
/// changing any upstream parameter (Qt/src/MusicAccount.cpp:417-419).
const int loginSmsResendIntervalMs = 60000;

/// QR poll cadence (Qt/src/MusicAccount.cpp:631, host->schedule(1000, ...)).
const int loginQrPollIntervalMs = 1000;

/// QR poll budget: count >= 300 fails with 二维码超时，请重新生成
/// (Qt/src/MusicAccount.cpp:626-628).
const int loginQrPollTimeoutCount = 300;

/// Mainland-China phone shape, ^1[0-9]{10}$
/// (Qt/src/MusicAccount.cpp:407,438).
final RegExp loginMainlandPhonePattern = RegExp(r'^1[0-9]{10}$');

/// SMS code shape, ^[0-9]{4,8}$ (Qt/src/MusicAccount.cpp:439).
final RegExp loginSmsCaptchaPattern = RegExp(r'^[0-9]{4,8}$');

/// The four QR check codes Qt accepts, plus its fallback.
///
/// Qt/src/MusicAccount.cpp:665 passes {800, 801, 802, 803} as the accepted set
/// and :642 defaults an absent code to 800.
enum LoginQrCheckOutcome {
  /// 800 - session dead; the account layer clears the QR
  /// (Qt/src/MusicAccount.cpp:643-651).
  failed,

  /// 802 - scanned, waiting for the phone confirmation
  /// (Qt/src/MusicAccount.cpp:653-657).
  scannerConfirmed,

  /// 803 - authorized, the credential exchange starts
  /// (Qt/src/MusicAccount.cpp:658-662).
  authorized,

  /// 801 (and any other delivered value) - keep polling
  /// (Qt/src/MusicAccount.cpp:663).
  keepPolling,
}

/// Maps a /login/qr/check code to its branch (Qt/src/MusicAccount.cpp:642-663).
/// 801 is not special-cased by Qt; it falls through to the next poll like any
/// other unlisted code.
LoginQrCheckOutcome loginQrCheckOutcome(int? code) {
  switch (code ?? 800) {
    case 800:
      return LoginQrCheckOutcome.failed;
    case 802:
      return LoginQrCheckOutcome.scannerConfirmed;
    case 803:
      return LoginQrCheckOutcome.authorized;
    default:
      return LoginQrCheckOutcome.keepPolling;
  }
}

/// Whether the next QR poll is still inside the budget
/// (Qt/src/MusicAccount.cpp:626).
bool loginQrPollTimedOut(int count) => count >= loginQrPollTimeoutCount;

/// The QQ-only cancel barrier in front of the next QR generation.
///
/// cancelLogin always bumps m_loginGeneration and clears the key, but it only
/// issues /login/qr/cancel when the provider is qq *and* there was a previous
/// key; the completion barrier the next generation must wait on only exists in
/// that case (Qt/src/MusicAccount.cpp:352-379).
final class LoginCancelBarrier {
  const LoginCancelBarrier({
    required this.provider,
    required this.previousQrKey,
  });

  final String provider;
  final String previousQrKey;

  /// Path of the barrier request (Qt/src/MusicAccount.cpp:371).
  static const String requestPath = '/login/qr/cancel';

  /// True when the next generation must wait for a real cancel result.
  bool get required =>
      provider == loginProviderQq && previousQrKey.isNotEmpty;

  @override
  String toString() => 'LoginCancelBarrier(' +
      provider +
      ', required=' +
      required.toString() +
      ', key=' +
      previousQrKey +
      ')';
}

// ---------------------------------------------------------------------------
// Panel snapshot
// ---------------------------------------------------------------------------

/// The slice of MusicLibrary plus host state that NativeHud::loginPanel and the
/// login modal actually read.
///
/// Field provenance: provider / loginMethod / loginStatus / qr / kugouEdition /
/// accountLoading come from MusicLibrary (Qt/src/MusicLibrary.h:162,175 and
/// Qt/src/MusicAccount.cpp:279), loginPhase from MusicLibrary::loginPhase, and
/// the two deadlines from m_cooldowns[provider].deadline and m_smsRetryAtMs
/// (Qt/src/MusicAccount.cpp:300,382).
final class LoginPanelSnapshot {
  const LoginPanelSnapshot({
    required this.provider,
    this.loginMethod = loginMethodQr,
    this.loginPhase = LoginPhase.idle,
    this.loginStatus = '',
    this.qr = '',
    this.kugouEdition = loginKugouEditionStandard,
    this.cooldownDeadlineMs = 0,
    this.smsRetryAtMs = 0,
    this.loginBusy = false,
  });

  final String provider;

  /// MusicLibrary::loginMethod; the modal resets it to qr on open
  /// (Qt/src/NativeHudMusic.cpp:285).
  final String loginMethod;

  final LoginPhase loginPhase;

  /// MusicLibrary::loginStatus, rendered through the limited(...) line.
  final String loginStatus;

  /// Raster key of the current QR image. Empty means "no QR": the panel never
  /// draws an empty key (Qt/src/NativeHud.cpp:131) and the account layer clears
  /// it on code 800 (Qt/src/MusicAccount.cpp:644) and after a completed QR
  /// login (:513).
  final String qr;

  final String kugouEdition;

  /// m_cooldowns[provider].deadline, epoch milliseconds; 0 means "no cooldown
  /// recorded", which [LoginPanelSnapshot.loginRetrySeconds] already reads as
  /// zero.
  final int cooldownDeadlineMs;

  /// m_smsRetryAtMs, epoch milliseconds (Qt/src/MusicAccount.cpp:419).
  final int smsRetryAtMs;

  /// MusicLibrary::accountLoading, exposed to QML as loginBusy
  /// (Qt/src/NativeHud.cpp:196).
  final bool loginBusy;

  /// Derived, exactly like MusicLibrary::providerName(), never stored.
  String get providerName =>
      loginProviderName(provider, kugouEdition: kugouEdition);

  /// The method pills this snapshot's provider offers.
  List<LoginMethodOption> get methods =>
      loginMethodOptions(provider: provider, providerName: providerName);

  /// loginRetrySeconds() (Qt/src/MusicAccount.cpp:299-302).
  int loginRetrySeconds(int nowMs) =>
      loginCeilSeconds(cooldownDeadlineMs - nowMs);

  /// smsRetrySeconds() (Qt/src/MusicAccount.cpp:381-384).
  int smsRetrySeconds(int nowMs) => loginCeilSeconds(smsRetryAtMs - nowMs);

  /// canRegenerateLogin(): no cooldown left and not mid-flight
  /// (Qt/src/MusicAccount.cpp:304-306).
  bool canRegenerateLogin(int nowMs) =>
      loginRetrySeconds(nowMs) == 0 &&
      loginPhase != LoginPhase.preparing &&
      loginPhase != LoginPhase.confirming;

  /// True when the panel is on the QR arm rather than the phone arm
  /// (Qt/src/NativeHudLibrary.cpp:297).
  bool get qrBranch =>
      loginMethod == loginMethodQr || loginMethod == loginMethodWechat;

  @override
  String toString() => 'LoginPanelSnapshot(' +
      provider +
      ', ' +
      loginMethod +
      ', ' +
      loginPhase.wire +
      ', qr=' +
      qr +
      ')';
}

// ---------------------------------------------------------------------------
// Verbatim copy
// ---------------------------------------------------------------------------

/// Qt/src/NativeHudLibrary.cpp:308.
const String loginRegenerateLabel = '重新生成二维码';

/// Qt/src/NativeHudLibrary.cpp:308.
const String loginRegenerateAction = 'music:qr';

/// Qt/src/NativeHudLibrary.cpp:312 - shown while the phase is preparing or
/// confirming and no cooldown is left.
const String loginProcessingLabel = '正在处理扫码登录…';

/// Qt/src/NativeHudLibrary.cpp:312: 请等待 N 秒后重新生成.
String loginCountdownLabel(int seconds) => '请等待 ' + seconds.toString() + ' 秒后重新生成';

/// Qt/src/NativeHudLibrary.cpp:316.
const String loginPhoneNumberLabel = '手机号码（中国大陆）';

/// Qt/src/NativeHudLibrary.cpp:317.
const String loginSmsCodeLabel = '短信验证码';

/// Qt/src/NativeHudLibrary.cpp:318.
const String loginPhoneSubmitHint = '按 ENTER 登录';

/// Qt/src/NativeHudLibrary.cpp:321.
const String loginSkipLabel = '本轮跳过账号验证';

/// Qt/src/NativeHudLibrary.cpp:321 - the skip control closes the modal.
const String loginSkipAction = 'close-modal';

/// Qt/src/NativeHudLibrary.cpp:322.
const String loginFooterCredentialNotice = '凭据仅保存至本机钥匙串，不读取官方 App 的登录信息。';

/// Qt/src/NativeHudLibrary.cpp:300-302, wrapped at (width - 106) with size 13
/// and painted at y + 520 + index * 18.
const String loginQqDeviceHint =
    'QQ 音乐账号只允许本人 7 天内在最多 5 台设备上登录，如登录失败，请在设备管理中删除无用设备。';

/// Qt/src/MusicAccount.cpp:544.
const String loginPreparingStatus = '准备二维码…';

/// Qt/src/MusicAccount.cpp:655.
const String loginConfirmingStatus = '已扫描，请在手机上确认';

/// The 800 text for qq (Qt/src/MusicAccount.cpp:56).
const String loginQqQrInvalidMessage = '二维码会话已失效或登录失败，请重新生成';

/// The 800 text for every non-qq provider (Qt/src/MusicAccount.cpp:649).
const String loginQrExpiredMessage = '二维码已过期，请重新生成';

/// The scanner named in the waiting status (Qt/src/MusicAccount.cpp:584-587):
/// qq names the channel, everybody else names the provider.
String loginScannerName({
  required String provider,
  required String loginMethod,
  required String providerName,
}) {
  if (provider != loginProviderQq) {
    return providerName;
  }
  return loginMethod == loginMethodWechat ? '微信' : '手机 QQ';
}

/// 请用<scanner>扫描并确认登录 (Qt/src/MusicAccount.cpp:589).
String loginWaitingStatus({
  required String provider,
  required String loginMethod,
  required String providerName,
}) =>
    '请用' +
    loginScannerName(
      provider: provider,
      loginMethod: loginMethod,
      providerName: providerName,
    ) +
    '扫描并确认登录';

/// 已登录：<nickname> (Qt/src/MusicAccount.cpp:509).
String loginCompleteStatus(String nickname) => '已登录：' + nickname;

/// The response to code 800 on the QR poll: qq routes through
/// reportLoginFailure and therefore the device-limit aware text table, every
/// other provider uses the plain expiry text
/// (Qt/src/MusicAccount.cpp:643-651).
String loginQrInvalidMessage(String provider) =>
    provider == loginProviderQq ? loginQqQrInvalidMessage : loginQrExpiredMessage;

/// Modal title, drawn by the modal host rather than by [emitLoginPanel]
/// (Qt/src/NativeHudModal.cpp:41-49,201). Exported so the host does not have to
/// restate the literals.
String loginModalTitle(
  String provider, {
  String kugouEdition = loginKugouEditionStandard,
}) {
  if (provider == loginProviderQq) {
    return 'QQ MUSIC LOGIN';
  }
  if (provider == loginProviderKugou) {
    return kugouEdition == loginKugouEditionLite
        ? 'KUGOU CONCEPT LOGIN'
        : 'KUGOU LOGIN';
  }
  return 'NETEASE LOGIN';
}

/// Modal subtitle, drawn by the modal host
/// (Qt/src/NativeHudModal.cpp:72-75,202).
String loginModalSubtitle(String provider) => provider == loginProviderKugou
    ? '使用对应版本酷狗 App 扫码；搜索与个人音乐需要登录'
    : '可选登录，公开搜索不需要账号';

// ---------------------------------------------------------------------------
// Phone form contract
// ---------------------------------------------------------------------------

/// The phone arm's input contract, taken from Qt/qml/Overlay.qml:354-483.
///
/// The form widgets themselves belong to the text-input overlay; this class
/// carries only the constants and predicates the overlay must honour so the
/// login panel and the overlay cannot drift apart.
abstract final class LoginPhoneForm {
  /// maximumLength: 11 (Qt/qml/Overlay.qml:395).
  static const int phoneMaxLength = 11;

  /// maximumLength: 8 (Qt/qml/Overlay.qml:455).
  static const int captchaMaxLength = 8;

  /// Accessible.name of the account field (Qt/qml/Overlay.qml:398).
  static const String phoneAccessibleName = '手机号码';

  /// Accessible.name of the code field (Qt/qml/Overlay.qml:458).
  static const String captchaAccessibleName = '短信验证码';

  /// Accessible.name of the send button (Qt/qml/Overlay.qml:424).
  static const String sendAccessibleName = '发送短信验证码';

  /// Accessible.name of the submit button (Qt/qml/Overlay.qml:477).
  static const String submitAccessibleName = '提交表单';

  /// "发送验证码" (Qt/qml/Overlay.qml:419).
  static const String sendLabel = '发送验证码';

  /// "登录 →" (Qt/qml/Overlay.qml:472).
  static const String submitLabel = '登录 →';

  /// Both text fields close the modal on Escape (Qt/qml/Overlay.qml:406,460).
  static const String escapeAction = 'close-modal';

  /// "<n> 秒后重发" (Qt/qml/Overlay.qml:419).
  static String sendCountdownLabel(int seconds) =>
      seconds.toString() + ' 秒后重发';

  /// enabled: !loginBusy && smsRetrySeconds === 0 && text.length === 11
  /// (Qt/qml/Overlay.qml:414). The length test is the *raw* field length, not
  /// the phone regex, so a stale 11-character non-phone value still enables the
  /// button and is rejected by the account layer instead
  /// (Qt/src/MusicAccount.cpp:407-410).
  static bool sendEnabled({
    required bool loginBusy,
    required int smsRetrySeconds,
    required int phoneLength,
  }) =>
      !loginBusy && smsRetrySeconds == 0 && phoneLength == 11;

  /// enabled: modal !== "login" || !loginBusy (Qt/qml/Overlay.qml:465).
  static bool submitEnabled({required bool loginBusy}) => !loginBusy;

  /// formFields.submit() refuses while loginBusy is set
  /// (Qt/qml/Overlay.qml:371-372).
  static bool canSubmit({required bool loginBusy}) => !loginBusy;

  /// The account-layer phone gate (Qt/src/MusicAccount.cpp:407,438).
  static bool validPhone(String phone) =>
      loginMainlandPhonePattern.hasMatch(phone.trim());

  /// The account-layer captcha gate (Qt/src/MusicAccount.cpp:439).
  static bool validCaptcha(String captcha) =>
      loginSmsCaptchaPattern.hasMatch(captcha.trim());
}

// ---------------------------------------------------------------------------
// Glyph port
// ---------------------------------------------------------------------------

/// The one glyph operation the panel itself needs: line wrapping for the qq
/// device-limit paragraph (Qt/src/NativeHudLibrary.cpp:300-302 calls
/// m_glyphs->wrap(value, width - 106, 13)).
///
/// Advance widths, the fit/ellipsis pass behind limited(...) and the six
/// geometry fields all live in the sink or in the text layer, never here, so
/// this port stays minimal and cannot smuggle in a fabricated font metric.
abstract interface class LoginPanelGlyphs {
  /// Breaks [value] into lines that fit [width] at [size]. Must be the same
  /// wrapping the HUD text layer uses; an implementation that cannot wrap must
  /// return the input unchanged rather than guess.
  List<String> wrap(String value, double width, double size);
}

// ---------------------------------------------------------------------------
// Sink port
// ---------------------------------------------------------------------------

/// One hit target, in delivery order.
///
/// The six fields are NativeHud::hit's, in its own insertion order
/// (Qt/src/NativeHud.cpp:102-108): x, y, width, height, action, label. label
/// falls back to action only when the producer passed a null QString, so
/// [LoginPanelHit.label] is nullable here and [LoginPanelHit.announcedLabel]
/// performs that fallback.
final class LoginPanelHit {
  const LoginPanelHit({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.action,
    this.label,
  });

  final double x;
  final double y;
  final double width;
  final double height;
  final String action;
  final String? label;

  /// The string the overlay announces.
  String get announcedLabel => label ?? action;

  /// Six keys, in wire order, and no fixed key: only the player bar emits fixed
  /// (Qt/src/PlayerBar.cpp:46-53), and the login panel is not a player-bar
  /// producer.
  Map<String, Object?> toJson() => <String, Object?>{
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'action': action,
        'label': announcedLabel,
      };

  @override
  bool operator ==(Object other) =>
      other is LoginPanelHit &&
      other.x == x &&
      other.y == y &&
      other.width == width &&
      other.height == height &&
      other.action == action &&
      other.label == label;

  @override
  int get hashCode => Object.hash(x, y, width, height, action, label);

  @override
  String toString() => 'LoginPanelHit(' +
      action +
      ' ' +
      x.toString() +
      ',' +
      y.toString() +
      ' ' +
      width.toString() +
      'x' +
      height.toString() +
      ' label=' +
      announcedLabel +
      ')';
}

/// The drawing surface the panel writes into.
///
/// Each method is the contract of the matching NativeHud helper, because that
/// is what NativeHud::loginPanel itself calls:
///
/// - [text] == NativeHud::text (Qt/src/NativeHud.cpp:40-43).
/// - [limited] == NativeHud::limited, i.e. fit(value, size, width) then
///   text(...) (Qt/src/NativeHud.cpp:77-79). The sink owns the fit pass.
/// - [image] == NativeHud::image, which skips an empty key
///   (Qt/src/NativeHud.cpp:130-134).
/// - [button] == NativeHud::button, i.e. append the hit first, then paint
///   (Qt/src/NativeHud.cpp:110-120). [modalControls] mirrors the
///   m_modalControls flag: the login modal is always drawn with it set
///   (Qt/src/NativeHudModal.cpp:174 before the dispatch, :255 after), so it
///   defaults to true and the sink applies the same inset and translucent fill.
///
/// The sink must append hit targets in call order and never sort, merge or
/// deduplicate them.
abstract interface class LoginPanelSink {
  void text(
    String value,
    double x,
    double y,
    double size, {
    String weight = '',
    double tracking = 0,
  });

  void limited(
    String value,
    double x,
    double y,
    double size,
    double width, {
    String weight = '',
  });

  void image(String key, double x, double y, double width, double height);

  void button(
    String label,
    double x,
    double y,
    double width,
    double height,
    String action,
    double size, {
    String weight = '',
    bool modalControls = true,
  });
}

// ---------------------------------------------------------------------------
// Layout
// ---------------------------------------------------------------------------

/// Portrait content inset. No Qt portrait pixel evidence: the Qt panel anchors
/// everything at x + 53 because the modal is at most 1260 wide
/// (Qt/src/NativeHud.cpp:153); a phone-width modal needs a tighter inset.
const double loginPortraitInset = 24;

/// Portrait pill height. Landscape is 35 (Qt/src/NativeHudLibrary.cpp:284).
const double loginPortraitPillHeight = 44;

/// Portrait gap between stacked pills. Landscape never stacks.
const double loginPortraitRowGap = 12;

/// Portrait height of the regenerate control, raised for touch.
const double loginPortraitActionHeight = 48;

/// Portrait height of the skip control, raised for touch.
const double loginPortraitSkipHeight = 52;

/// Resolved geometry for one panel draw.
///
/// Landscape values are the literal Qt numbers. Portrait values come from a
/// top-down flow and are additions, not ports.
final class LoginPanelLayout {
  const LoginPanelLayout({
    required this.portrait,
    required this.x,
    required this.y,
    required this.width,
    required this.contentX,
    required this.contentWidth,
    required this.methodRowY,
    required this.methodHeight,
    required this.methodPillWidth,
    required this.methodPillStep,
    required this.editionPillWidth,
    required this.editionPillStep,
    required this.editionStacked,
    required this.qrX,
    required this.qrY,
    required this.qrSize,
    required this.hintX,
    required this.hintY,
    required this.hintWidth,
    required this.hintLineHeight,
    required this.regenerateX,
    required this.regenerateY,
    required this.regenerateWidth,
    required this.regenerateHeight,
    required this.countdownX,
    required this.countdownY,
    required this.statusX,
    required this.statusY,
    required this.statusWidth,
    required this.skipX,
    required this.skipY,
    required this.skipWidth,
    required this.skipHeight,
    required this.footerX,
    required this.footerY,
    required this.phoneLabelY,
  });

  final bool portrait;
  final double x;
  final double y;
  final double width;

  /// Left edge of the content column: x + 53 in landscape
  /// (Qt/src/NativeHudLibrary.cpp:272,283).
  final double contentX;

  /// Width of the content column: width - 106 in landscape
  /// (Qt/src/NativeHudLibrary.cpp:302,320).
  final double contentWidth;

  final double methodRowY;
  final double methodHeight;
  final double methodPillWidth;
  final double methodPillStep;

  final double editionPillWidth;
  final double editionPillStep;

  /// True when edition pills are stacked vertically (portrait only).
  final bool editionStacked;

  final double qrX;
  final double qrY;
  final double qrSize;

  final double hintX;
  final double hintY;
  final double hintWidth;
  final double hintLineHeight;

  final double regenerateX;
  final double regenerateY;
  final double regenerateWidth;
  final double regenerateHeight;

  final double countdownX;
  final double countdownY;

  final double statusX;
  final double statusY;
  final double statusWidth;

  final double skipX;
  final double skipY;
  final double skipWidth;
  final double skipHeight;

  final double footerX;
  final double footerY;

  /// Three baselines for the phone arm labels, in Qt order: phone number, code,
  /// submit hint.
  final List<double> phoneLabelY;

  double methodButtonX(int index) => contentX + index * methodPillStep;

  double editionButtonX(int index) =>
      editionStacked ? contentX : contentX + index * editionPillStep;

  double editionButtonY(int index) => editionStacked
      ? methodRowY + index * (methodHeight + loginPortraitRowGap)
      : methodRowY;
}

/// Computes the layout for one draw.
///
/// [methodCount] is the number of method pills, [kugou] whether the edition
/// block replaces them, [qrBranch] whether the QR arm renders and
/// [hintLineCount] the wrapped qq paragraph height. Only the last two affect
/// portrait flow; landscape ignores all four because every Qt y is a literal.
LoginPanelLayout loginPanelLayout({
  required double x,
  required double y,
  required double width,
  bool portrait = false,
  int methodCount = 0,
  bool kugou = false,
  bool qrBranch = true,
  int hintLineCount = 0,
}) {
  if (!portrait) {
    // Literal Qt geometry, Qt/src/NativeHudLibrary.cpp:270-322.
    return LoginPanelLayout(
      portrait: false,
      x: x,
      y: y,
      width: width,
      contentX: x + 53,
      contentWidth: width - 106,
      // x + 53 + index * 145, y + 207, 140x35 (NativeHudLibrary.cpp:294).
      methodRowY: y + 207,
      methodHeight: 35,
      methodPillWidth: 140,
      methodPillStep: 145,
      // x + 53 + index * 190, y + 207, 180x35 (NativeHudLibrary.cpp:283).
      editionPillWidth: 180,
      editionPillStep: 190,
      editionStacked: false,
      // x + width / 2 - 120, y + 260, 240x240 (NativeHudLibrary.cpp:298).
      qrX: x + width / 2 - 120,
      qrY: y + 260,
      qrSize: 240,
      // x + 53, y + 520 + index * 18 (NativeHudLibrary.cpp:304).
      hintX: x + 53,
      hintY: y + 520,
      hintWidth: width - 106,
      hintLineHeight: 18,
      // x + 53, y + 626, 260x40 (NativeHudLibrary.cpp:308).
      regenerateX: x + 53,
      regenerateY: y + 626,
      regenerateWidth: 260,
      regenerateHeight: 40,
      // x + 53, y + 636 (NativeHudLibrary.cpp:313).
      countdownX: x + 53,
      countdownY: y + 636,
      // x + 53, y + 600, width - 106 (NativeHudLibrary.cpp:320).
      statusX: x + 53,
      statusY: y + 600,
      statusWidth: width - 106,
      // x + 53, y + 709, 350x45 (NativeHudLibrary.cpp:321).
      skipX: x + 53,
      skipY: y + 709,
      skipWidth: 350,
      skipHeight: 45,
      // x + 53, y + 785 (NativeHudLibrary.cpp:322).
      footerX: x + 53,
      footerY: y + 785,
      // y + 278, y + 391, y + 532 (NativeHudLibrary.cpp:316-318).
      phoneLabelY: <double>[y + 278, y + 391, y + 532],
    );
  }

  // ---- Portrait: new responsive surface, no Qt pixel evidence. ------------
  final contentX = x + loginPortraitInset;
  final contentWidth = width - loginPortraitInset * 2;

  // Method pills share one row, like Qt's index * 145 row; editions stack
  // because two 180-wide pills do not fit a phone-width modal.
  final pillWidth = methodCount > 1
      ? (contentWidth - loginPortraitRowGap * (methodCount - 1)) / methodCount
      : contentWidth;
  final pillStep = methodCount > 1 ? pillWidth + loginPortraitRowGap : 0.0;

  final methodRowY = y + 186;
  final rowCount = kugou
      ? loginKugouEditions.length
      : (methodCount > 0 ? 1 : 0);
  final rowsBottom = rowCount == 0
      ? methodRowY
      : methodRowY +
          rowCount * loginPortraitPillHeight +
          (rowCount - 1) * loginPortraitRowGap;

  final qrSize = contentWidth < 240 ? contentWidth : 240;
  final qrX = x + (width - qrSize) / 2;
  final qrY = rowsBottom + 24;

  // The qq paragraph keeps Qt's width - 106 semantics, expressed against the
  // portrait content column instead of the landscape modal.
  final hintX = contentX;
  final hintY = qrY + qrSize + 24;
  const hintLineHeight = 18.0;

  final regenerateY = hintY + hintLineCount * hintLineHeight + 20;
  final phoneLabelY = <double>[
    rowsBottom + 60,
    rowsBottom + 173,
    rowsBottom + 314,
  ];

  final contentBottom = qrBranch
      ? regenerateY + loginPortraitActionHeight
      : phoneLabelY[2] + 40;

  // Qt's own offsets from the method row: status 600-207, skip 709-600, footer
  // 785-709 (NativeHudLibrary.cpp:320-322). Reused here, never asserted as
  // portrait pixels.
  final statusY = rowsBottom + 358 > contentBottom + 34
      ? rowsBottom + 358
      : contentBottom + 34;
  final skipY = statusY + 109;

  return LoginPanelLayout(
    portrait: true,
    x: x,
    y: y,
    width: width,
    contentX: contentX,
    contentWidth: contentWidth,
    methodRowY: methodRowY,
    methodHeight: loginPortraitPillHeight,
    methodPillWidth: pillWidth,
    methodPillStep: pillStep,
    editionPillWidth: contentWidth,
    editionPillStep: 0,
    editionStacked: true,
    qrX: qrX,
    qrY: qrY,
    qrSize: qrSize,
    hintX: hintX,
    hintY: hintY,
    hintWidth: contentWidth,
    hintLineHeight: hintLineHeight,
    regenerateX: contentX,
    regenerateY: regenerateY,
    regenerateWidth: contentWidth,
    regenerateHeight: loginPortraitActionHeight,
    countdownX: contentX,
    countdownY: regenerateY + 10,
    statusX: contentX,
    statusY: statusY,
    statusWidth: contentWidth,
    skipX: contentX,
    skipY: skipY,
    skipWidth: contentWidth,
    skipHeight: loginPortraitSkipHeight,
    footerX: contentX,
    footerY: skipY + 76,
    phoneLabelY: phoneLabelY,
  );
}

// ---------------------------------------------------------------------------
// The panel itself
// ---------------------------------------------------------------------------

/// Port of NativeHud::loginPanel (Qt/src/NativeHudLibrary.cpp:270-323).
///
/// Emission order is Qt's and is semantically load-bearing, because the hit
/// table is append-only and walked in order by the overlay:
///
/// 1. kugou edition pills (only for kugou), then the method pills;
/// 2. on the QR arm - the QR image, the qq paragraph, then either the
///    regenerate button or the countdown/processing line;
///    on the phone arm - the three labels;
/// 3. the limited status line;
/// 4. the skip button (close-modal);
/// 5. the credential footer.
///
/// [nowMs] is the injected wall clock (see [loginCeilSeconds]); [glyphs] is the
/// wrapping port for the qq paragraph; [portrait] selects the new responsive
/// layout. Nothing here schedules a timer, and nothing here folds an unknown
/// phase into a known one.
void emitLoginPanel(
  LoginPanelSink sink,
  LoginPanelSnapshot snapshot, {
  required double x,
  required double y,
  required double width,
  required int nowMs,
  required LoginPanelGlyphs glyphs,
  bool portrait = false,
}) {
  final provider = snapshot.provider;
  final methods = snapshot.methods;
  final qrBranch = snapshot.qrBranch;
  final kugou = provider == loginProviderKugou;

  // Wrap once so the portrait flow can place the paragraph; landscape ignores
  // the count because its y values are literals.
  final hintLines = qrBranch && provider == loginProviderQq
      ? glyphs.wrap(
          loginQqDeviceHint,
          portrait ? width - loginPortraitInset * 2 : width - 106,
          13,
        )
      : const <String>[];

  final layout = loginPanelLayout(
    x: x,
    y: y,
    width: width,
    portrait: portrait,
    methodCount: methods.length,
    kugou: kugou,
    qrBranch: qrBranch,
    hintLineCount: hintLines.length,
  );

  if (kugou) {
    for (var index = 0; index < loginKugouEditions.length; index++) {
      final edition = loginKugouEditions[index];
      final selected = snapshot.kugouEdition == edition;
      sink.button(
        (selected ? loginKugouEditionSelectedPrefix : '') +
            loginKugouEditionLabel(edition),
        layout.editionButtonX(index),
        layout.editionButtonY(index),
        layout.editionPillWidth,
        layout.methodHeight,
        'music:kugou-edition:' + edition,
        13,
      );
    }
  }

  for (var index = 0; index < methods.length; index++) {
    final option = methods[index];
    sink.button(
      option.label,
      layout.methodButtonX(index),
      layout.methodRowY,
      layout.methodPillWidth,
      layout.methodHeight,
      'music:login-method:' + option.id,
      13,
    );
  }

  if (qrBranch) {
    // NativeHud::image skips an empty key (NativeHud.cpp:131); music.qr is
    // empty before the first generation, after code 800 and after completion.
    if (snapshot.qr.isNotEmpty) {
      sink.image(
        snapshot.qr,
        layout.qrX,
        layout.qrY,
        layout.qrSize,
        layout.qrSize,
      );
    }
    for (var index = 0; index < hintLines.length; index++) {
      sink.text(
        hintLines[index],
        layout.hintX,
        layout.hintY + index * layout.hintLineHeight,
        13,
      );
    }
    switch (loginRegenerateState(snapshot, nowMs)) {
      case LoginRegenerateState.regenerateButton:
        sink.button(
          loginRegenerateLabel,
          layout.regenerateX,
          layout.regenerateY,
          layout.regenerateWidth,
          layout.regenerateHeight,
          loginRegenerateAction,
          15,
        );
      case LoginRegenerateState.waitCountdown:
        sink.text(
          loginCountdownLabel(snapshot.loginRetrySeconds(nowMs)),
          layout.countdownX,
          layout.countdownY,
          15,
        );
      case LoginRegenerateState.processing:
        sink.text(
          loginProcessingLabel,
          layout.countdownX,
          layout.countdownY,
          15,
        );
    }
  } else {
    sink.text(loginPhoneNumberLabel, layout.contentX, layout.phoneLabelY[0], 14);
    sink.text(loginSmsCodeLabel, layout.contentX, layout.phoneLabelY[1], 14);
    sink.text(loginPhoneSubmitHint, layout.contentX, layout.phoneLabelY[2], 12);
  }

  sink.limited(
    snapshot.loginStatus,
    layout.statusX,
    layout.statusY,
    15,
    layout.statusWidth,
  );
  sink.button(
    loginSkipLabel,
    layout.skipX,
    layout.skipY,
    layout.skipWidth,
    layout.skipHeight,
    loginSkipAction,
    16,
  );
  sink.text(loginFooterCredentialNotice, layout.footerX, layout.footerY, 11);
}
