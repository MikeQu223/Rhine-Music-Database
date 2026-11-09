import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/application/login_controller.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/accounts/domain/account_store.dart';
import 'package:rhine_music_database/features/accounts/domain/login_failure_messages.dart';
import 'package:rhine_music_database/features/accounts/domain/login_gateway.dart';
import 'package:rhine_music_database/features/accounts/domain/login_method.dart';
import 'package:rhine_music_database/features/accounts/domain/login_state.dart';

import 'support/fakes.dart';

void main() {
  group('LoginController 二维码', () {
    late FakeLoginClock clock;
    late FakeLoginGateway gateway;
    late MemoryAccountStore store;
    late LoginController controller;

    setUp(() {
      clock = FakeLoginClock();
      gateway = FakeLoginGateway();
      store = newStore();
      controller = LoginController(
        gateway: gateway,
        store: store,
        clock: clock,
      );
    });

    tearDown(() => controller.dispose());

    test('801 → 802 → 803 成功，轮询计数与账号写回正确', () async {
      gateway.pollResults.addAll(const <QrPollResult>[
        QrPollResult(code: 801),
        QrPollResult(code: 802),
        QrPollResult(code: 803),
      ]);
      Account? authenticated;
      controller.dispose();
      controller = LoginController(
        gateway: gateway,
        store: store,
        clock: clock,
        onAuthenticated: (scope, account) {
          authenticated = account;
        },
      );

      gateway.ticket = const QrTicket(key: 'qr-key', image: '');
      await controller.startQr(LoginMethod.neteaseQr);
      expect(controller.state.phase, LoginPhase.waiting);
      expect(controller.state.qrKey, 'qr-key');
      expect(controller.state.qrImage, isEmpty);
      expect(
        controller.state.qrPayload,
        'https://music.163.com/login?codekey=qr-key',
      );

      await clock.elapse(const Duration(seconds: 1));
      expect(controller.state.phase, LoginPhase.waiting);
      expect(controller.state.pollCount, 1);

      await clock.elapse(const Duration(seconds: 1));
      expect(controller.state.phase, LoginPhase.scanned);
      expect(controller.state.status, contains('确认'));

      await clock.elapse(const Duration(seconds: 1));
      expect(controller.state.phase, LoginPhase.success);
      expect(controller.state.pollCount, 3);
      expect(controller.state.qrKey, isEmpty);
      expect(controller.state.qrPayload, isEmpty);
      expect(controller.state.status, contains('已登录'));
      expect(authenticated?.provider, MusicProvider.netease);
      expect(gateway.fetchedScopes.single.key, 'netease');
      expect(
        (await store.read(AccountScope.forProvider(MusicProvider.netease)))
            .isSignedIn,
        isTrue,
      );
    });

    test('800 过期，清空二维码并停止轮询', () async {
      gateway.pollResults.add(
        const QrPollResult(code: 800, message: '二维码已过期，请重新生成'),
      );
      await controller.startQr(LoginMethod.qqQr);
      await clock.elapse(const Duration(seconds: 1));
      expect(controller.state.phase, LoginPhase.expired);
      expect(controller.state.error, contains('过期'));
      expect(controller.state.qrKey, isEmpty);
      await clock.elapse(const Duration(seconds: 5));
      expect(gateway.checkCalls, 1);
    });

    test('300 次未扫超时，状态为 expired 且不再轮询', () async {
      gateway.pollResults.addAll(
        List<QrPollResult>.generate(300, (_) => const QrPollResult(code: 801)),
      );
      await controller.startQr(LoginMethod.qqQr);
      for (var i = 0; i < 300; i++) {
        await clock.elapse(const Duration(seconds: 1));
      }
      expect(gateway.checkCalls, 300);
      expect(controller.state.phase, LoginPhase.expired);
      expect(controller.state.status, LoginFailureMessages.qrTimeout);
      await clock.elapse(const Duration(seconds: 5));
      expect(gateway.checkCalls, 300);
    });

    test('取消调用 qr/cancel 并阻止之后的轮询', () async {
      gateway.pollResults.add(const QrPollResult(code: 801));
      await controller.startQr(LoginMethod.neteaseQr);
      await clock.elapse(const Duration(seconds: 1));
      final callsBefore = gateway.checkCalls;
      await controller.cancel();
      expect(gateway.cancelKeys, <String>['qr-key']);
      expect(controller.state.phase, LoginPhase.cancelled);
      expect(controller.state.qrKey, isEmpty);
      expect(controller.state.qrPayload, isEmpty);
      await clock.elapse(const Duration(seconds: 5));
      expect(gateway.checkCalls, callsBefore);
    });

    test('二维码格式非法时失败且不开始轮询', () async {
      // 网易云改用本地载荷后，图片校验只对 QQ/酷狗生效。
      gateway.ticket = const QrTicket(key: 'bad', image: 'not-a-data-uri');
      await controller.startQr(LoginMethod.qqQr);
      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.status, contains('格式无效'));
      expect(controller.state.qrPayload, isEmpty);
      expect(gateway.checkCalls, 0);
    });

    test('旧二维码创建结果在切换方式后不得回写', () async {
      gateway.createGate = Completer<QrTicket>();
      final pending = controller.startQr(LoginMethod.qqQr);
      await clock.flushMicrotasks();
      await controller.startSms(LoginMethod.neteaseSms);
      expect(controller.state.isSms, isTrue);
      gateway.createGate!
          .complete(const QrTicket(key: 'new-key', image: qrDataUri));
      await pending;
      await clock.flushMicrotasks();
      expect(controller.state.phase, LoginPhase.idle);
      expect(controller.state.qrKey, isEmpty);
    });

    test('迟到的取消不得覆盖更新一代的二维码', () async {
      await controller.startQr(LoginMethod.neteaseQr);
      expect(controller.state.qrKey, 'qr-key');

      gateway.blockCancels = true;
      final staleCancel = controller.cancel(silent: true);
      await clock.flushMicrotasks();
      expect(gateway.cancelGates, hasLength(1));

      gateway.ticket = const QrTicket(key: 'qr-new', image: qrDataUri);
      final newStart = controller.startQr(LoginMethod.qqQr);
      await clock.flushMicrotasks();
      expect(gateway.cancelGates, hasLength(2));

      // 先让新一次开始完成取消并成功创建二维码。
      gateway.cancelGates[1].complete();
      await clock.flushMicrotasks();
      expect(controller.state.phase, LoginPhase.waiting);
      expect(controller.state.qrKey, 'qr-new');

      // 再放行最初的取消：它已过期，不能把新二维码清回 idle。
      gateway.cancelGates[0].complete();
      await staleCancel;
      await newStart;
      await clock.flushMicrotasks();
      expect(controller.state.phase, LoginPhase.waiting);
      expect(controller.state.qrKey, 'qr-new');
      expect(controller.state.status, LoginMethod.qqQr.scanHint);
    });

    test('重叠的二维码创建会回收被取代的孤儿票据', () async {
      final firstGate = Completer<QrTicket>();
      final secondGate = Completer<QrTicket>();
      gateway.createGates.addAll(<Completer<QrTicket>>[firstGate, secondGate]);

      final first = controller.startQr(LoginMethod.neteaseQr);
      await clock.flushMicrotasks();
      expect(controller.state.phase, LoginPhase.preparing);

      final second = controller.startQr(LoginMethod.qqQr);
      await clock.flushMicrotasks();
      expect(controller.state.phase, LoginPhase.preparing);

      // 后发起的创建先完成：它才是当前有效二维码。
      secondGate.complete(const QrTicket(key: 'second', image: qrDataUri));
      await clock.flushMicrotasks();
      expect(controller.state.qrKey, 'second');
      expect(controller.state.phase, LoginPhase.waiting);

      // 先发起的迟到结果必须被回收，而不是留在上游成为孤儿。
      firstGate.complete(const QrTicket(key: 'first', image: qrDataUri));
      await first;
      await second;
      await clock.flushMicrotasks();
      expect(gateway.cancelKeys, <String>['first']);
      expect(controller.state.qrKey, 'second');
      expect(controller.state.phase, LoginPhase.waiting);
    });
  });

  group('LoginController 短信', () {
    late FakeLoginClock clock;
    late FakeLoginGateway gateway;
    late MemoryAccountStore store;
    late LoginController controller;

    setUp(() {
      clock = FakeLoginClock();
      gateway = FakeLoginGateway();
      store = newStore();
      controller = LoginController(
        gateway: gateway,
        store: store,
        clock: clock,
      );
    });

    tearDown(() => controller.dispose());

    test('手机号校验、60 秒重发冷却与发送成功文案', () async {
      await controller.startSms(LoginMethod.neteaseSms);
      await controller.sendSmsCode('123');
      expect(controller.state.error, contains('手机号码'));
      expect(gateway.sendSmsCalls, 0);

      await controller.sendSmsCode('13800138000');
      expect(gateway.sendSmsCalls, 1);
      expect(controller.state.smsCooldown, const Duration(seconds: 60));
      expect(controller.state.status, contains('验证码已发送'));

      await controller.sendSmsCode('13800138000');
      expect(gateway.sendSmsCalls, 1);
      expect(controller.state.error, contains('请等待'));

      await clock.elapse(const Duration(seconds: 60));
      expect(controller.state.smsCooldown, Duration.zero);
      await controller.sendSmsCode('13800138000');
      expect(gateway.sendSmsCalls, 2);
    });

    test('验证码格式错误不发请求；正确后登录成功', () async {
      gateway.smsAccount = signedIn(
        MusicProvider.netease,
        uid: 'sms-1',
        nickname: '短信用户',
      );
      await controller.startSms(LoginMethod.neteaseSms);
      await controller.submitSmsCode(phone: '13800138000', captcha: '12');
      expect(controller.state.error, contains('验证码'));
      expect(gateway.smsLoginCalls, 0);

      await controller.submitSmsCode(phone: '13800138000', captcha: '1234');
      expect(gateway.smsLoginCalls, 1);
      expect(controller.state.phase, LoginPhase.success);
      expect(controller.state.account?.uid, 'sms-1');
      expect((await store.read(AccountScope.forProvider(MusicProvider.netease)))
          .nickname, '短信用户');
    });

    test('登录失败保留表单并显示失败文案', () async {
      gateway.smsLoginError = failure(
        MusicFailureKind.provider,
        message: '验证码错误',
      );
      await controller.startSms(LoginMethod.neteaseSms);
      await controller.submitSmsCode(phone: '13800138000', captcha: '1234');
      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.error, '验证码错误');
      expect(controller.state.isSms, isTrue);
    });
  });

  group('登录失败与冷却', () {
    test('设备上限文案优先于通用失败', () {
      final mapped = LoginFailureMessages.forFailure(
        failure(
          MusicFailureKind.provider,
          details: <String, Object?>{'upstreamCode': 20279},
        ),
      );
      expect(mapped, LoginFailureMessages.deviceLimit);
    });

    test('设备上限文案按登录方式区分平台', () {
      final deviceLimit = failure(
        MusicFailureKind.provider,
        details: <String, Object?>{'upstreamCode': 20279},
      );
      expect(
        LoginFailureMessages.forFailure(
          deviceLimit,
          method: LoginMethod.qqQr,
        ),
        LoginFailureMessages.deviceLimit,
      );
      expect(
        LoginFailureMessages.forFailure(
          deviceLimit,
          method: LoginMethod.neteaseQr,
        ),
        LoginFailureMessages.deviceLimitGeneric,
      );
    });

    test('限流文案不假设用户在使用 QQ', () {
      expect(LoginFailureMessages.rateLimited, isNot(contains('QQ')));
      expect(
        LoginFailureMessages.forFailure(
          failure(MusicFailureKind.rateLimited, code: 104604),
        ),
        LoginFailureMessages.rateLimited,
      );
    });

    test('未知异常只显示通用文案，不泄漏内部文本', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway()
        ..checkError = StateError('socket closed: token=secret');
      final controller = LoginController(
        gateway: gateway,
        store: newStore(),
        clock: clock,
      );
      addTearDown(controller.dispose);

      await controller.startQr(LoginMethod.neteaseQr);
      await clock.elapse(const Duration(seconds: 1));

      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.error, LoginFailureMessages.generic);
      expect(controller.state.status, LoginFailureMessages.generic);
      expect(controller.state.error, isNot(contains('socket')));
      expect(controller.state.error, isNot(contains('secret')));
    });

    test('rateLimited 的 retryAfter 形成冷却并阻止立即重试', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway()
        ..createError = failure(
          MusicFailureKind.rateLimited,
          retryAfter: const Duration(seconds: 5),
        );
      final controller = LoginController(
        gateway: gateway,
        store: newStore(),
        clock: clock,
      );
      addTearDown(controller.dispose);

      await controller.startQr(LoginMethod.qqQr);
      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.cooldown, const Duration(seconds: 5));
      expect(controller.state.canRegenerate, isFalse);
      await clock.elapse(const Duration(seconds: 5));
      expect(controller.state.cooldown, Duration.zero);
      expect(controller.state.canRegenerate, isTrue);
    });
  });

  group('登录结果校验', () {
    test('上游返回未登录账号时失败且不写缓存', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway()
        ..fetchedAccount = Account.guest(MusicProvider.netease);
      final store = newStore();
      final controller = LoginController(
        gateway: gateway,
        store: store,
        clock: clock,
      );
      addTearDown(controller.dispose);

      gateway.pollResults.add(const QrPollResult(code: 803));
      await controller.startQr(LoginMethod.neteaseQr);
      await clock.elapse(const Duration(seconds: 1));

      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.error, LoginFailureMessages.invalidAccount);
      expect(controller.state.account, isNull);
      expect(
        await store.read(AccountScope.forProvider(MusicProvider.netease)),
        isNull,
      );
    });

    test('账号平台与二维码方式不一致时失败且不写缓存', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway()
        ..fetchedAccount = signedIn(MusicProvider.qq, uid: 'q-1');
      final store = newStore();
      final controller = LoginController(
        gateway: gateway,
        store: store,
        clock: clock,
      );
      addTearDown(controller.dispose);

      gateway.pollResults.add(const QrPollResult(code: 803));
      await controller.startQr(LoginMethod.neteaseQr);
      await clock.elapse(const Duration(seconds: 1));

      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.error, contains('平台'));
      expect(
        await store.read(AccountScope.forProvider(MusicProvider.netease)),
        isNull,
      );
    });
  });

  group('登录重置与重复提交', () {
    test('reset 清空面板状态但保留应用侧冷却', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway()
        ..createError = failure(
          MusicFailureKind.rateLimited,
          retryAfter: const Duration(seconds: 30),
        );
      final controller = LoginController(
        gateway: gateway,
        store: newStore(),
        clock: clock,
      );
      addTearDown(controller.dispose);

      await controller.startQr(LoginMethod.qqQr);
      expect(controller.state.cooldown, const Duration(seconds: 30));

      await controller.reset();

      expect(controller.state.phase, LoginPhase.idle);
      expect(controller.state.method, isNull);
      expect(controller.state.error, isNull);
      expect(controller.state.cooldown, const Duration(seconds: 30));

      await clock.elapse(const Duration(seconds: 10));
      expect(controller.state.cooldown, const Duration(seconds: 20));
    });

    test('冷却期切换二维码方式会同步方式且不再请求新二维码', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway()
        ..createError = failure(
          MusicFailureKind.rateLimited,
          retryAfter: const Duration(seconds: 20),
        );
      final controller = LoginController(
        gateway: gateway,
        store: newStore(),
        clock: clock,
      );
      addTearDown(controller.dispose);

      await controller.startQr(LoginMethod.qqQr);
      expect(controller.state.method, LoginMethod.qqQr);
      expect(gateway.createdMethods, hasLength(1));

      await controller.startQr(LoginMethod.qqWechat);

      expect(controller.state.method, LoginMethod.qqWechat);
      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.error, LoginFailureMessages.rateLimited);
      expect(controller.state.qrImage, isEmpty);
      expect(gateway.createdMethods, hasLength(1));
    });

    test('确认中重复提交只调用一次短信登录', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway();
      final controller = LoginController(
        gateway: gateway,
        store: newStore(),
        clock: clock,
      );
      addTearDown(controller.dispose);

      await controller.startSms(LoginMethod.neteaseSms);
      await controller.sendSmsCode('13800138000');
      expect(controller.state.phase, LoginPhase.idle);

      final gate = Completer<Account>();
      gateway.smsLoginGate = gate;
      unawaited(controller.submitSmsCode(
        phone: '13800138000',
        captcha: '1234',
      ));
      await clock.flushMicrotasks();
      expect(controller.state.phase, LoginPhase.confirming);

      await controller.submitSmsCode(
        phone: '13800138000',
        captcha: '1234',
      );
      expect(gateway.smsLoginCalls, 1);

      gate.complete(signedIn(MusicProvider.netease, uid: 'sms-9'));
      await clock.flushMicrotasks();
      expect(controller.state.phase, LoginPhase.success);
      expect(controller.state.account?.uid, 'sms-9');
    });

    test('验证码发送中提交短信登录被忽略', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway();
      final controller = LoginController(
        gateway: gateway,
        store: newStore(),
        clock: clock,
      );
      addTearDown(controller.dispose);

      await controller.startSms(LoginMethod.neteaseSms);
      final sendGate = Completer<void>();
      gateway.sendSmsGate = sendGate;
      final sending = controller.sendSmsCode('13800138000');
      await clock.flushMicrotasks();
      expect(controller.state.phase, LoginPhase.preparing);

      await controller.submitSmsCode(
        phone: '13800138000',
        captcha: '1234',
      );
      expect(gateway.smsLoginCalls, 0);
      expect(controller.state.phase, LoginPhase.preparing);

      sendGate.complete();
      await sending;
      expect(controller.state.phase, LoginPhase.idle);
      expect(controller.state.status, contains('验证码已发送'));
    });

    test('写入期间取消会回滚迟到缓存并保持取消态', () async {
      final clock = FakeLoginClock();
      final gateway = FakeLoginGateway();
      final store = GatedAccountStore()..blockWrites = true;
      final controller = LoginController(
        gateway: gateway,
        store: store,
        clock: clock,
      );
      addTearDown(controller.dispose);
      const scope = AccountScope(MusicProvider.netease);

      gateway.pollResults.add(const QrPollResult(code: 803));
      await controller.startQr(LoginMethod.neteaseQr);
      await clock.elapse(const Duration(seconds: 1));
      expect(store.writeGates, hasLength(1));

      await controller.cancel();
      store.writeGates.single.complete();
      await clock.flushMicrotasks();

      expect(controller.state.phase, LoginPhase.cancelled);
      expect(await store.read(scope), isNull);
    });
  });
}
