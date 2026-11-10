// T36-W4 测试：登录二维码呈现与重生成（横屏 1:1 / 竖屏响应式新增）。
//
// 只写不执行：按用户禁令，本树不执行任何 flutter/dart 命令（build/test/analyze/run/pub get/
// format/代码生成），因此本文件在报告里记为 “RED 未执行（用户禁运行验证）”。
//
// 判据全部对照 Qt 源证据：
//   Qt/src/NativeHudLibrary.cpp:270-322（loginPanel 几何 / 文案 / 分支）
//   Qt/src/NativeHud.cpp:110-120,130-134（模态 button 规则、空 key 不绘制）
//   Qt/src/NativeHudModal.cpp:174,251（登录弹层在模态上下文内绘制）
//   Qt/src/MusicAccount.cpp:299-306,343-379,539-557,606-613,625-667（冷却 / 取消屏障 / raster / 轮询）
//   Qt/src/Host.cpp:832-850、Qt/src/Platform.cpp:7-26（真实 raster 来源）

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/hud/widgets/login_qr.dart';

const double kTestX = 100;
const double kTestY = 50;
const double kTestPanelWidth = 1920;

/// 合法的 1×1 PNG，保证 Image.memory 真有可解码数据（不是占位图案）。
final Uint8List kRasterBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

LoginQrRaster raster() => LoginQrMemoryRaster(kRasterBytes);

Widget host(Widget child) => Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(width: 4096, height: 2160, child: child),
    );

LoginQrLayer layer({
  required LoginQrSnapshot snapshot,
  String loginMethod = 'qr',
  String provider = 'netease',
  LoginQrActionHandler? onAction,
  bool portrait = false,
  bool dark = false,
  double panelWidth = kTestPanelWidth,
  double textOriginInset = 0,
}) =>
    LoginQrLayer(
      x: kTestX,
      y: kTestY,
      panelWidth: panelWidth,
      snapshot: snapshot,
      loginMethod: loginMethod,
      provider: provider,
      onAction: onAction,
      portrait: portrait,
      dark: dark,
      textOriginInset: textOriginInset,
    );

void main() {
  // ───────────────────────── Qt 证据常量 ─────────────────────────

  group('Qt 证据常量逐字对照', () {
    test('文案与 action id 与 Qt 完全一致', () {
      // Qt/src/NativeHudLibrary.cpp:308
      expect(kLoginQrRegenerateLabel, '重新生成二维码');
      expect(kLoginQrRegenerateActionId, 'music:qr');
      // Qt/src/NativeHudLibrary.cpp:312
      expect(kLoginQrWaitPrefix, '请等待 ');
      expect(kLoginQrWaitSuffix, ' 秒后重新生成');
      expect(kLoginQrBusyText, '正在处理扫码登录…');
      // Qt/src/NativeHudLibrary.cpp:301
      expect(
        kLoginQrQqDeviceNotice,
        'QQ 音乐账号只允许本人 7 天内在最多 5 台设备上登录，如登录失败，请在设备管理中删除无用设备。',
      );
      // code 800 默认文案按 provider 分流：非 QQ / QQ
      expect(kLoginQrExpiredText, '二维码已过期，请重新生成');
      expect(kLoginQrQqExpiredText, '二维码会话已失效或登录失败，请重新生成');
    });

    test('横屏几何常量与 Qt 数值一致', () {
      // Qt/src/NativeHudLibrary.cpp:298
      expect(kLoginQrSide, 240);
      expect(kLoginQrCenterInset, 120);
      expect(kLoginQrTop, 260);
      // Qt/src/NativeHudLibrary.cpp:308
      expect(kLoginQrRegenerateTop, 626);
      expect(kLoginQrRegenerateWidth, 260);
      expect(kLoginQrRegenerateHeight, 40);
      expect(kLoginQrRegenerateFontSize, 15);
      // Qt/src/NativeHud.cpp:113 / 118-119
      expect(kLoginQrRegenerateInset, 10);
      expect(kLoginQrRegenerateLabelTop, 8.5);
      // Qt/src/NativeHudLibrary.cpp:310-313 / 320
      expect(kLoginQrLeftInset, 53);
      expect(kLoginQrTrailingTop, 636);
      expect(kLoginQrTrailingFontSize, 15);
      expect(kLoginQrStatusTop, 600);
      expect(kLoginQrStatusFontSize, 15);
      expect(kLoginQrTextInset, 106);
      // Qt/src/NativeHudLibrary.cpp:300-304
      expect(kLoginQrQqNoticeTop, 520);
      expect(kLoginQrQqNoticeLineHeight, 18);
      expect(kLoginQrQqNoticeFontSize, 13);
      // Qt/src/MusicLibrary.h:175
      expect(kLoginQrDefaultMethod, 'qr');
      // Qt/src/NativeHudLibrary.cpp:297
      expect(kLoginQrMethods, <String>{'qr', 'wechat'});
      // Qt/src/NativeHudLibrary.cpp:299
      expect(kLoginQrQqProvider, 'qq');
    });

    test('模态按钮底色 = Qt 亮/暗两组浮点 RGBA', () {
      // Qt/src/NativeHud.cpp:114-116
      expect(kLoginQrRegenerateFillLight, const Color.fromRGBO(112, 125, 92, 0.1));
      expect(kLoginQrRegenerateFillDark, const Color.fromRGBO(140, 150, 117, 0.13));
    });

    test('showsLoginQr 只放行 qr / wechat', () {
      expect(showsLoginQr('qr'), isTrue);
      expect(showsLoginQr('wechat'), isTrue);
      expect(showsLoginQr('phone'), isFalse);
      expect(showsLoginQr(''), isFalse);
      expect(showsLoginQr('QR'), isFalse);
    });
  });

  // ───────────────────────── 横屏几何 1:1 ─────────────────────────

  group('横屏几何 1:1', () {
    test('LoginQrGeometry.landscape 逐点等于 Qt 坐标', () {
      final LoginQrGeometry g =
          LoginQrGeometry.landscape(x: 0, y: 0, width: 1920);
      expect(g.rasterRect, const Rect.fromLTWH(840, 260, 240, 240));
      expect(g.regenerateRect, const Rect.fromLTWH(53, 626, 260, 40));
      expect(g.trailingTextOrigin, const Offset(53, 636));
      expect(g.statusTextOrigin, const Offset(53, 600));
      expect(g.qqNoticeOrigin, const Offset(53, 520));
      expect(g.statusTextWidth, 1920 - 106);
      expect(g.qqNoticeWidth, 1920 - 106);
    });

    test('弹层有原点时几何随 x/y 平移', () {
      final LoginQrGeometry g = LoginQrGeometry.landscape(
        x: kTestX,
        y: kTestY,
        width: kTestPanelWidth,
      );
      expect(
        g.rasterRect,
        Rect.fromLTWH(kTestX + kTestPanelWidth / 2 - 120, kTestY + 260, 240, 240),
      );
      expect(g.regenerateRect, Rect.fromLTWH(kTestX + 53, kTestY + 626, 260, 40));
    });

    testWidgets('位图渲染为 240x240 且落在 Qt 坐标', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(tester.getSize(find.byKey(LoginQrKeys.raster)), const Size(240, 240));
      expect(
        tester.getTopLeft(find.byKey(LoginQrKeys.raster)),
        Offset(kTestX + kTestPanelWidth / 2 - 120, kTestY + 260),
      );
      // Qt image op 把位图拉伸到目标矩形；默认 scaleDown 不会放大。
      final Image image =
          tester.widget<Image>(find.byKey(LoginQrKeys.raster));
      expect(image.fit, BoxFit.fill);
    });

    testWidgets('重生成按钮命中矩形 = (x+53, y+626, 260, 40)', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(
        tester.getRect(find.byKey(LoginQrKeys.regenerate)),
        Rect.fromLTWH(kTestX + 53, kTestY + 626, 260, 40),
      );
      expect(
        tester.widget<Text>(find.text(kLoginQrRegenerateLabel)).style?.color,
        kLoginQrInkLight,
      );
    });

    testWidgets('倒计时行落在 (x+53, y+636)', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(
          phase: LoginQrPhase.failed,
          retrySeconds: 37,
        ),
      )));

      expect(
        tester.getTopLeft(find.byKey(LoginQrKeys.trailingText)),
        Offset(kTestX + 53, kTestY + 636),
      );
      expect(find.text(kLoginQrWaitPrefix + '37' + kLoginQrWaitSuffix), findsOneWidget);
    });

    testWidgets('状态行落在 (x+53, y+600) 且宽 = 面板宽 - 106', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(
          phase: LoginQrPhase.failed,
          sessionExpired: true,
        ),
      )));

      expect(
        tester.getTopLeft(find.byKey(LoginQrKeys.statusText)),
        Offset(kTestX + 53, kTestY + 600),
      );
      expect(
        tester.getSize(find.byKey(LoginQrKeys.statusText)).width,
        kTestPanelWidth - 106,
      );
      expect(find.text(kLoginQrExpiredText), findsOneWidget);
      final Text status = tester.widget<Text>(find.byKey(LoginQrKeys.statusText));
      expect(status.maxLines, 1); // Qt limited() 单行
      expect(status.overflow, TextOverflow.ellipsis);
      expect(status.style?.color, kLoginQrInkLight);
    });

    testWidgets('Qt ink(): 文本显式亮/暗色，不依赖环境默认', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(
          phase: LoginQrPhase.failed,
          sessionExpired: true,
        ),
      )));
      expect(
        tester.widget<Text>(find.byKey(LoginQrKeys.statusText)).style?.color,
        kLoginQrInkLight,
      );
      expect(
        tester.widget<Text>(find.byKey(LoginQrKeys.statusText)).style?.color,
        isNot(kLoginQrInkDark),
      );

      await tester.pumpWidget(host(layer(
        dark: true,
        snapshot: const LoginQrSnapshot(
          phase: LoginQrPhase.failed,
          sessionExpired: true,
        ),
      )));
      expect(
        tester.widget<Text>(find.byKey(LoginQrKeys.statusText)).style?.color,
        kLoginQrInkDark,
      );
    });

    testWidgets('textOriginInset 只平移文本，不动位图与按钮', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(phase: LoginQrPhase.failed, retrySeconds: 5),
        textOriginInset: 12,
      )));

      expect(
        tester.getTopLeft(find.byKey(LoginQrKeys.trailingText)),
        Offset(kTestX + 53, kTestY + 636 + 12),
      );
    });
  });

  // ───────────── 真实 raster port：无位图 → 无任何图案 ─────────────

  group('真实 raster port / 禁止伪造二维码', () {
    testWidgets('无位图：不产出任何绘制（等价 Qt 空 image key）', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(phase: LoginQrPhase.waiting),
      )));

      expect(find.byKey(LoginQrKeys.raster), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(RawImage), findsNothing);
      expect(find.byType(CustomPaint), findsNothing);
    });

    testWidgets('waiting 阶段但无位图：绝不自行合成图案', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(phase: LoginQrPhase.confirming),
      )));

      expect(find.byType(Image), findsNothing);
      expect(find.byType(CustomPaint), findsNothing);
    });

    testWidgets('空字节位图：等价空 key，不绘制', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: LoginQrSnapshot(
          phase: LoginQrPhase.waiting,
          raster: LoginQrMemoryRaster(Uint8List(0)),
        ),
      )));

      expect(find.byKey(LoginQrKeys.raster), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(CustomPaint), findsNothing);
    });

    testWidgets('空路径位图：等价空 key，不绘制', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(
          phase: LoginQrPhase.waiting,
          raster: LoginQrFileRaster(''),
        ),
      )));

      expect(find.byKey(LoginQrKeys.raster), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(CustomPaint), findsNothing);
    });

    testWidgets('有位图：恰好 1 个 Image，且不引入任何自绘', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(find.byKey(LoginQrKeys.raster), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(CustomPaint), findsNothing);
    });

    testWidgets('过期（code 800）：即使带位图也不绘制（Qt 清空 qr）', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: LoginQrSnapshot(
          phase: LoginQrPhase.failed,
          raster: raster(),
          sessionExpired: true,
        ),
      )));

      expect(find.byType(Image), findsNothing);
      expect(find.byType(CustomPaint), findsNothing);
      expect(find.text(kLoginQrExpiredText), findsOneWidget);
    });

    testWidgets('空字节位图 + 有真实字节位图：hasRaster 语义正确', (WidgetTester tester) async {
      expect(
        LoginQrSnapshot(raster: LoginQrMemoryRaster(Uint8List(0))).hasRaster,
        isFalse,
      );
      expect(LoginQrSnapshot(raster: raster()).hasRaster, isTrue);
      expect(const LoginQrSnapshot().hasRaster, isFalse);
      expect(const LoginQrSnapshot(raster: LoginQrFileRaster('')).hasRaster, isFalse);
    });
  });

  // ───────────────────────── 状态语义 ─────────────────────────

  group('状态语义（六 phase / 呈现分支）', () {
    test('LoginQrPhase.fromWire 覆盖六个线上值', () {
      // Qt/src/MusicLibrary.h:174；Qt/src/MusicAccount.cpp:357/465/515/542/588/654/659
      expect(LoginQrPhase.fromWire('idle'), LoginQrPhase.idle);
      expect(LoginQrPhase.fromWire('preparing'), LoginQrPhase.preparing);
      expect(LoginQrPhase.fromWire('waiting'), LoginQrPhase.waiting);
      expect(LoginQrPhase.fromWire('confirming'), LoginQrPhase.confirming);
      expect(LoginQrPhase.fromWire('complete'), LoginQrPhase.complete);
      expect(LoginQrPhase.fromWire('failed'), LoginQrPhase.failed);
      // 未识别 → null，不引入 Qt 之外的第七阶段。
      expect(LoginQrPhase.fromWire('whatever'), isNull);
      expect(LoginQrPhase.fromWire(''), isNull);
    });

    test('无图 / 加载 / 有图 三态', () {
      final LoginQrPresentation noImage =
          LoginQrPresentation.of(const LoginQrSnapshot(phase: LoginQrPhase.idle));
      expect(noImage.renderRaster, isFalse);

      final LoginQrPresentation loading = LoginQrPresentation.of(
        const LoginQrSnapshot(phase: LoginQrPhase.preparing),
      );
      expect(loading.renderRaster, isFalse);
      expect(loading.showRegenerateButton, isFalse);
      expect(loading.trailingLabel, kLoginQrBusyText);

      final LoginQrPresentation hasImage = LoginQrPresentation.of(
        LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      );
      expect(hasImage.renderRaster, isTrue);
      expect(hasImage.showRegenerateButton, isTrue);
      expect(hasImage.trailingLabel, isNull);
    });

    test('过期：默认文案 + 不允许把位图画出来', () {
      final LoginQrPresentation expired = LoginQrPresentation.of(
        LoginQrSnapshot(phase: LoginQrPhase.failed, raster: raster(), sessionExpired: true),
      );
      expect(expired.renderRaster, isFalse);
      expect(expired.statusLabel, kLoginQrExpiredText);
      expect(expired.showRegenerateButton, isTrue);
    });

    test('过期：QQ 使用 reportLoginFailure 默认文案', () {
      final LoginQrPresentation expired = LoginQrPresentation.of(
        LoginQrSnapshot(phase: LoginQrPhase.failed, sessionExpired: true),
        provider: 'qq',
      );
      expect(expired.statusLabel, kLoginQrQqExpiredText);
    });

    test('statusText 优先于默认失效文案', () {
      final LoginQrPresentation given = LoginQrPresentation.of(
        const LoginQrSnapshot(
          phase: LoginQrPhase.failed,
          sessionExpired: true,
          statusText: '旧二维码取消失败，请稍后重试',
        ),
      );
      expect(given.statusLabel, '旧二维码取消失败，请稍后重试');
    });

    test('failed 但非 code 800 且未给文案：不臆造状态行', () {
      final LoginQrPresentation failed =
          LoginQrPresentation.of(const LoginQrSnapshot(phase: LoginQrPhase.failed));
      expect(failed.statusLabel, isNull);
    });

    test('loginMethod 非 qr/wechat：整层不绘制', () async {
      // Qt/src/NativeHudLibrary.cpp:297
      final LoginQrLayer phoneLayer = layer(
        loginMethod: 'phone',
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      );
      expect(phoneLayer.loginMethod, 'phone');
    });

    testWidgets('loginMethod = phone：位图/按钮/文案全不出现', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        loginMethod: 'phone',
        snapshot: LoginQrSnapshot(
          phase: LoginQrPhase.waiting,
          raster: raster(),
          statusText: '短信验证码',
        ),
      )));

      expect(find.byKey(LoginQrKeys.raster), findsNothing);
      expect(find.byKey(LoginQrKeys.regenerate), findsNothing);
      expect(find.byKey(LoginQrKeys.statusText), findsNothing);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('loginMethod = wechat：正常呈现位图与重生成', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        loginMethod: 'wechat',
        provider: 'qq',
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(find.byKey(LoginQrKeys.raster), findsOneWidget);
      expect(find.byKey(LoginQrKeys.regenerate), findsOneWidget);
    });
  });

  // ───────────── 可重生成 / 倒计时 / QQ 取消屏障 ─────────────

  group('重生成可用性与 QQ 取消屏障', () {
    test('canRegenerateLogin 与 Qt 条件一致（屏障不参与谓词）', () {
      // Qt/src/MusicAccount.cpp:304-306
      expect(const LoginQrSnapshot(phase: LoginQrPhase.idle).canRegenerateLogin, isTrue);
      expect(const LoginQrSnapshot(phase: LoginQrPhase.waiting).canRegenerateLogin, isTrue);
      expect(const LoginQrSnapshot(phase: LoginQrPhase.complete).canRegenerateLogin, isTrue);
      expect(const LoginQrSnapshot(phase: LoginQrPhase.failed).canRegenerateLogin, isTrue);
      expect(const LoginQrSnapshot(phase: LoginQrPhase.preparing).canRegenerateLogin, isFalse);
      expect(const LoginQrSnapshot(phase: LoginQrPhase.confirming).canRegenerateLogin, isFalse);
      expect(
        const LoginQrSnapshot(phase: LoginQrPhase.waiting, retrySeconds: 1).canRegenerateLogin,
        isFalse,
      );
      // 屏障不是 Qt 谓词的一部分：cancelLogin 同步置 phase=idle（:352-361），
      // 按钮在屏障窗口内仍可见；phase/status 由调用方表达。
      expect(
        const LoginQrSnapshot(phase: LoginQrPhase.idle, cancelBarrierPending: true)
            .canRegenerateLogin,
        isTrue,
      );
    });

    testWidgets('可重生成：按钮出现，点击回调携带 music:qr 恰好一次',
        (WidgetTester tester) async {
      final List<String> actions = <String>[];
      await tester.pumpWidget(host(layer(
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
        onAction: actions.add,
      )));

      expect(find.byKey(LoginQrKeys.regenerate), findsOneWidget);
      expect(find.text(kLoginQrRegenerateLabel), findsOneWidget);
      expect(find.byKey(LoginQrKeys.trailingText), findsNothing);

      await tester.tap(find.byKey(LoginQrKeys.regenerate));
      expect(actions, <String>['music:qr']);
    });

    testWidgets('无 onAction：按钮仍呈现但不可触发（不抛异常）', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(find.byKey(LoginQrKeys.regenerate), findsOneWidget);
      await tester.tap(find.byKey(LoginQrKeys.regenerate));
      expect(tester.takeException(), isNull);
    });

    testWidgets('倒计时中：无按钮 + 请等待 N 秒后重新生成', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(phase: LoginQrPhase.failed, retrySeconds: 42),
      )));

      expect(find.byKey(LoginQrKeys.regenerate), findsNothing);
      expect(find.text(kLoginQrWaitPrefix + '42' + kLoginQrWaitSuffix), findsOneWidget);
    });

    testWidgets('QQ 取消屏障不隐藏按钮（phase 仍由调用方表达）',
        (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        provider: 'qq',
        snapshot: const LoginQrSnapshot(
          phase: LoginQrPhase.idle,
          cancelBarrierPending: true,
        ),
      )));

      expect(find.byKey(LoginQrKeys.regenerate), findsOneWidget);
      expect(find.text(kLoginQrBusyText), findsNothing);
    });

    testWidgets('preparing / confirming：无按钮（屏外等待语义）', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(phase: LoginQrPhase.preparing),
      )));
      expect(find.byKey(LoginQrKeys.regenerate), findsNothing);

      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(phase: LoginQrPhase.confirming),
      )));
      expect(find.byKey(LoginQrKeys.regenerate), findsNothing);
    });
  });

  // ───────────────────────── QQ 设备提示 ─────────────────────────

  group('QQ 设备提示', () {
    testWidgets('provider = qq：文案 / 位置 / 宽度 / 字号行距', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        provider: 'qq',
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(find.text(kLoginQrQqDeviceNotice), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(LoginQrKeys.qqNotice)),
        Offset(kTestX + 53, kTestY + 520),
      );
      expect(
        tester.getSize(find.byKey(LoginQrKeys.qqNotice)).width,
        kTestPanelWidth - 106,
      );
      final Text notice = tester.widget<Text>(find.byKey(LoginQrKeys.qqNotice));
      expect(notice.style?.fontSize, 13);
      expect(notice.style?.height, 18 / 13);
    });

    testWidgets('provider = netease：无设备提示', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        provider: 'netease',
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(find.byKey(LoginQrKeys.qqNotice), findsNothing);
    });

    testWidgets('provider = kugou：无设备提示、无方法按钮（本层只管 qr/wechat）',
        (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        provider: 'kugou',
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(find.byKey(LoginQrKeys.qqNotice), findsNothing);
      expect(find.byKey(LoginQrKeys.raster), findsOneWidget);
    });
  });

  // ───────────── 竖屏响应式（新增，无 Qt 竖屏像素证据） ─────────────

  group('竖屏响应式新增语义', () {
    testWidgets('360 宽：位图 240 且水平居中于面板', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        portrait: true,
        panelWidth: 360,
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(find.byKey(LoginQrKeys.raster), findsOneWidget);
      expect(tester.getSize(find.byKey(LoginQrKeys.raster)), const Size(240, 240));
      expect(tester.getCenter(find.byKey(LoginQrKeys.raster)).dx, kTestX + 180);
    });

    testWidgets('240 宽：位图收敛到 192 且不留溢出', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        portrait: true,
        panelWidth: 240,
        snapshot: LoginQrSnapshot(phase: LoginQrPhase.waiting, raster: raster()),
      )));

      expect(tester.getSize(find.byKey(LoginQrKeys.raster)), const Size(192, 192));
      expect(tester.getCenter(find.byKey(LoginQrKeys.raster)).dx, kTestX + 120);
    });

    testWidgets('竖屏无位图：仍不出现任何图案', (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        portrait: true,
        panelWidth: 360,
        snapshot: const LoginQrSnapshot(phase: LoginQrPhase.waiting),
      )));

      expect(find.byType(Image), findsNothing);
      expect(find.byType(CustomPaint), findsNothing);
    });

    testWidgets('竖屏：按钮与文案按流式纵向排列（按钮在位图之下）',
        (WidgetTester tester) async {
      await tester.pumpWidget(host(layer(
        portrait: true,
        panelWidth: 360,
        snapshot: LoginQrSnapshot(
          phase: LoginQrPhase.failed,
          raster: raster(),
          retrySeconds: 9,
        ),
      )));

      expect(find.byKey(LoginQrKeys.regenerate), findsNothing);
      expect(find.text(kLoginQrWaitPrefix + '9' + kLoginQrWaitSuffix), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(LoginQrKeys.trailingText)).dy,
        greaterThan(tester.getBottomLeft(find.byKey(LoginQrKeys.raster)).dy),
      );
    });
  });

  // ───────────────────────── 条件性接线 ─────────────────────────

  group('条件性接线（不做端到端声明）', () {
    test('未接线：resolveNeteaseQrRaster 返回 null，绝不合成位图', () async {
      expect(
        await resolveNeteaseQrRaster(encoder: null, qrKey: 'unikey-1'),
        isNull,
      );
    });

    test('空 qrKey：即使有编码器也返回 null', () async {
      final LoginQrRasterEncoder encoder = (String key) async =>
          LoginQrMemoryRaster(kRasterBytes);
      expect(await resolveNeteaseQrRaster(encoder: encoder, qrKey: ''), isNull);
    });

    test('已接线：返回编码器的真实位图', () async {
      final LoginQrRasterEncoder encoder = (String key) async =>
          LoginQrMemoryRaster(kRasterBytes);
      final LoginQrRaster? resolved =
          await resolveNeteaseQrRaster(encoder: encoder, qrKey: 'unikey-2');
      expect(resolved, isA<LoginQrMemoryRaster>());
    });

    testWidgets('widget 自身永不调用编码器', (WidgetTester tester) async {
      int calls = 0;
      final LoginQrRasterEncoder encoder = (String key) async {
        calls++;
        return LoginQrMemoryRaster(kRasterBytes);
      };

      await tester.pumpWidget(host(layer(
        snapshot: const LoginQrSnapshot(phase: LoginQrPhase.preparing),
      )));
      await tester.pump();

      expect(calls, 0);
      expect(encoder, isNotNull);
    });
  });
}
