import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/application/session_controller.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/accounts/domain/login_method.dart';
import 'package:rhine_music_database/features/accounts/domain/login_state.dart';
import 'package:rhine_music_database/features/accounts/presentation/accounts_screen.dart';

import 'support/fakes.dart';

void main() {
  Future<SessionController> pumpScreen(
    WidgetTester tester, {
    AccountScope? initialScope,
    FakeLoginGateway? gateway,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final clock = FakeLoginClock();
    final session = SessionController(
      gateway: gateway ?? FakeLoginGateway(),
      store: newStore(),
      preferences: newPreferences(initialScope),
      clock: clock,
    );
    addTearDown(session.dispose);
    await session.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: AccountsScreen(session: session),
      ),
    );
    await tester.pump();
    return session;
  }

  testWidgets('平台选择显示四个平台且隐藏本地', (tester) async {
    await pumpScreen(tester);
    expect(find.byKey(const ValueKey<String>('accounts.screen')), findsOneWidget);
    for (final provider in PlatformFeatures.switchableProviders) {
      expect(
        find.byKey(ValueKey<String>('accounts.platform.${provider.wire}')),
        findsOneWidget,
      );
    }
    expect(
      find.byKey(const ValueKey<String>('accounts.platform.local')),
      findsNothing,
    );
  });

  testWidgets('切换到 QQ 后只显示 QQ 的扫码/微信方式', (tester) async {
    final session = await pumpScreen(tester);
    await tester.tap(find.byKey(const ValueKey<String>('accounts.platform.qq')));
    await tester.pumpAndSettle();
    expect(session.provider, MusicProvider.qq);
    expect(
      find.byKey(const ValueKey<String>('accounts.login.method.qqQr')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('accounts.login.method.qqWechat')),
      findsOneWidget,
    );
    expect(find.text('QQ 扫码'), findsOneWidget);
    expect(find.text('微信扫码'), findsOneWidget);
  });

  testWidgets('微信扫码发起二维码并展示状态', (tester) async {
    final gateway = FakeLoginGateway();
    final session = await pumpScreen(tester, gateway: gateway);
    await tester.tap(find.byKey(const ValueKey<String>('accounts.platform.qq')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.method.qqWechat')),
    );
    await tester.pumpAndSettle();
    expect(gateway.createdMethods, <LoginMethod>[LoginMethod.qqWechat]);
    expect(session.loginState.phase, LoginPhase.waiting);
    expect(
      find.byKey(const ValueKey<String>('accounts.login.qr')),
      findsOneWidget,
    );
    expect(find.textContaining('请用微信扫描'), findsOneWidget);
  });

  testWidgets('短信登录：发送、冷却、提交并更新账号卡片', (tester) async {
    final gateway = FakeLoginGateway()
      ..smsAccount = signedIn(
        MusicProvider.netease,
        uid: 'sms-1',
        nickname: '短信用户',
      );
    final session = await pumpScreen(tester, gateway: gateway);
    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.method.neteaseSms')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('accounts.login.phone')),
      '13800138000',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('accounts.login.send')));
    await tester.pumpAndSettle();
    expect(gateway.sendSmsCalls, 1);
    expect(find.textContaining('60s 后重发'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey<String>('accounts.login.captcha')),
      '1234',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('accounts.login.submit')));
    await tester.pumpAndSettle();
    expect(gateway.smsLoginCalls, 1);
    expect(session.isSignedIn, isTrue);
    expect(find.text('短信用户'), findsWidgets);
    expect(find.text('UID sms-1'), findsOneWidget);
  });

  testWidgets('短信发送中提交按钮禁用，不会提前发起登录', (tester) async {
    final gateway = FakeLoginGateway();
    final session = await pumpScreen(tester, gateway: gateway);
    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.method.neteaseSms')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('accounts.login.phone')),
      '13800138000',
    );
    await tester.pump();

    final sendGate = Completer<void>();
    gateway.sendSmsGate = sendGate;
    await tester.tap(find.byKey(const ValueKey<String>('accounts.login.send')));
    await tester.pump();

    expect(session.loginState.phase, LoginPhase.preparing);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey<String>('accounts.login.submit')),
          )
          .onPressed,
      isNull,
    );
    expect(find.text('正在发送…'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.submit')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(gateway.smsLoginCalls, 0);

    sendGate.complete();
    await tester.pumpAndSettle();
    expect(session.loginState.phase, LoginPhase.idle);
  });

  testWidgets('退出登录二次确认并清账号卡片', (tester) async {
    final gateway = FakeLoginGateway()
      ..smsAccount = signedIn(
        MusicProvider.netease,
        uid: 'sms-1',
        nickname: '短信用户',
      );
    final session = await pumpScreen(tester, gateway: gateway);
    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.method.neteaseSms')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('accounts.login.phone')),
      '13800138000',
    );
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey<String>('accounts.login.captcha')),
      '1234',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('accounts.login.submit')));
    await tester.pumpAndSettle();
    expect(session.isSignedIn, isTrue);

    await tester.tap(find.byKey(const ValueKey<String>('accounts.logout')));
    await tester.pumpAndSettle();
    expect(find.text('退出登录？'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.logout.confirm')),
    );
    await tester.pumpAndSettle();
    expect(session.isSignedIn, isFalse);
    expect(find.text('未登录'), findsWidgets);
  });

  testWidgets('权威退出失败时保留账号并显示可重试提示', (tester) async {
    final gateway = FakeLoginGateway()
      ..smsAccount = signedIn(
        MusicProvider.netease,
        uid: 'sms-1',
        nickname: '短信用户',
      );
    final session = await pumpScreen(tester, gateway: gateway);
    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.method.neteaseSms')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('accounts.login.phone')),
      '13800138000',
    );
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey<String>('accounts.login.captcha')),
      '1234',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('accounts.login.submit')));
    await tester.pumpAndSettle();
    expect(session.isSignedIn, isTrue);
    gateway.logoutError = failure(
      MusicFailureKind.network,
      message: 'keystore delete failed',
    );

    await tester.tap(find.byKey(const ValueKey<String>('accounts.logout')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.logout.confirm')),
    );
    await tester.pumpAndSettle();

    expect(session.isSignedIn, isTrue);
    expect(find.text('短信用户'), findsWidgets);
    expect(find.textContaining('退出登录失败'), findsOneWidget);
    expect(find.text('keystore delete failed'), findsOneWidget);
  });

  testWidgets('酷狗概念版选择后显示独立的扫码方式', (tester) async {
    final session = await pumpScreen(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.platform.kugou')),
    );
    await tester.pumpAndSettle();
    expect(session.edition, KugouEdition.standard);
    await tester.tap(find.text('概念版'));
    await tester.pumpAndSettle();
    expect(session.edition, KugouEdition.concept);
    expect(
      find.byKey(const ValueKey<String>('accounts.login.method.kugouConceptQr')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('accounts.login.method.kugouStandardQr')),
      findsNothing,
    );
  });

  testWidgets('塞壬不显示登录面板', (tester) async {
    final session = await pumpScreen(
      tester,
      initialScope: AccountScope.forProvider(MusicProvider.siren),
    );
    expect(session.provider, MusicProvider.siren);
    expect(
      find.byKey(const ValueKey<String>('accounts.login.panel')),
      findsNothing,
    );
    expect(find.textContaining('无需登录'), findsWidgets);
  });
}
