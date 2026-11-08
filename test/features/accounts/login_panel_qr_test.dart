import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/application/session_controller.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/accounts/domain/login_gateway.dart';
import 'package:rhine_music_database/features/accounts/domain/login_state.dart';
import 'package:rhine_music_database/features/accounts/presentation/widgets/login_panel.dart';

import 'support/fakes.dart';

void main() {
  Future<SessionController> pumpPanel(
    WidgetTester tester, {
    AccountScope? scope,
    FakeLoginGateway? gateway,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final session = SessionController(
      gateway: gateway ?? FakeLoginGateway(),
      store: newStore(),
      preferences: newPreferences(scope),
      clock: FakeLoginClock(),
    );
    addTearDown(session.dispose);
    await session.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(child: LoginPanel(session: session)),
        ),
      ),
    );
    await tester.pump();
    return session;
  }

  testWidgets('网易云空 imageData 在本地渲染二维码', (tester) async {
    final gateway = FakeLoginGateway()
      ..ticket = const QrTicket(key: 'u_widget_1', image: '');
    final session = await pumpPanel(tester, gateway: gateway);

    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.method.neteaseQr')),
    );
    await tester.pumpAndSettle();

    expect(session.loginState.phase, LoginPhase.waiting);
    expect(
      find.byKey(const ValueKey<String>('accounts.login.qr')),
      findsOneWidget,
    );
    expect(find.byType(QrImageView), findsOneWidget);
    expect(
      session.loginState.qrPayload,
      'https://music.163.com/login?codekey=u_widget_1',
    );
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('请用网易云音乐扫描'), findsOneWidget);
  });

  testWidgets('QQ 仍渲染上游 data:image，不使用本地二维码组件', (tester) async {
    final session = await pumpPanel(
      tester,
      scope: AccountScope.forProvider(MusicProvider.qq),
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.method.qqWechat')),
    );
    await tester.pumpAndSettle();

    expect(session.loginState.phase, LoginPhase.waiting);
    expect(
      find.byKey(const ValueKey<String>('accounts.login.qr')),
      findsOneWidget,
    );
    expect(find.byType(QrImageView), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('取消登录后本地二维码与载荷一起消失', (tester) async {
    final gateway = FakeLoginGateway()
      ..ticket = const QrTicket(key: 'u_widget_2', image: '');
    final session = await pumpPanel(tester, gateway: gateway);

    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.method.neteaseQr')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('accounts.login.qr')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('accounts.login.cancel')),
    );
    await tester.pumpAndSettle();

    expect(session.loginState.phase, LoginPhase.cancelled);
    expect(session.loginState.qrPayload, isEmpty);
    expect(gateway.cancelKeys, <String>['u_widget_2']);
    expect(
      find.byKey(const ValueKey<String>('accounts.login.qr')),
      findsNothing,
    );
  });
}
