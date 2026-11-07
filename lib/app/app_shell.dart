/// 最小的真实外壳：把已提交的页面接到 M2 的 [RhineShell] 框架上。
///
/// 不创建 3D 渲染器、不创建音频引擎、不实现 NodeHost 通道；播放传输按钮
/// 保持禁用（回调为 null → 控件处于 disabled 态），未接入能力统一在
/// 「运行状态」页声明，宿主未实现的动作通过 SnackBar 如实上报。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../features/accounts/accounts.dart';
import '../features/content/startup/boot_animation_view.dart';
import '../features/settings/settings.dart';
import '../scene/scene.dart';
import '../ui/core/components/rhine_components.dart';
import '../ui/core/rhine_core.dart';
import '../ui/shell/rhine_shell.dart';
import 'app_adapters.dart';
import 'app_composition.dart';
import 'app_effects.dart';
import 'node_host_bridge.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.composition});

  final AppComposition composition;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  static const List<RhineDestination> _sections = <RhineDestination>[
    RhineDestination(label: '账号', icon: Icons.person_outline_rounded),
    RhineDestination(label: '设置', icon: Icons.tune_rounded),
    RhineDestination(label: '运行状态', shortLabel: '状态', icon: Icons.info_outline_rounded),
  ];

  bool _bootFinished = false;

  AppComposition get _composition => widget.composition;

  @override
  void initState() {
    super.initState();
    _composition.effects.notice.addListener(_showNotice);
  }

  @override
  void dispose() {
    _composition.effects.notice.removeListener(_showNotice);
    super.dispose();
  }

  /// 组合根未实现的宿主动作只上报、不伪造成功；SnackBar 是这条通道的出口。
  void _showNotice() {
    final String text = _composition.effects.notice.value;
    if (text.isEmpty || !mounted) {
      return;
    }
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(content: Text(text)));
    _composition.effects.dismissNotice();
  }

  void _finishBoot() {
    if (!_bootFinished) {
      setState(() => _bootFinished = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppSettingsEffects effects = _composition.effects;
    final SettingsController settings = _composition.settings;
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        settings,
        effects.replayToken,
        effects.startupAnimation,
      ]),
      builder: (BuildContext context, Widget? _) {
        if (!settings.loaded) {
          return const Scaffold(body: RhineLoadingState(label: '正在读取偏好'));
        }
        if (effects.startupAnimation.value && !_bootFinished) {
          return Scaffold(
            backgroundColor: const Color(0xFF000000),
            body: BootAnimationView(
              key: const Key('app.boot'),
              restartToken: effects.replayToken.value,
              reducedMotion: context.rhineReduceMotion,
              onFinished: _finishBoot,
              onSkip: _finishBoot,
            ),
          );
        }
        return _buildShell(context);
      },
    );
  }

  Widget _buildShell(BuildContext context) {
    return RhineShell(
      libraryName: '音乐库',
      totalLabel: '0 首',
      sections: _sections,
      playerBar: const RhinePlayerBar(
        title: '尚未接入播放引擎',
        artist: '桥接运行时未连接',
      ),
      indexBuilder: (BuildContext paneContext, int index) => switch (index) {
        0 => AccountsScreen(session: _composition.session),
        1 => SettingsPage(controller: _composition.settings),
        _ => _RuntimeStatusPage(composition: _composition),
      },
    );
  }
}

class _StatusEntry {
  const _StatusEntry(this.title, this.status, this.detail);

  final String title;
  final String status;
  final String detail;
}

/// 运行状态页：只陈述组合根真实接入的能力。
///
/// 3D 条目来自 [SceneBackendProvider.resolve] 的真实结果；NodeHost 契约条目由
/// [NodeHostContract.facts] 生成。未接线项一律显示「未接线 / 未接入」，不写
/// 「通过」「可用」或任何伪造的成功。
class _RuntimeStatusPage extends StatefulWidget {
  const _RuntimeStatusPage({required this.composition});

  final AppComposition composition;

  @override
  State<_RuntimeStatusPage> createState() => _RuntimeStatusPageState();
}

class _RuntimeStatusPageState extends State<_RuntimeStatusPage> {
  SceneAvailability? _scene;
  bool _resolvingScene = true;

  @override
  void initState() {
    super.initState();
    unawaited(_resolveScene());
  }

  Future<void> _resolveScene() async {
    SceneAvailability result;
    try {
      result = await widget.composition.scene.resolve();
    } catch (error) {
      // resolve 自身不应抛出；万一抛出也只如实报告，绝不把页面改成「可用」。
      result = SceneAvailability.unavailable(
        SceneUnavailable(
          SceneUnavailableReason.rendererNotWired,
          detail: '场景探测抛出异常：' + error.toString(),
        ),
      );
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _scene = result;
      _resolvingScene = false;
    });
  }

  String get _sceneStatus {
    if (_resolvingScene) {
      return '探测中';
    }
    final SceneAvailability? availability = _scene;
    if (availability == null) {
      return '未探测';
    }
    return availability.isAvailable ? '可用' : SceneUnavailable.userMessage;
  }

  String get _sceneDetail {
    final List<SceneBackend> backends = widget.composition.scene.registeredBackends;
    final String labels =
        backends.map((SceneBackend backend) => backend.kind.label).join(' / ');
    final String registered = backends.isEmpty ? '没有注册任何后端' : '仅注册 ' + labels;
    final SceneAvailability? availability = _scene;
    final String resolution;
    if (_resolvingScene) {
      resolution = '正在解析 Vulkan 入口';
    } else if (availability == null) {
      resolution = '尚未解析';
    } else if (availability.isAvailable) {
      resolution = '入口已就绪';
    } else {
      final SceneUnavailable? reason = availability.reason;
      resolution = reason == null ? '原因未知' : reason.diagnostic;
    }
    return registered +
        '；' +
        VulkanOnlySceneSelection.fallbackPolicy +
        '。' +
        resolution +
        '。';
  }

  /// 桥接运行时的接线口径来自组合根持有的通道本身，而不是全局常量。
  _StatusEntry get _bridgeEntry {
    final NodeHostWiring? wiring = widget.composition.nodeHostWiring;
    if (wiring == null) {
      return const _StatusEntry(
        '桥接运行时',
        '未声明启动',
        '组合根只按 BridgeChannel 契约持有通道，不会调用 start()；'
        '通道是否已启动由宿主决定，本页不读取也不声明连通性。',
      );
    }
    return _StatusEntry('桥接运行时', wiring.wiringStatus, wiring.wiringDetail);
  }

  List<_StatusEntry> get _entries => <_StatusEntry>[
        _bridgeEntry,
        const _StatusEntry(
          '播放引擎',
          '未接入',
          UnsupportedAudioEngine.reason,
        ),
        _StatusEntry('3D 场景', _sceneStatus, _sceneDetail),
        const _StatusEntry(
          '账号后端',
          '未接入',
          UnsupportedAccountGateway.reason,
        ),
        const _StatusEntry(
          '偏好与账号存储',
          '仅内存',
          '宿主目录未注入，设置与账号在进程结束后丢失。',
        ),
        const _StatusEntry(
          '构建与设备验证',
          '未验证',
          '本次只做静态装配，未运行 flutter/dart/gradle，也未连接设备。',
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    final RhineMetrics metrics = context.rhineMetrics;
    return Scaffold(
      appBar: AppBar(title: const Text('运行状态')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          metrics.pageInset,
          RhineSpacing.lg,
          metrics.pageInset,
          RhineSpacing.xxl,
        ),
        children: <Widget>[
          Text(
            '当前平台：' +
                widget.composition.session.platformLabel +
                '。本页只陈述组合根真实接入的能力；未验证项不会标记为通过。',
            style: type.body.copyWith(color: colors.inkSecondary),
          ),
          const SizedBox(height: RhineSpacing.lg),
          for (final _StatusEntry entry in _entries) _StatusRow(entry: entry),
          const SizedBox(height: RhineSpacing.sm),
          Text(
            'NodeHost 契约（与原生逐项对齐，传输未接线）',
            style: type.bodyStrong.copyWith(color: colors.ink),
          ),
          const SizedBox(height: RhineSpacing.xs),
          for (final NodeHostContractFact fact in NodeHostContract.facts)
            _FactRow(fact: fact),
          const SizedBox(height: RhineSpacing.sm),
          Text(
            '契约条目只说明原生侧已经提交的方法、事件与环境变量键；'
            'Dart 侧没有把它们接到任何运行时。',
            style: type.micro.copyWith(color: colors.inkSecondary, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.entry});

  final _StatusEntry entry;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    return Padding(
      padding: const EdgeInsets.only(bottom: RhineSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  entry.title,
                  style: type.bodyStrong.copyWith(color: colors.ink),
                ),
              ),
              Text(entry.status, style: type.label.copyWith(color: colors.accent)),
            ],
          ),
          const SizedBox(height: RhineSpacing.xxs),
          Text(
            entry.detail,
            style: type.micro.copyWith(color: colors.inkSecondary, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _FactRow extends StatelessWidget {
  const _FactRow({required this.fact});

  final NodeHostContractFact fact;

  @override
  Widget build(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineTypeScale type = context.rhineType;
    return Padding(
      padding: const EdgeInsets.only(bottom: RhineSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(fact.title, style: type.label.copyWith(color: colors.inkSecondary)),
          Text(
            fact.value,
            style: type.micro.copyWith(color: colors.ink, height: 1.5),
          ),
          const SizedBox(height: RhineSpacing.xxs),
        ],
      ),
    );
  }
}
