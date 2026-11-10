/// Unit tests for the login panel producer in lib/hud/modals/login_panel.dart.
///
/// RED not executed: the migration forbids running flutter/dart commands, so
/// this suite is written by the writer and deliberately not run. Every case
/// below is a static assertion against the Qt evidence cited in the source
/// file.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/hud/modals/login_panel.dart';

/// One recorded sink call.
final class _Call {
  const _Call(this.op, this.args);

  final String op;
  final List<Object?> args;
}

/// Records every sink call and mirrors NativeHud::button by appending the hit
/// first (Qt/src/NativeHud.cpp:110-112).
final class _RecordingSink implements LoginPanelSink {
  final List<_Call> calls = <_Call>[];
  final List<LoginPanelHit> hits = <LoginPanelHit>[];

  List<_Call> of(String op) => calls.where((c) => c.op == op).toList();

  List<_Call> callsWithText(String value) =>
      calls.where((c) => c.op == 'text' && c.args[0] == value).toList();

  List<String> get actions => hits.map((h) => h.action).toList();

  bool hasAction(String action) => actions.contains(action);

  @override
  void text(
    String value,
    double x,
    double y,
    double size, {
    String weight = '',
    double tracking = 0,
  }) {
    calls.add(_Call('text', <Object?>[value, x, y, size, weight, tracking]));
  }

  @override
  void limited(
    String value,
    double x,
    double y,
    double size,
    double width, {
    String weight = '',
  }) {
    calls.add(_Call('limited', <Object?>[value, x, y, size, width, weight]));
  }

  @override
  void image(String key, double x, double y, double width, double height) {
    calls.add(_Call('image', <Object?>[key, x, y, width, height]));
  }

  @override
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
  }) {
    calls.add(_Call('button', <Object?>[
      label,
      x,
      y,
      width,
      height,
      action,
      size,
      weight,
      modalControls,
    ]));
    hits.add(LoginPanelHit(
      x: x,
      y: y,
      width: width,
      height: height,
      action: action,
      label: label,
    ));
  }
}

/// Deterministic wrap double: returns the injected lines and records the
/// arguments so the wrap width and size stay asserted.
final class _FakeGlyphs implements LoginPanelGlyphs {
  _FakeGlyphs({this.lines});

  final List<String>? lines;
  final List<List<Object?>> wrapCalls = <List<Object?>>[];

  @override
  List<String> wrap(String value, double width, double size) {
    wrapCalls.add(<Object?>[value, width, size]);
    return lines ?? <String>[value];
  }
}

const double _x = 330;
const double _y = 122;
const double _w = 1260;

_RecordingSink _render(
  LoginPanelSnapshot snapshot, {
  int nowMs = 0,
  bool portrait = false,
  double width = _w,
  _FakeGlyphs? glyphs,
}) {
  final sink = _RecordingSink();
  emitLoginPanel(
    sink,
    snapshot,
    x: _x,
    y: _y,
    width: width,
    nowMs: nowMs,
    glyphs: glyphs ?? _FakeGlyphs(),
    portrait: portrait,
  );
  return sink;
}

void main() {
  group('login path matrix', () {
    test('netease offers qr then phone', () {
      final methods = loginMethodOptions(
        provider: loginProviderNetease,
        providerName: '网易云音乐',
      );
      expect(methods.length, 2);
      expect(methods[0].id, 'qr');
      expect(methods[0].label, '网易云音乐扫码');
      expect(methods[1].id, 'phone');
      expect(methods[1].label, '短信验证码');
    });

    test('qq offers qr then wechat and never phone', () {
      final methods = loginMethodOptions(
        provider: loginProviderQq,
        providerName: 'QQ 音乐',
      );
      expect(methods.map((m) => m.id).toList(), <String>['qr', 'wechat']);
      expect(methods[0].label, '手机 QQ 扫码');
      expect(methods[1].label, '微信扫码');
      expect(methods.any((m) => m.id == loginMethodPhone), isFalse);
    });

    test('kugou has no method at all - editions replace them', () {
      final methods = loginMethodOptions(
        provider: loginProviderKugou,
        providerName: '酷狗音乐',
      );
      expect(methods, isEmpty);
      expect(loginKugouEditions, <String>['standard', 'lite']);
      expect(loginKugouEditionLabel('standard'), '酷狗标准版');
      expect(loginKugouEditionLabel('lite'), '酷狗概念版');
    });

    test('local and siren never log in', () {
      expect(loginProviderCanLogin(loginProviderLocal), isFalse);
      expect(loginProviderCanLogin(loginProviderSiren), isFalse);
      expect(loginProviderCanLogin(loginProviderNetease), isTrue);
      expect(loginProviderCanLogin(loginProviderQq), isTrue);
      expect(loginProviderCanLogin(loginProviderKugou), isTrue);
      expect(
        loginMethodOptions(
          provider: loginProviderSiren,
          providerName: '塞壬唱片',
        ),
        isEmpty,
      );
    });

    test('no provider other than netease can render an SMS pill', () {
      const providers = <String>[
        loginProviderNetease,
        loginProviderQq,
        loginProviderKugou,
        loginProviderLocal,
        loginProviderSiren,
      ];
      for (final provider in providers) {
        final methods = loginMethodOptions(
          provider: provider,
          providerName: loginProviderName(provider),
        );
        final hasSms = methods.any((m) => m.id == loginMethodPhone);
        expect(hasSms, provider == loginProviderNetease);
      }
    });

    test('the qr pill label is provider dependent', () {
      expect(
        loginMethodLabel(
          method: loginMethodQr,
          provider: loginProviderQq,
          providerName: 'QQ 音乐',
        ),
        '手机 QQ 扫码',
      );
      expect(
        loginMethodLabel(
          method: loginMethodQr,
          provider: loginProviderKugou,
          providerName: '酷狗概念版',
        ),
        '酷狗概念版扫码',
      );
      expect(
        () => loginMethodLabel(
          method: 'nope',
          provider: loginProviderNetease,
          providerName: '网易云音乐',
        ),
        throwsArgumentError,
      );
    });
  });

  group('landscape geometry is the Qt pixel set', () {
    test('netease qr arm: hits, image, status and footer', () {
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginMethod: loginMethodQr,
          loginPhase: LoginPhase.waiting,
          loginStatus: '请用网易云音乐扫描并确认登录',
          qr: 'raster-key',
        ),
      );

      expect(sink.actions, <String>[
        'music:login-method:qr',
        'music:login-method:phone',
        'music:qr',
        'close-modal',
      ]);

      final qrHit = sink.hits[0];
      expect(qrHit.x, _x + 53);
      expect(qrHit.y, _y + 207);
      expect(qrHit.width, 140);
      expect(qrHit.height, 35);
      expect(qrHit.label, '网易云音乐扫码');

      final phoneHit = sink.hits[1];
      expect(phoneHit.x, _x + 53 + 145);
      expect(phoneHit.y, _y + 207);
      expect(phoneHit.label, '短信验证码');

      final regenerate = sink.hits[2];
      expect(regenerate.x, _x + 53);
      expect(regenerate.y, _y + 626);
      expect(regenerate.width, 260);
      expect(regenerate.height, 40);
      expect(regenerate.label, '重新生成二维码');

      final skip = sink.hits[3];
      expect(skip.x, _x + 53);
      expect(skip.y, _y + 709);
      expect(skip.width, 350);
      expect(skip.height, 45);
      expect(skip.label, '本轮跳过账号验证');

      final images = sink.of('image');
      expect(images.length, 1);
      expect(images[0].args[0], 'raster-key');
      expect(images[0].args[1], _x + _w / 2 - 120);
      expect(images[0].args[2], _y + 260);
      expect(images[0].args[3], 240);
      expect(images[0].args[4], 240);

      final limited = sink.of('limited');
      expect(limited.length, 1);
      expect(limited[0].args[0], '请用网易云音乐扫描并确认登录');
      expect(limited[0].args[1], _x + 53);
      expect(limited[0].args[2], _y + 600);
      expect(limited[0].args[3], 15);
      expect(limited[0].args[4], _w - 106);

      final footer = sink.callsWithText(loginFooterCredentialNotice);
      expect(footer.length, 1);
      expect(footer[0].args[1], _x + 53);
      expect(footer[0].args[2], _y + 785);
      expect(footer[0].args[3], 11);
    });

    test('phone arm drops the whole QR footer and shows three labels', () {
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginMethod: loginMethodPhone,
          loginStatus: '正在发送短信验证码…',
        ),
      );

      expect(sink.hasAction('music:qr'), isFalse);
      expect(sink.of('image'), isEmpty);

      final number = sink.callsWithText(loginPhoneNumberLabel);
      expect(number.length, 1);
      expect(number[0].args[1], _x + 53);
      expect(number[0].args[2], _y + 278);
      expect(number[0].args[3], 14);

      final code = sink.callsWithText(loginSmsCodeLabel);
      expect(code.length, 1);
      expect(code[0].args[1], _x + 53);
      expect(code[0].args[2], _y + 391);
      expect(code[0].args[3], 14);

      final hint = sink.callsWithText(loginPhoneSubmitHint);
      expect(hint.length, 1);
      expect(hint[0].args[1], _x + 53);
      expect(hint[0].args[2], _y + 532);
      expect(hint[0].args[3], 12);

      expect(sink.actions, <String>[
        'music:login-method:qr',
        'music:login-method:phone',
        'close-modal',
      ]);
    });

    test('kugou stacks editions and keeps the QR footer', () {
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderKugou,
          kugouEdition: loginKugouEditionStandard,
          loginPhase: LoginPhase.waiting,
          qr: 'raster-key',
        ),
      );

      expect(sink.actions, <String>[
        'music:kugou-edition:standard',
        'music:kugou-edition:lite',
        'music:qr',
        'close-modal',
      ]);
      expect(sink.hits[0].label, '✓ 酷狗标准版');
      expect(sink.hits[0].x, _x + 53);
      expect(sink.hits[0].y, _y + 207);
      expect(sink.hits[0].width, 180);
      expect(sink.hits[0].height, 35);
      expect(sink.hits[1].label, '酷狗概念版');
      expect(sink.hits[1].x, _x + 53 + 190);
      expect(sink.hits[1].y, _y + 207);
      expect(
        sink.hits.any((h) => h.action.startsWith('music:login-method:')),
        isFalse,
      );
      expect(sink.callsWithText('短信验证码'), isEmpty);
    });

    test('the selected edition carries the check prefix', () {
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderKugou,
          kugouEdition: loginKugouEditionLite,
        ),
      );
      expect(sink.hits[0].label, '酷狗标准版');
      expect(sink.hits[1].label, '✓ 酷狗概念版');
      expect(loginKugouEditionSelectedPrefix, '✓ ');
    });

    test('the qq paragraph wraps at width - 106 with size 13', () {
      final glyphs = _FakeGlyphs(lines: <String>['line one', 'line two']);
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderQq,
          loginMethod: loginMethodQr,
          loginPhase: LoginPhase.waiting,
        ),
        glyphs: glyphs,
      );

      expect(glyphs.wrapCalls.length, 1);
      expect(glyphs.wrapCalls[0][0], loginQqDeviceHint);
      expect(glyphs.wrapCalls[0][1], _w - 106);
      expect(glyphs.wrapCalls[0][2], 13);

      final first = sink.callsWithText('line one');
      final second = sink.callsWithText('line two');
      expect(first.length, 1);
      expect(first[0].args[1], _x + 53);
      expect(first[0].args[2], _y + 520);
      expect(first[0].args[3], 13);
      expect(second.length, 1);
      expect(second[0].args[2], _y + 520 + 18);
    });

    test('a non-qq provider never wraps the qq paragraph', () {
      final glyphs = _FakeGlyphs();
      _render(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginPhase: LoginPhase.waiting,
        ),
        glyphs: glyphs,
      );
      expect(glyphs.wrapCalls, isEmpty);
    });
  });

  group('six phase differences', () {
    LoginPanelSnapshot snapshot(LoginPhase phase, {int cooldown = 0}) =>
        LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginPhase: phase,
          cooldownDeadlineMs: cooldown,
        );

    test('idle regenerates', () {
      final sink = _render(snapshot(LoginPhase.idle));
      expect(sink.hasAction('music:qr'), isTrue);
      expect(sink.callsWithText(loginProcessingLabel), isEmpty);
    });

    test('preparing shows the processing line and no button', () {
      final sink = _render(snapshot(LoginPhase.preparing));
      expect(sink.hasAction('music:qr'), isFalse);
      final line = sink.callsWithText(loginProcessingLabel);
      expect(line.length, 1);
      expect(line[0].args[1], _x + 53);
      expect(line[0].args[2], _y + 636);
      expect(line[0].args[3], 15);
    });

    test('waiting regenerates', () {
      final sink = _render(snapshot(LoginPhase.waiting));
      expect(sink.hasAction('music:qr'), isTrue);
    });

    test('confirming shows the processing line', () {
      final sink = _render(snapshot(LoginPhase.confirming));
      expect(sink.hasAction('music:qr'), isFalse);
      expect(sink.callsWithText(loginProcessingLabel).length, 1);
    });

    test('failed with a cooldown shows the countdown', () {
      final sink = _render(snapshot(LoginPhase.failed, cooldown: 5000));
      expect(sink.hasAction('music:qr'), isFalse);
      final line = sink.callsWithText('请等待 5 秒后重新生成');
      expect(line.length, 1);
      expect(line[0].args[2], _y + 636);
      expect(sink.callsWithText(loginProcessingLabel), isEmpty);
    });

    test('failed without a cooldown regenerates again', () {
      final sink = _render(snapshot(LoginPhase.failed));
      expect(sink.hasAction('music:qr'), isTrue);
    });

    test('complete regenerates again', () {
      final sink = _render(snapshot(LoginPhase.complete));
      expect(sink.hasAction('music:qr'), isTrue);
    });

    test('loginRegenerateState mirrors canRegenerateLogin', () {
      expect(
        loginRegenerateState(snapshot(LoginPhase.idle), 0),
        LoginRegenerateState.regenerateButton,
      );
      expect(
        loginRegenerateState(snapshot(LoginPhase.preparing), 0),
        LoginRegenerateState.processing,
      );
      expect(
        loginRegenerateState(snapshot(LoginPhase.confirming), 0),
        LoginRegenerateState.processing,
      );
      expect(
        loginRegenerateState(snapshot(LoginPhase.failed, cooldown: 1), 0),
        LoginRegenerateState.waitCountdown,
      );
    });
  });

  group('countdown and cooldown', () {
    test('ceil seconds rounds any positive remainder up to one second', () {
      expect(loginCeilSeconds(0), 0);
      expect(loginCeilSeconds(-1), 0);
      expect(loginCeilSeconds(-1000), 0);
      expect(loginCeilSeconds(1), 1);
      expect(loginCeilSeconds(999), 1);
      expect(loginCeilSeconds(1000), 1);
      expect(loginCeilSeconds(1001), 2);
      expect(loginCeilSeconds(60000), 60);
      expect(loginCeilSeconds(300000), 300);
    });

    test('the countdown boundary values 0/1/60/300 render as expected', () {
      const now = 1000000;
      LoginPanelSnapshot at(int remaining) => LoginPanelSnapshot(
            provider: loginProviderNetease,
            loginPhase: LoginPhase.failed,
            cooldownDeadlineMs: now + remaining,
          );

      expect(at(0).loginRetrySeconds(now), 0);
      expect(at(0).canRegenerateLogin(now), isTrue);
      expect(at(1).loginRetrySeconds(now), 1);
      expect(at(1).canRegenerateLogin(now), isFalse);
      expect(at(60000).loginRetrySeconds(now), 60);
      expect(at(300000).loginRetrySeconds(now), 300);

      expect(_render(at(1), nowMs: now).callsWithText('请等待 1 秒后重新生成').length, 1);
      expect(_render(at(60000), nowMs: now).callsWithText('请等待 60 秒后重新生成').length, 1);
      expect(_render(at(300000), nowMs: now).callsWithText('请等待 300 秒后重新生成').length, 1);
    });

    test('sms wall clock is 60 s and rounds the same way', () {
      expect(loginSmsResendIntervalMs, 60000);
      const now = 500000;
      final snapshot = LoginPanelSnapshot(
        provider: loginProviderNetease,
        loginMethod: loginMethodPhone,
        smsRetryAtMs: now + loginSmsResendIntervalMs,
      );
      expect(snapshot.smsRetrySeconds(now), 60);
      expect(snapshot.smsRetrySeconds(now + 30000), 30);
      expect(snapshot.smsRetrySeconds(now + 60000), 0);
      expect(snapshot.smsRetrySeconds(now + 60001), 0);
    });

    test('canRegenerateLogin is false only while mid-flight or cooling', () {
      LoginPanelSnapshot state(LoginPhase phase, {int cooldown = 0}) =>
          LoginPanelSnapshot(
            provider: loginProviderNetease,
            loginPhase: phase,
            cooldownDeadlineMs: cooldown,
          );

      expect(state(LoginPhase.idle).canRegenerateLogin(0), isTrue);
      expect(state(LoginPhase.waiting).canRegenerateLogin(0), isTrue);
      expect(state(LoginPhase.complete).canRegenerateLogin(0), isTrue);
      expect(state(LoginPhase.failed).canRegenerateLogin(0), isTrue);
      expect(state(LoginPhase.preparing).canRegenerateLogin(0), isFalse);
      expect(state(LoginPhase.confirming).canRegenerateLogin(0), isFalse);
      expect(state(LoginPhase.failed, cooldown: 1).canRegenerateLogin(0), isFalse);
      expect(
        state(LoginPhase.preparing, cooldown: -5).canRegenerateLogin(0),
        isFalse,
      );
    });
  });

  group('qr polling and the qq cancel barrier', () {
    test('poll cadence and budget match the Qt literals', () {
      expect(loginQrPollIntervalMs, 1000);
      expect(loginQrPollTimeoutCount, 300);
      expect(loginQrPollTimedOut(0), isFalse);
      expect(loginQrPollTimedOut(299), isFalse);
      expect(loginQrPollTimedOut(300), isTrue);
      expect(loginQrPollTimedOut(301), isTrue);
    });

    test('800/801/802/803 map to their branches', () {
      expect(loginQrCheckOutcome(800), LoginQrCheckOutcome.failed);
      expect(loginQrCheckOutcome(801), LoginQrCheckOutcome.keepPolling);
      expect(loginQrCheckOutcome(802), LoginQrCheckOutcome.scannerConfirmed);
      expect(loginQrCheckOutcome(803), LoginQrCheckOutcome.authorized);
      expect(loginQrCheckOutcome(999), LoginQrCheckOutcome.keepPolling);
    });

    test('an absent code defaults to 800 like Qt toInt(800)', () {
      expect(loginQrCheckOutcome(null), LoginQrCheckOutcome.failed);
    });

    test('the 800 copy depends on the provider', () {
      expect(loginQrInvalidMessage(loginProviderQq), '二维码会话已失效或登录失败，请重新生成');
      expect(loginQrInvalidMessage(loginProviderNetease), '二维码已过期，请重新生成');
      expect(loginQrInvalidMessage(loginProviderKugou), '二维码已过期，请重新生成');
    });

    test('the cancel barrier is qq-only and keeps its path', () {
      expect(LoginCancelBarrier.requestPath, '/login/qr/cancel');
      expect(
        const LoginCancelBarrier(
          provider: loginProviderQq,
          previousQrKey: 'abc',
        ).required,
        isTrue,
      );
      expect(
        const LoginCancelBarrier(
          provider: loginProviderQq,
          previousQrKey: '',
        ).required,
        isFalse,
      );
      for (final provider in <String>[
        loginProviderNetease,
        loginProviderKugou,
        loginProviderLocal,
        loginProviderSiren,
      ]) {
        expect(
          LoginCancelBarrier(provider: provider, previousQrKey: 'abc').required,
          isFalse,
        );
      }
    });
  });

  group('hits, actions and escape paths', () {
    test('a hit serialises the six fields in wire order and never fixed', () {
      const hit = LoginPanelHit(
        x: 1,
        y: 2,
        width: 3,
        height: 4,
        action: 'music:login-method:qr',
        label: 'label',
      );
      final json = hit.toJson();
      expect(
        json.keys.toList(),
        <String>['x', 'y', 'width', 'height', 'action', 'label'],
      );
      expect(json.containsKey('fixed'), isFalse);
      expect(json['x'], 1);
      expect(json['label'], 'label');
    });

    test('a null label falls back to the action', () {
      const hit = LoginPanelHit(
        x: 0,
        y: 0,
        width: 0,
        height: 0,
        action: 'close-modal',
      );
      expect(hit.announcedLabel, 'close-modal');
      expect(hit.toJson()['label'], 'close-modal');
    });

    test('the skip control and Escape both close the modal', () {
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginPhase: LoginPhase.waiting,
        ),
      );
      final skip = sink.hits.last;
      expect(skip.action, 'close-modal');
      expect(skip.label, '本轮跳过账号验证');
      expect(LoginPhoneForm.escapeAction, 'close-modal');
      expect(loginSkipAction, 'close-modal');
    });

    test('buttons are emitted with the modalControls flag set', () {
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginPhase: LoginPhase.waiting,
        ),
      );
      for (final call in sink.of('button')) {
        expect(call.args[8], isTrue);
      }
      expect(sink.of('button').length, sink.hits.length);
    });

    test('an empty QR key draws no image call', () {
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginPhase: LoginPhase.idle,
        ),
      );
      expect(sink.of('image'), isEmpty);
    });
  });

  group('phone form contract', () {
    test('field limits and labels match Overlay.qml', () {
      expect(LoginPhoneForm.phoneMaxLength, 11);
      expect(LoginPhoneForm.captchaMaxLength, 8);
      expect(LoginPhoneForm.phoneAccessibleName, '手机号码');
      expect(LoginPhoneForm.captchaAccessibleName, '短信验证码');
      expect(LoginPhoneForm.sendAccessibleName, '发送短信验证码');
      expect(LoginPhoneForm.submitAccessibleName, '提交表单');
      expect(LoginPhoneForm.sendLabel, '发送验证码');
      expect(LoginPhoneForm.sendCountdownLabel(9), '9 秒后重发');
      expect(LoginPhoneForm.submitLabel, '登录 →');
    });

    test('sendEnabled needs idle, no cooldown and exactly 11 characters', () {
      expect(
        LoginPhoneForm.sendEnabled(
          loginBusy: false,
          smsRetrySeconds: 0,
          phoneLength: 11,
        ),
        isTrue,
      );
      expect(
        LoginPhoneForm.sendEnabled(
          loginBusy: false,
          smsRetrySeconds: 0,
          phoneLength: 10,
        ),
        isFalse,
      );
      expect(
        LoginPhoneForm.sendEnabled(
          loginBusy: false,
          smsRetrySeconds: 1,
          phoneLength: 11,
        ),
        isFalse,
      );
      expect(
        LoginPhoneForm.sendEnabled(
          loginBusy: true,
          smsRetrySeconds: 0,
          phoneLength: 11,
        ),
        isFalse,
      );
    });

    test('submit is gated on loginBusy alone', () {
      expect(LoginPhoneForm.submitEnabled(loginBusy: false), isTrue);
      expect(LoginPhoneForm.submitEnabled(loginBusy: true), isFalse);
      expect(LoginPhoneForm.canSubmit(loginBusy: false), isTrue);
      expect(LoginPhoneForm.canSubmit(loginBusy: true), isFalse);
    });

    test('phone and captcha shapes match the account layer', () {
      expect(LoginPhoneForm.validPhone('13800138000'), isTrue);
      expect(LoginPhoneForm.validPhone(' 13800138000 '), isTrue);
      expect(LoginPhoneForm.validPhone('1380013800'), isFalse);
      expect(LoginPhoneForm.validPhone('23800138000'), isFalse);
      expect(LoginPhoneForm.validPhone('1380013800a'), isFalse);
      expect(LoginPhoneForm.validCaptcha('1234'), isTrue);
      expect(LoginPhoneForm.validCaptcha('12345678'), isTrue);
      expect(LoginPhoneForm.validCaptcha('123'), isFalse);
      expect(LoginPhoneForm.validCaptcha('123456789'), isFalse);
      expect(LoginPhoneForm.validCaptcha('12a4'), isFalse);
    });
  });

  group('copy, provider names and phases', () {
    test('provider names follow MusicApi::providerName', () {
      expect(loginProviderName(loginProviderLocal), '本地音乐');
      expect(loginProviderName(loginProviderQq), 'QQ 音乐');
      expect(loginProviderName(loginProviderKugou), '酷狗音乐');
      expect(
        loginProviderName(loginProviderKugou, kugouEdition: loginKugouEditionLite),
        '酷狗概念版',
      );
      expect(loginProviderName(loginProviderSiren), '塞壬唱片');
      expect(loginProviderName(loginProviderNetease), '网易云音乐');
      expect(loginProviderName('unknown'), '网易云音乐');
    });

    test('modal titles and subtitles match the host strings', () {
      expect(loginModalTitle(loginProviderQq), 'QQ MUSIC LOGIN');
      expect(loginModalTitle(loginProviderKugou), 'KUGOU LOGIN');
      expect(
        loginModalTitle(loginProviderKugou, kugouEdition: loginKugouEditionLite),
        'KUGOU CONCEPT LOGIN',
      );
      expect(loginModalTitle(loginProviderNetease), 'NETEASE LOGIN');
      expect(
        loginModalSubtitle(loginProviderKugou),
        '使用对应版本酷狗 App 扫码；搜索与个人音乐需要登录',
      );
      expect(loginModalSubtitle(loginProviderQq), '可选登录，公开搜索不需要账号');
    });

    test('waiting and complete status copy match MusicAccount', () {
      expect(
        loginWaitingStatus(
          provider: loginProviderQq,
          loginMethod: loginMethodWechat,
          providerName: 'QQ 音乐',
        ),
        '请用微信扫描并确认登录',
      );
      expect(
        loginWaitingStatus(
          provider: loginProviderQq,
          loginMethod: loginMethodQr,
          providerName: 'QQ 音乐',
        ),
        '请用手机 QQ 扫描并确认登录',
      );
      expect(
        loginWaitingStatus(
          provider: loginProviderNetease,
          loginMethod: loginMethodQr,
          providerName: '网易云音乐',
        ),
        '请用网易云音乐扫描并确认登录',
      );
      expect(loginCompleteStatus('阿米娅'), '已登录：阿米娅');
      expect(loginPreparingStatus, '准备二维码…');
      expect(loginConfirmingStatus, '已扫描，请在手机上确认');
    });

    test('the six phases round trip and stay six', () {
      expect(LoginPhase.values.length, 6);
      expect(LoginPhase.fromWire('idle'), LoginPhase.idle);
      expect(LoginPhase.fromWire('preparing'), LoginPhase.preparing);
      expect(LoginPhase.fromWire('waiting'), LoginPhase.waiting);
      expect(LoginPhase.fromWire('confirming'), LoginPhase.confirming);
      expect(LoginPhase.fromWire('failed'), LoginPhase.failed);
      expect(LoginPhase.fromWire('complete'), LoginPhase.complete);
      expect(LoginPhase.fromWire('wat'), isNull);
      expect(LoginPhase.confirming.wire, 'confirming');
    });

    test('qrBranch covers exactly qr and wechat', () {
      expect(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginMethod: loginMethodQr,
        ).qrBranch,
        isTrue,
      );
      expect(
        const LoginPanelSnapshot(
          provider: loginProviderQq,
          loginMethod: loginMethodWechat,
        ).qrBranch,
        isTrue,
      );
      expect(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginMethod: loginMethodPhone,
        ).qrBranch,
        isFalse,
      );
    });
  });

  group('portrait layout is a new surface', () {
    test('landscape layout keeps the Qt literals', () {
      final layout = loginPanelLayout(x: _x, y: _y, width: _w);
      expect(layout.portrait, isFalse);
      expect(layout.contentX, _x + 53);
      expect(layout.contentWidth, _w - 106);
      expect(layout.methodRowY, _y + 207);
      expect(layout.methodPillWidth, 140);
      expect(layout.methodPillStep, 145);
      expect(layout.editionPillWidth, 180);
      expect(layout.editionPillStep, 190);
      expect(layout.qrX, _x + _w / 2 - 120);
      expect(layout.qrY, _y + 260);
      expect(layout.qrSize, 240);
      expect(layout.hintY, _y + 520);
      expect(layout.hintLineHeight, 18);
      expect(layout.regenerateY, _y + 626);
      expect(layout.countdownY, _y + 636);
      expect(layout.statusY, _y + 600);
      expect(layout.skipY, _y + 709);
      expect(layout.footerY, _y + 785);
      expect(layout.phoneLabelY, <double>[_y + 278, _y + 391, _y + 532]);
      expect(layout.methodButtonX(1), _x + 53 + 145);
      expect(layout.editionButtonX(1), _x + 53 + 190);
      expect(layout.editionButtonY(1), _y + 207);
    });

    test('portrait layout flows and is marked as new', () {
      final layout = loginPanelLayout(
        x: _x,
        y: _y,
        width: 400,
        portrait: true,
        methodCount: 2,
        qrBranch: true,
        hintLineCount: 3,
      );
      expect(layout.portrait, isTrue);
      expect(layout.contentX, _x + loginPortraitInset);
      expect(layout.contentWidth, 400 - loginPortraitInset * 2);
      expect(
        layout.methodPillWidth,
        (400 - loginPortraitInset * 2 - loginPortraitRowGap) / 2,
      );
      expect(layout.methodHeight, loginPortraitPillHeight);
      expect(layout.qrSize, 240);
      expect(layout.qrX, _x + (400 - 240) / 2);
      expect(layout.hintWidth, layout.contentWidth);
      expect(layout.regenerateX, layout.contentX);
      expect(layout.regenerateWidth, layout.contentWidth);
      expect(layout.regenerateHeight, loginPortraitActionHeight);
      expect(layout.countdownY, layout.regenerateY + 10);
      expect(layout.statusX, layout.contentX);
      expect(layout.skipX, layout.contentX);
      expect(layout.skipWidth, layout.contentWidth);
      expect(layout.skipHeight, loginPortraitSkipHeight);
      expect(layout.footerY, layout.skipY + 76);
      expect(layout.statusY >= layout.regenerateY + loginPortraitActionHeight, isTrue);
    });

    test('portrait editions stack vertically', () {
      final layout = loginPanelLayout(
        x: _x,
        y: _y,
        width: 400,
        portrait: true,
        kugou: true,
        methodCount: 0,
      );
      expect(layout.editionStacked, isTrue);
      expect(layout.editionButtonX(0), layout.contentX);
      expect(layout.editionButtonX(1), layout.contentX);
      expect(layout.editionButtonY(0), layout.methodRowY);
      expect(
        layout.editionButtonY(1),
        layout.methodRowY + loginPortraitPillHeight + loginPortraitRowGap,
      );
      expect(layout.editionPillWidth, layout.contentWidth);
    });

    test('portrait differs from landscape on the same frame', () {
      final landscape = loginPanelLayout(x: _x, y: _y, width: 400);
      final portrait = loginPanelLayout(x: _x, y: _y, width: 400, portrait: true);
      expect(portrait.qrY, isNot(landscape.qrY));
      expect(portrait.skipX, isNot(landscape.skipX));
      expect(portrait.skipWidth, isNot(landscape.skipWidth));
    });

    test('a portrait render still emits an ordered hit table', () {
      final sink = _render(
        const LoginPanelSnapshot(
          provider: loginProviderNetease,
          loginPhase: LoginPhase.waiting,
        ),
        portrait: true,
      );
      expect(sink.actions, <String>[
        'music:login-method:qr',
        'music:login-method:phone',
        'music:qr',
        'close-modal',
      ]);
      expect(sink.hits[0].x, _x + loginPortraitInset);
      expect(sink.hits[0].y, _y + 186);
      expect(sink.hits[0].height, loginPortraitPillHeight);
    });

    test('the portrait qq paragraph wraps at the portrait content width', () {
      final glyphs = _FakeGlyphs();
      _render(
        const LoginPanelSnapshot(
          provider: loginProviderQq,
          loginPhase: LoginPhase.waiting,
        ),
        portrait: true,
        width: 400,
        glyphs: glyphs,
      );
      expect(glyphs.wrapCalls.length, 1);
      expect(glyphs.wrapCalls[0][1], 400 - loginPortraitInset * 2);
    });
  });
}
