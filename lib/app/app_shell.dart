/// 最小的真实外壳：把已提交的页面接到 M2 的 [RhineShell] 框架上。
///
/// 不创建 3D 渲染器、不创建音频引擎、不实现 NodeHost 通道；播放传输按钮
/// 保持禁用（回调为 null → 控件处于 disabled 态），未接入能力统一在
/// 「运行状态」页声明，宿主未实现的动作通过 SnackBar 如实上报。
library;

import 'package:flutter/material.dart';

import '../features/accounts/accounts.dart';
import '../features/content/startup/boot_animation_view.dart';
import '../features/settings/settings.dart';
import '../ui/core/components/rhine_components.dart';
import '../ui/core/rhine_core.dart';
import '../ui/shell/rhine_shell.dart';
import 'app_composition.dart';
import 'app_effects.dart';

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

class _RuntimeStatusPage extends StatelessWidget {
  const _RuntimeStatusPage({required this.composition});

  final AppComposition composition;

  static const List<_StatusEntry> _entries = <_StatusEntry>[
    _StatusEntry(
      '桥接运行时',
      '未连接',
      'Dart 侧尚未实现 NodeHost 通道；原生 JNI 与 Node 启动脚本已提交，但没有 Dart 消费者。',
    ),
    _StatusEntry(
      '播放引擎',
      '未接入',
      'just_audio / audio_service 只在 pubspec 中登记为占位依赖，未获取版本也未接线。',
    ),
    _StatusEntry(
      '3D 场景',
      '未接入',
      'SceneSurface 未组合进外壳；GLB 资源已注册，但没有可用的渲染器实现。',
    ),
    _StatusEntry(
      '账号后端',
      '未接入',
      '没有 LoginGateway 实现，登录与刷新会返回“不支持”。',
    ),
    _StatusEntry(
      '偏好与账号存储',
      '仅内存',
      '宿主目录未注入，设置与账号在进程结束后丢失。',
    ),
    _StatusEntry(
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
                composition.session.platformLabel +
                '。本页只陈述组合根真实接入的能力；未验证项不会标记为通过。',
            style: type.body.copyWith(color: colors.inkSecondary),
          ),
          const SizedBox(height: RhineSpacing.lg),
          for (final _StatusEntry entry in _entries) _StatusRow(entry: entry),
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
