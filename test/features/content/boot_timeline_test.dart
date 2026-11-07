import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/features/content/startup/boot_timeline.dart';

void main() {
  const timeline = BootTimeline();

  group('BootTimeline 采样', () {
    test('内部时间 = 界面时间 + 5 秒，25 fps 取整', () {
      final sample = timeline.sample(0);
      expect(sample.t, 5);
      expect(sample.frame, 125);
      expect(sample.phase, BootPhase.access);
    });

    test('负数时间不会越界，仍处于 access 起始帧', () {
      final sample = timeline.sample(-5);
      expect(sample.t, 0);
      expect(sample.frame, 0);
      expect(sample.access, isEmpty);
      expect(sample.accessOpacity, 0);
      expect(sample.finished, isFalse);
    });

    test('五段相位边界与 Qt 阈值一致', () {
      expect(timeline.sample(4.1199).phase, BootPhase.access);
      expect(timeline.sample(4.12).phase, BootPhase.logo);
      expect(timeline.sample(6.1199).phase, BootPhase.logo);
      expect(timeline.sample(6.12).phase, BootPhase.auth);
      expect(timeline.sample(14.4799).phase, BootPhase.auth);
      expect(timeline.sample(14.48).phase, BootPhase.scan);
      expect(timeline.sample(17.7599).phase, BootPhase.scan);
      expect(timeline.sample(17.76).phase, BootPhase.welcome);
    });

    test('总时长 26.92 秒后 finished 且背景归零', () {
      final before = timeline.sample(21.9199);
      expect(before.finished, isFalse);
      expect(before.backgroundOpacity, 1);

      final done = timeline.sample(BootTimeline.totalSeconds - 5);
      expect(done.finished, isTrue);
      expect(done.backgroundOpacity, 0);
      expect(done.welcomeVisible, isFalse);
      expect(done.exit, 1);
      expect(done.white, 1);
    });
  });

  group('access 段', () {
    test('170 帧前不显示，之后按计数表逐段露出', () {
      expect(timeline.sample(169 / 25 - 5).access, isEmpty);
      expect(timeline.sample(170 / 25 - 5).access, 'A');
      expect(timeline.sample(171 / 25 - 5).access, 'A');
      expect(timeline.sample(172 / 25 - 5).access, 'ACC');
      expect(timeline.sample(190 / 25 - 5).access, 'ACCESS PERMISSION REQUIRED');
    });

    test('透明度只在 170..226 帧出现，226 帧淡出到 0.25', () {
      expect(timeline.sample(170 / 25 - 5).accessOpacity, 1);
      expect(timeline.sample(225 / 25 - 5).accessOpacity, 1);
      expect(timeline.sample(226 / 25 - 5).accessOpacity, 0.25);
      expect(timeline.sample(227 / 25 - 5).accessOpacity, 0);
    });
  });

  group('logo 与 auth 段', () {
    test('logo 在 9.16 秒后可见，字母逐字打出', () {
      expect(timeline.sample(9.12 - 5).logoOpacity, 0);
      expect(timeline.sample(9.16 - 5).logoOpacity, 1);
      expect(timeline.sample(231 / 25 - 5).logoLetters, isEmpty);
      expect(timeline.sample(232 / 25 - 5).logoLetters, 'R');
      expect(timeline.sample(255 / 25 - 5).logoLetters, 'RHINE·LAB');
    });

    test('auth 文案按帧切换并在 320 帧补冒号', () {
      expect(timeline.sample(281 / 25 - 5).auth, isEmpty);
      expect(timeline.sample(282 / 25 - 5).auth, 'I');
      expect(timeline.sample(281 / 25 - 5).authOpacity, 1);
      expect(timeline.sample(280 / 25 - 5).authOpacity, 0);
      expect(timeline.sample(319 / 25 - 5).auth, 'ID CONFIRMED');
      expect(timeline.sample(320 / 25 - 5).auth, 'ID CONFIRMED : ');
      expect(timeline.sample(362 / 25 - 5).auth, 'ID CONFIRMED : ');
      expect(timeline.sample(363 / 25 - 5).auth, isEmpty);
      expect(timeline.sample(367 / 25 - 5).auth, 'R');
      expect(timeline.sample(420 / 25 - 5).auth, 'REQUEST RECEIVED');
    });

    test('START PROCESSING 逐字、补点并在故障帧被替换', () {
      expect(timeline.sample(421 / 25 - 5).auth, isEmpty);
      expect(timeline.sample(423 / 25 - 5).auth, 'S');
      expect(timeline.sample(440 / 25 - 5).auth, 'START PROCESSING');
      expect(timeline.sample(448 / 25 - 5).auth, 'START PROCESSING');
      expect(timeline.sample(449 / 25 - 5).auth, 'START PROCESSING.');
      expect(timeline.sample(453 / 25 - 5).auth, 'START PROCESSING..');
      expect(timeline.sample(457 / 25 - 5).auth, 'START PROCESSING...');
      final glitch = timeline.sample(479 / 25 - 5).auth;
      expect(glitch, endsWith('SING...'));
      expect(glitch.trimLeft(), 'SING...');
      expect(timeline.sample(484 / 25 - 5).auth, 'START PROCESSING...');
      expect(timeline.sample(486 / 25 - 5).auth.trimLeft(), 'SING...');
      expect(timeline.sample(487 / 25 - 5).authOpacity, 0);
    });

    test('POWERED BY RHINE LAB 只暴露已打出的字母数', () {
      expect(timeline.sample(278 / 25 - 5).poweredLetters, 0);
      expect(timeline.sample(279 / 25 - 5).poweredLetters, 1);
      expect(timeline.sample(295 / 25 - 5).poweredLetters, 20);
    });
  });

  group('scan 与 welcome 段', () {
    test('扫描环按 boot-tracks 曲线渐显，故障帧放大', () {
      expect(timeline.sample(487 / 25 - 5).ringOpacity, closeTo(0, 1e-9));
      expect(timeline.sample(490 / 25 - 5).ringOpacity, closeTo(0.6, 1e-9));
      expect(timeline.sample(493 / 25 - 5).ringOpacity, closeTo(1, 1e-9));
      expect(timeline.sample(525 / 25 - 5).ringScale, 1.94);
      expect(timeline.sample(525 / 25 - 5).ringOpacity, 0.32);
      expect(timeline.sample(527 / 25 - 5).ringScale, 1);
      expect(timeline.sample(527 / 25 - 5).ringOpacity, closeTo(1, 1e-9));
      expect(timeline.sample(528 / 25 - 5).ringBlur, 2.2);
    });

    test('权限文案渐入后按轨迹淡出，21.84 秒后出现装饰线', () {
      expect(timeline.sample(19.48 - 5).permissionOpacity, closeTo(0, 1e-9));
      expect(timeline.sample(19.68 - 5).permissionOpacity, closeTo(0.5, 0.01));
      expect(timeline.sample(21.8 - 5).permissionOpacity, closeTo(1, 1e-9));
      expect(timeline.sample(546 / 25 - 5).permissionOpacity, closeTo(0.4, 1e-9));
      expect(timeline.sample(549 / 25 - 5).permissionOpacity, closeTo(0.1, 1e-9));
      expect(timeline.sample(551 / 25 - 5).permissionOpacity, closeTo(0, 1e-9));
      expect(timeline.sample(21.83 - 5).ornament, isFalse);
      expect(timeline.sample(21.84 - 5).ornament, isTrue);
    });

    test('welcome 白闪序列与 company 显隐帧', () {
      final frame569 = timeline.sample(569 / 25 - 5);
      expect(frame569.welcomeVisible, isTrue);
      expect(frame569.welcomePanel, 1);
      expect(frame569.welcomeInk, 0);
      expect(timeline.sample(570 / 25 - 5).welcomePanel, 0);
      expect(timeline.sample(571 / 25 - 5).welcomePanel, 0.28);
      expect(timeline.sample(572 / 25 - 5).welcomeInk, 1);

      expect(timeline.sample(587 / 25 - 5).companyVisible, isFalse);
      expect(timeline.sample(588 / 25 - 5).companyVisible, isTrue);
      expect(timeline.sample(590 / 25 - 5).companyVisible, isFalse);
      expect(timeline.sample(592 / 25 - 5).companyVisible, isTrue);
      expect(timeline.sample(594 / 25 - 5).companyMask, isTrue);
      expect(timeline.sample(596 / 25 - 5).companyMask, isFalse);

      expect(timeline.sample(625 / 25 - 5).databaseVisible, isFalse);
      expect(timeline.sample(626 / 25 - 5).databaseVisible, isTrue);
      expect(timeline.sample(628 / 25 - 5).databaseVisible, isFalse);
      expect(timeline.sample(631 / 25 - 5).databaseVisible, isFalse);
      expect(timeline.sample(632 / 25 - 5).databaseVisible, isTrue);
    });

    test('退出缩放、透明度与模糊按 smoothstep 计算', () {
      expect(timeline.sample(26.56 - 5).exit, closeTo(0, 1e-9));
      expect(timeline.sample(26.74 - 5).exit, closeTo(0.5, 0.0001));
      final done = timeline.sample(26.92 - 5);
      expect(done.exit, 1);
      expect(done.welcomeScale, closeTo(0.54, 0.0001));
      expect(done.welcomeOpacity, 0);
      expect(done.exitBlur, 8);
      expect(timeline.sample(26.16 - 5).white, closeTo(0, 1e-9));
      expect(timeline.sample(26.88 - 5).white, 1);
      expect(
        timeline.sample(588 / 25 - 5).highlight,
        closeTo(4 / 410, 1e-9),
      );
      expect(
        timeline.sample(589 / 25 - 5).highlight,
        closeTo(39 / 410, 1e-9),
      );
      expect(
        timeline.sample(592 / 25 - 5).highlight,
        closeTo(225 / 410, 1e-9),
      );
      expect(timeline.sample(611 / 25 - 5).highlight, closeTo(1, 1e-9));
    });
  });
}
