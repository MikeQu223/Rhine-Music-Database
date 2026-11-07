/// 初始化动画时间轴：逐帧采样，替代运行时执行动画脚本。
///
/// 数值与相位来自 Qt/src/BootTimeline.cpp 的 sample()：25 fps、+5 秒偏移、
/// access/logo/auth/scan/welcome 五段与退出白场。M5 只负责复刻这段 2D 开场，
/// 不接入主视觉 3D（M0.5 未过，V-23 保持 pending）。
library;

import 'dart:math' as math;

/// 开场阶段；与 Qt sample() 的 step 字段一致。
enum BootPhase { access, logo, auth, scan, welcome }

/// 单帧采样结果。字段命名保持与 Qt JSON 一致，方便逐项对照。
class BootSample {
  const BootSample({
    required this.t,
    required this.frame,
    required this.phase,
    required this.auth,
    required this.access,
    required this.accessOpacity,
    required this.logoOpacity,
    required this.logoLetters,
    required this.authOpacity,
    required this.poweredLetters,
    required this.scanVisible,
    required this.ringScale,
    required this.ringOpacity,
    required this.ringBlur,
    required this.permissionOpacity,
    required this.ornament,
    required this.welcomeVisible,
    required this.welcomePanel,
    required this.welcomeInk,
    required this.companyVisible,
    required this.companyMask,
    required this.welcomeLogo,
    required this.welcomeScale,
    required this.welcomeOpacity,
    required this.exitBlur,
    required this.exit,
    required this.backgroundOpacity,
    required this.white,
    required this.highlight,
    required this.databaseVisible,
    required this.finished,
  });

  final double t;
  final int frame;
  final BootPhase phase;
  final String auth;
  final String access;
  final double accessOpacity;
  final double logoOpacity;
  final String logoLetters;
  final double authOpacity;
  final int poweredLetters;
  final bool scanVisible;
  final double ringScale;
  final double ringOpacity;
  final double ringBlur;
  final double permissionOpacity;
  final bool ornament;
  final bool welcomeVisible;
  final double welcomePanel;
  final double welcomeInk;
  final bool companyVisible;
  final bool companyMask;
  final bool welcomeLogo;
  final double welcomeScale;
  final double welcomeOpacity;
  final double exitBlur;
  final double exit;
  final double backgroundOpacity;
  final double white;
  final double highlight;
  final bool databaseVisible;
  final bool finished;
}

class BootTimeline {
  const BootTimeline();

  /// 26.92s 后画面完成退出；之后应交给主界面。
  static const double totalSeconds = 26.92;

  /// 动画以 25 fps 采样；appTime 为界面计时，内部加 5 秒与 Qt 对齐。
  BootSample sample(double appTime) {
    final time = appTime + 5;
    final frame = (time * 25 + 0.00001).floor();

    final BootPhase phase;
    if (time < 9.12) {
      phase = BootPhase.access;
    } else if (time < 11.12) {
      phase = BootPhase.logo;
    } else if (time < 19.48) {
      phase = BootPhase.auth;
    } else if (time < 22.76) {
      phase = BootPhase.scan;
    } else {
      phase = BootPhase.welcome;
    }

    final String auth;
    if (frame < 363) {
      var text = _typed('ID CONFIRMED', frame, 282, 295);
      if (frame >= 320) {
        text += ' : ';
      }
      auth = text;
    } else if (frame < 421) {
      auth = _typed('REQUEST RECEIVED', frame, 367, 389);
    } else {
      var text = _typed('START PROCESSING', frame, 423, 440);
      if (frame >= 449) {
        final dots = math.min(3, 1 + (frame - 449) ~/ 4);
        text += List<String>.filled(dots, '.').join();
      }
      if (_at(frame, const <int>[479, 485, 486])) {
        text = '              SING...';
      }
      auth = text;
    }

    const accessCounts = <int>[
      1, 1, 3, 4, 5, 6, 9, 11, 12, 14, 17, 18, 19, 20, 22, 23, 25, 26,
    ];
    const accessText = 'ACCESS PERMISSION REQUIRED';
    final accessLength = frame < 170
        ? 0
        : accessCounts[math.min(17, frame - 170)];
    final access = accessText.substring(0, accessLength);

    final accessOpacity = frame >= 170 && frame < 227
        ? (frame == 226 ? 0.25 : 1.0)
        : 0.0;
    final logoOpacity = time >= 9.16 && time < 19.48 ? 1.0 : 0.0;
    final glitch = _at(frame, const <int>[525, 526, 528, 529]);
    final exit = _ease(_progress(time, 26.56, 26.92));
    final flashIndex = frame - 569;
    const welcomeIntro = <double>[1, 0, 0.28, 0, 1, 0, 0];
    const welcomeInk = <double>[0, 0, 0.2, 1, 0, 0, 0.25];
    final hasFlash = flashIndex >= 0 && flashIndex < 7;
    final exitBlur = 8 * exit;

    return BootSample(
      t: time,
      frame: frame,
      phase: phase,
      auth: auth,
      access: access,
      accessOpacity: accessOpacity,
      logoOpacity: logoOpacity,
      logoLetters: _typed('RHINE·LAB', frame, 232, 255),
      authOpacity: frame >= 281 && frame < 487 ? 1.0 : 0.0,
      poweredLetters: _typed('POWERED BY RHINE LAB', frame, 279, 295).length,
      scanVisible: time >= 19.48 && time < 22.76,
      ringScale: glitch ? 1.94 : 1.0,
      ringOpacity: glitch ? 0.32 : 0.0,
      ringBlur: glitch ? 2.2 : 0.0,
      permissionOpacity: time < 21.8
          ? _progress(time, 19.48, 19.88)
          : 1.0,
      ornament: time >= 21.84,
      welcomeVisible: time >= 22.76 && time < 26.92,
      welcomePanel: hasFlash ? welcomeIntro[flashIndex] : 0.0,
      welcomeInk: hasFlash ? welcomeInk[flashIndex] : 1.0,
      companyVisible: frame >= 588 && !_at(frame, const <int>[590, 591]),
      companyMask: _at(frame, const <int>[594, 595]),
      welcomeLogo: frame >= 588,
      welcomeScale: 1 - 0.46 * exit,
      welcomeOpacity: 1 - math.pow(exit, 3).toDouble(),
      exitBlur: exitBlur,
      exit: exit,
      backgroundOpacity: time < 26.92 ? 1.0 : 0.0,
      white: _ease(_progress(time, 26.16, 26.88)),
      highlight: _progress(time, 23.4, 25.1),
      databaseVisible:
          frame >= 626 && !_at(frame, const <int>[628, 629, 631, 634]),
      finished: time >= 26.92,
    );
  }

  static bool _at(int frame, List<int> values) => values.contains(frame);

  static double _progress(double time, double start, double end) =>
      ((time - start) / (end - start)).clamp(0.0, 1.0);

  /// Qt SceneMotion::ease：smoothstep。
  static double _ease(double value) => value * value * (3 - 2 * value);

  /// 打字机效果：从 start 帧开始，到 end 帧完整显示。
  static String _typed(String text, int frame, int start, int end) {
    if (frame < start || text.isEmpty) {
      return '';
    }
    final count = 1 + ((frame - start) * (text.length - 1)) ~/ (end - start);
    return text.substring(0, math.min(text.length, count));
  }
}
