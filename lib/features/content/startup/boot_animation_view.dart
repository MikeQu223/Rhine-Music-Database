/// 初始化动画视图：CustomPainter 复刻 Qt 开场五段，不使用图片或视频。
///
/// 只播放 2D 时间轴；主视觉 3D 仍属 M0.5/V-23，未接入。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'boot_timeline.dart';

class BootAnimationView extends StatefulWidget {
  const BootAnimationView({
    super.key,
    required this.onFinished,
    this.enabled = true,
    this.reducedMotion = false,
    this.restartToken = 0,
    this.onSkip,
  });

  /// 动画结束或关闭时回调一次，由宿主决定进入主界面。
  final VoidCallback onFinished;

  /// 10-04：关闭时直接跳过，不占用启动时间。
  final bool enabled;

  /// 10-03：减少动效时去掉故障闪烁、缩放与模糊。
  final bool reducedMotion;

  /// 10-04：手动重播；值变化即从头播放。
  final int restartToken;

  final VoidCallback? onSkip;

  @override
  State<BootAnimationView> createState() => _BootAnimationViewState();
}

class _BootAnimationViewState extends State<BootAnimationView>
    with SingleTickerProviderStateMixin {
  static const BootTimeline _timeline = BootTimeline();

  late final AnimationController _controller;
  bool _finishedSent = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: Duration(
        milliseconds: (BootTimeline.totalSeconds * 1000).round(),
      ),
    )..addStatusListener(_onStatus);
    if (widget.enabled) {
      _controller.forward();
    } else {
      _finishAfterFrame();
    }
  }

  @override
  void didUpdateWidget(covariant BootAnimationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.restartToken != oldWidget.restartToken) {
      if (widget.enabled) {
        _finishedSent = false;
        _controller.forward(from: 0);
      } else {
        _controller.stop();
        _finishAfterFrame();
      }
      return;
    }
    if (!oldWidget.enabled && widget.enabled) {
      _finishedSent = false;
      _controller.forward(from: 0);
      return;
    }
    if (oldWidget.enabled && !widget.enabled) {
      _controller.stop();
      _finishAfterFrame();
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _finishAfterFrame();
    }
  }

  void _finishAfterFrame() {
    if (_finishedSent) {
      return;
    }
    _finishedSent = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.onFinished();
      }
    });
  }

  @override
  void dispose() {
    _controller
      ..removeStatusListener(_onStatus)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      label: '初始化动画',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onSkip,
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                final sample = _timeline.sample(
                  _controller.value * BootTimeline.totalSeconds,
                );
                return CustomPaint(
                  painter: BootPainter(
                    sample: sample,
                    reducedMotion: widget.reducedMotion,
                    background: theme.brightness == Brightness.dark
                        ? const Color(0xFF050506)
                        : const Color(0xFF101014),
                    ink: const Color(0xFFF2F2F4),
                  ),
                  child: const SizedBox.expand(),
                );
              },
            ),
            if (widget.onSkip != null)
              Positioned(
                right: 24,
                bottom: 24,
                child: TextButton(
                  key: const Key('boot-skip'),
                  onPressed: widget.onSkip,
                  child: const Text('ENTER SYSTEM ↗'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 五段开场的 2D 绘制：文字、轮廓、扫描环与白场。
class BootPainter extends CustomPainter {
  BootPainter({
    required this.sample,
    required this.reducedMotion,
    required this.background,
    required this.ink,
  });

  final BootSample sample;
  final bool reducedMotion;
  final Color background;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = background.withValues(alpha: sample.backgroundOpacity));

    switch (sample.phase) {
      case BootPhase.access:
        _paintAccess(canvas, size);
      case BootPhase.logo:
        _paintLogo(canvas, size);
      case BootPhase.auth:
        _paintAuth(canvas, size);
      case BootPhase.scan:
        _paintScan(canvas, size);
      case BootPhase.welcome:
        _paintWelcome(canvas, size);
    }

    final white = reducedMotion ? sample.white * 0.25 : sample.white;
    if (white > 0) {
      canvas.drawRect(rect, Paint()..color = Colors.white.withValues(alpha: white));
    }
  }

  void _paintAccess(Canvas canvas, Size size) {
    if (sample.accessOpacity <= 0) {
      return;
    }
    final unit = math.min(size.width, size.height);
    final left = size.width * 0.08;
    final top = size.height * 0.42;
    _text(
      canvas,
      'ACCESS PERMISSION REQUIRED',
      Offset(left, top),
      fontSize: unit * 0.048,
      color: ink.withValues(alpha: sample.accessOpacity),
      letterSpacing: unit * 0.004,
    );
    _text(
      canvas,
      sample.access,
      Offset(left, top + unit * 0.07),
      fontSize: unit * 0.034,
      color: ink.withValues(alpha: sample.accessOpacity * 0.72),
      family: 'monospace',
      letterSpacing: unit * 0.006,
    );
    const total = 18;
    final ticks = math.min(total, sample.access.length);
    final tickTop = top + unit * 0.125;
    for (var index = 0; index < total; index += 1) {
      final active = index < ticks;
      final paint = Paint()
        ..color = ink.withValues(alpha: sample.accessOpacity * (active ? 0.9 : 0.18));
      canvas.drawRect(
        Rect.fromLTWH(left + index * unit * 0.028, tickTop, unit * 0.02, 1.4),
        paint,
      );
    }
    _text(
      canvas,
      'SECURE SESSION / 001',
      Offset(left, tickTop + unit * 0.03),
      fontSize: unit * 0.02,
      color: ink.withValues(alpha: sample.accessOpacity * 0.42),
      family: 'monospace',
      letterSpacing: unit * 0.004,
    );
  }

  void _paintLogo(Canvas canvas, Size size) {
    final unit = math.min(size.width, size.height);
    final center = Offset(size.width / 2, size.height * 0.46);
    final opacity = sample.logoOpacity;
    if (opacity <= 0) {
      return;
    }
    _logoMark(canvas, center, unit * 0.22, ink.withValues(alpha: opacity));
    _text(
      canvas,
      sample.logoLetters,
      Offset(size.width / 2 - unit * 0.24, size.height * 0.62),
      fontSize: unit * 0.07,
      color: ink.withValues(alpha: opacity),
      letterSpacing: unit * 0.02,
      align: TextAlign.center,
      width: unit * 0.48,
      family: 'monospace',
    );
    _text(
      canvas,
      'SYSTEM BOOT',
      Offset(size.width / 2 - unit * 0.2, size.height * 0.72),
      fontSize: unit * 0.022,
      color: ink.withValues(alpha: opacity * 0.5),
      letterSpacing: unit * 0.01,
      align: TextAlign.center,
      width: unit * 0.4,
      family: 'monospace',
    );
  }

  void _paintAuth(Canvas canvas, Size size) {
    if (sample.authOpacity <= 0) {
      return;
    }
    final unit = math.min(size.width, size.height);
    final width = unit * 0.8;
    final left = (size.width - width) / 2;
    _text(
      canvas,
      sample.auth,
      Offset(left, size.height * 0.44),
      fontSize: unit * 0.052,
      color: ink.withValues(alpha: sample.authOpacity),
      letterSpacing: unit * 0.004,
      family: 'monospace',
      align: TextAlign.center,
      width: width,
    );
    final powered = 'POWERED BY RHINE LAB'.substring(
      0,
      math.min('POWERED BY RHINE LAB'.length, sample.poweredLetters),
    );
    _text(
      canvas,
      powered,
      Offset(left, size.height * 0.52),
      fontSize: unit * 0.018,
      color: ink.withValues(alpha: sample.authOpacity * 0.45),
      letterSpacing: unit * 0.006,
      family: 'monospace',
      align: TextAlign.center,
      width: width,
    );
    for (var line = 0; line < 3; line += 1) {
      final opacity = sample.authOpacity * (0.12 + 0.06 * line);
      canvas.drawRect(
        Rect.fromLTWH(
          size.width * 0.68,
          size.height * (0.3 + line * 0.035),
          unit * (0.2 - line * 0.05),
          1,
        ),
        Paint()..color = ink.withValues(alpha: opacity),
      );
    }
  }

  void _paintScan(Canvas canvas, Size size) {
    final unit = math.min(size.width, size.height);
    final center = Offset(size.width / 2, size.height * 0.46);
    final scale = reducedMotion ? 1.0 : sample.ringScale;
    final ringOpacity = sample.ringOpacity;
    final blur = reducedMotion ? 0.0 : sample.ringBlur;
    for (var index = 0; index < 4; index += 1) {
      final radius = unit * (0.12 + index * 0.075) * scale;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = index == 0 ? 1.8 : 1
        ..color = ink.withValues(alpha: ringOpacity * (1 - index * 0.18));
      if (blur > 0) {
        paint.maskFilter = MaskFilter.blur(BlurStyle.normal, blur);
      }
      canvas.drawCircle(center, radius, paint);
    }
    final angle = sample.t * 0.9;
    for (var index = 0; index < 6; index += 1) {
      final phase = angle + index * math.pi / 3;
      final radius = unit * 0.28;
      final dot = center + Offset(math.cos(phase) * radius, math.sin(phase) * radius);
      canvas.drawCircle(dot, unit * 0.008, Paint()..color = ink.withValues(alpha: 0.75));
    }
    if (sample.ornament) {
      final y = size.height * 0.76;
      canvas.drawLine(
        Offset(size.width * 0.2, y),
        Offset(size.width * 0.8, y),
        Paint()..color = ink.withValues(alpha: 0.28),
      );
      _text(
        canvas,
        'R H I N E   L A B',
        Offset(size.width * 0.2, y + unit * 0.02),
        fontSize: unit * 0.02,
        color: ink.withValues(alpha: 0.5),
        letterSpacing: unit * 0.006,
        family: 'monospace',
      );
    }
    if (sample.permissionOpacity > 0) {
      _text(
        canvas,
        'PERMISSION GRANTED',
        Offset(size.width * 0.5 - unit * 0.2, size.height * 0.66),
        fontSize: unit * 0.026,
        color: ink.withValues(alpha: sample.permissionOpacity * 0.7),
        letterSpacing: unit * 0.008,
        family: 'monospace',
        align: TextAlign.center,
        width: unit * 0.4,
      );
    }
  }

  void _paintWelcome(Canvas canvas, Size size) {
    if (!sample.welcomeVisible) {
      return;
    }
    final unit = math.min(size.width, size.height);
    final opacity = sample.welcomeOpacity;
    final scale = reducedMotion ? 1.0 : sample.welcomeScale;
    final textColor = Color.lerp(
      background,
      ink,
      sample.welcomeInk.clamp(0.0, 1.0).toDouble(),
    )!;
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.translate(-size.width / 2, -size.height / 2);

    final panelAlpha = reducedMotion
        ? sample.welcomePanel * 0.3
        : sample.welcomePanel;
    if (panelAlpha > 0) {
      canvas.drawRect(
        Rect.fromLTWH(
          size.width * (725 / 1920),
          size.height * (344 / 1080),
          size.width * (470 / 1920),
          size.height * (392 / 1080),
        ),
        Paint()..color = ink.withValues(alpha: panelAlpha),
      );
    }

    final textPainter = _layoutText(
      'RHINE',
      fontSize: unit * 0.2,
      color: textColor.withValues(alpha: opacity),
      letterSpacing: unit * 0.05,
      family: 'monospace',
      align: TextAlign.center,
    );
    textPainter.paint(
      canvas,
      Offset(size.width / 2 - textPainter.width / 2, size.height * 0.32),
    );
    textPainter.dispose();
    if (sample.welcomeLogo) {
      _logoMark(
        canvas,
        Offset(size.width / 2, size.height * 0.26),
        unit * 0.06,
        textColor.withValues(alpha: opacity),
      );
    }
    if (sample.companyVisible) {
      final company = _layoutText(
        'RHINE LAB',
        fontSize: unit * 0.032,
        color: textColor.withValues(
          alpha: opacity * (sample.companyMask ? 0.3 : 0.8),
        ),
        letterSpacing: unit * 0.016,
        family: 'monospace',
        align: TextAlign.center,
        width: unit * 0.4,
      );
      final x = size.width / 2 - company.width / 2;
      final y = size.height * 0.58;
      company.paint(canvas, Offset(x, y));
      if (sample.highlight > 0) {
        final sweep = _layoutText(
          'RHINE LAB',
          fontSize: unit * 0.032,
          color: background.withValues(
            alpha: sample.companyMask ? 0.06 : 1,
          ),
          letterSpacing: unit * 0.016,
          family: 'monospace',
          align: TextAlign.center,
          width: unit * 0.4,
        );
        canvas.save();
        canvas.clipRect(
          Rect.fromLTWH(
            x,
            y,
            company.width * sample.highlight.clamp(0.0, 1.0),
            company.height,
          ),
        );
        sweep.paint(canvas, Offset(x, y));
        canvas.restore();
        sweep.dispose();
      }
      company.dispose();
    }
    if (sample.databaseVisible) {
      _text(
        canvas,
        'MUSIC DATABASE',
        Offset(size.width / 2 - unit * 0.25, size.height * 0.63),
        fontSize: unit * 0.024,
        color: ink.withValues(alpha: opacity * 0.6),
        letterSpacing: unit * 0.012,
        family: 'monospace',
        align: TextAlign.center,
        width: unit * 0.5,
      );
    }
    canvas.restore();
  }

  void _logoMark(Canvas canvas, Offset center, double radius, Color color) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.2, radius * 0.06)
      ..strokeCap = StrokeCap.round
      ..color = color;
    final left = Rect.fromCircle(center: center.translate(-radius * 0.42, 0), radius: radius * 0.58);
    final right = Rect.fromCircle(center: center.translate(radius * 0.42, 0), radius: radius * 0.58);
    canvas.drawArc(left, -math.pi * 0.86, math.pi * 1.32, false, paint);
    canvas.drawArc(right, math.pi * 0.14, math.pi * 1.32, false, paint);
    final horizon = paint..strokeWidth = math.max(1.0, radius * 0.05);
    canvas.drawLine(
      center.translate(-radius * 0.1, 0),
      center.translate(radius * 0.1, 0),
      horizon,
    );
  }

  void _text(
    Canvas canvas,
    String value,
    Offset offset, {
    required double fontSize,
    required Color color,
    double letterSpacing = 0,
    String? family,
    TextAlign align = TextAlign.left,
    double? width,
  }) {
    if (value.isEmpty) {
      return;
    }
    final painter = _layoutText(
      value,
      fontSize: fontSize,
      color: color,
      letterSpacing: letterSpacing,
      family: family,
      align: align,
      width: width,
    );
    painter.paint(canvas, offset);
    painter.dispose();
  }

  TextPainter _layoutText(
    String value, {
    required double fontSize,
    required Color color,
    double letterSpacing = 0,
    String? family,
    TextAlign align = TextAlign.left,
    double? width,
  }) {
    return TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          letterSpacing: letterSpacing,
          fontFamily: family,
        ),
      ),
      textDirection: TextDirection.ltr,
      textAlign: align,
    )..layout(maxWidth: width ?? double.infinity);
  }

  @override
  bool shouldRepaint(covariant BootPainter oldDelegate) =>
      oldDelegate.sample.t != sample.t ||
      oldDelegate.reducedMotion != reducedMotion ||
      oldDelegate.background != background ||
      oldDelegate.ink != ink;
}
