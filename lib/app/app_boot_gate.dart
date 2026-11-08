/// 启动动画闸门：把「是否仍播放开场」从外壳布局中分离，便于重播与测试。
library;

import 'package:flutter/material.dart';

import '../features/content/startup/boot_animation_view.dart';

/// 在 [enabled] 且当前轮次未结束时播放 [BootAnimationView]，否则直接显示 [child]。
///
/// 结束或跳过只影响本轮；[replayToken] 变化会重新播放。关闭后再次开启也会
/// 从片头开始，避免「一次性 true」把重播变成空操作。
class AppBootGate extends StatefulWidget {
  const AppBootGate({
    super.key,
    required this.enabled,
    required this.replayToken,
    required this.child,
    this.reducedMotion = false,
  });

  final bool enabled;
  final int replayToken;
  final bool reducedMotion;
  final Widget child;

  @override
  State<AppBootGate> createState() => _AppBootGateState();
}

class _AppBootGateState extends State<AppBootGate> {
  bool _finished = false;

  @override
  void didUpdateWidget(covariant AppBootGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool replayRequested = widget.replayToken != oldWidget.replayToken;
    final bool reenabled = widget.enabled && !oldWidget.enabled;
    if (widget.enabled && _finished && (replayRequested || reenabled)) {
      // didUpdateWidget 之后必有一次 build，无需再 setState。
      _finished = false;
    }
  }

  void _finish() {
    if (!mounted || _finished) {
      return;
    }
    setState(() => _finished = true);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || _finished) {
      return widget.child;
    }
    return BootAnimationView(
      key: const ValueKey<String>('app.boot'),
      restartToken: widget.replayToken,
      reducedMotion: widget.reducedMotion,
      onFinished: _finish,
      onSkip: _finish,
    );
  }
}
