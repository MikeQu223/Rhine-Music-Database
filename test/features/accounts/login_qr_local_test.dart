import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/features/accounts/application/login_controller.dart';
import 'package:rhine_music_database/features/accounts/domain/login_gateway.dart';
import 'package:rhine_music_database/features/accounts/domain/login_method.dart';
import 'package:rhine_music_database/features/accounts/domain/login_state.dart';

import 'support/fakes.dart';

void main() {
  group('QrLocalPayload 网易云载荷', () {
    test('与 Qt Host::qr 的前缀逐字节一致', () {
      const key = 'u_9f3a2b7c8d';
      final payload = QrLocalPayload.neteaseLogin(key);
      expect(payload.value, 'https://music.163.com/login?codekey=u_9f3a2b7c8d');
      expect(payload.value, QrLocalPayload.neteaseLoginPrefix + key);
      expect(payload.isValid, isTrue);
    });

    test('空 key 视为无效载荷', () {
      expect(QrLocalPayload.neteaseLogin('').isValid, isFalse);
    });

    test('其它前缀不满足网易云载荷', () {
      expect(const QrLocalPayload('https://example.com/login').isValid, isFalse);
    });
  });

  group('LoginController 网易云本地二维码', () {
    late FakeLoginClock clock;
    late FakeLoginGateway gateway;
    late LoginController controller;

    setUp(() {
      clock = FakeLoginClock();
      gateway = FakeLoginGateway();
      controller = LoginController(
        gateway: gateway,
        store: newStore(),
        clock: clock,
      );
    });

    tearDown(() => controller.dispose());

    test('空 imageData 时用 unikey 拼出本地载荷并进入待扫描轮询', () async {
      gateway.ticket = const QrTicket(key: 'u_local_1', image: '');
      gateway.pollResults.add(const QrPollResult(code: 801));

      await controller.startQr(LoginMethod.neteaseQr);

      expect(controller.state.phase, LoginPhase.waiting);
      expect(controller.state.qrKey, 'u_local_1');
      expect(controller.state.qrImage, isEmpty);
      expect(
        controller.state.qrPayload,
        'https://music.163.com/login?codekey=u_local_1',
      );

      await clock.elapse(const Duration(seconds: 1));

      expect(controller.state.phase, LoginPhase.waiting);
      expect(controller.state.pollCount, 1);
      expect(gateway.checkKeys, <String>['u_local_1']);
      expect(controller.state.qrPayload, isNotEmpty);
    });

    test('空 unikey 失败且不轮询', () async {
      gateway.ticket = const QrTicket(key: '', image: '');
      await controller.startQr(LoginMethod.neteaseQr);
      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.status, contains('二维码读取失败'));
      expect(controller.state.qrPayload, isEmpty);
      expect(gateway.checkCalls, 0);
    });

    test('网易云忽略上游图片，载荷始终由 unikey 决定', () async {
      gateway.ticket = const QrTicket(key: 'u_local_2', image: 'not-a-data-uri');
      await controller.startQr(LoginMethod.neteaseQr);
      expect(controller.state.phase, LoginPhase.waiting);
      expect(controller.state.qrImage, isEmpty);
      expect(
        controller.state.qrPayload,
        'https://music.163.com/login?codekey=u_local_2',
      );
    });

    test('QQ 空图片仍按格式无效拒绝，空图片仅网易云可用', () async {
      gateway.ticket = const QrTicket(key: 'q_empty', image: '');
      await controller.startQr(LoginMethod.qqQr);
      expect(controller.state.phase, LoginPhase.failed);
      expect(controller.state.status, contains('格式无效'));
      expect(controller.state.qrPayload, isEmpty);
      expect(gateway.checkCalls, 0);
    });

    test('过期的网易云二维码清空本地载荷', () async {
      gateway.ticket = const QrTicket(key: 'u_local_3', image: '');
      gateway.pollResults.add(const QrPollResult(code: 800));
      await controller.startQr(LoginMethod.neteaseQr);
      await clock.elapse(const Duration(seconds: 1));
      expect(controller.state.phase, LoginPhase.expired);
      expect(controller.state.qrPayload, isEmpty);
      expect(controller.state.qrImage, isEmpty);
    });
  });
}
