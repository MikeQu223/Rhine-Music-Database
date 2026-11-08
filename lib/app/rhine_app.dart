/// 应用根：接收已装配的组合根，按 [RhineLayout] 构建主题并安装系统栏样式。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/core/rhine_core.dart';
import 'app_composition.dart';
import 'app_shell.dart';

class RhineApp extends StatefulWidget {
  const RhineApp({
    super.key,
    this.composition,
    this.assemblyError,
    this.ownsComposition = false,
  });

  /// 测试或预览可注入共享组合根；生产入口在 main 中异步装配后传入。
  final AppComposition? composition;

  /// 生产装配失败时直接展示原因，不再尝试同步创建组合根。
  final Object? assemblyError;

  /// 为 true 时由本组件释放组合根；main 传入 true，测试注入默认 false。
  final bool ownsComposition;

  @override
  State<RhineApp> createState() => _RhineAppState();
}

class _RhineAppState extends State<RhineApp> {
  AppComposition? _composition;
  Object? _error;
  bool _ownsComposition = false;

  @override
  void initState() {
    super.initState();
    _composition = widget.composition;
    _error = widget.assemblyError;
    _ownsComposition = widget.ownsComposition;
    if (_composition != null) {
      unawaited(_composition!.bootstrap());
    }
  }

  @override
  void dispose() {
    if (_ownsComposition) {
      _composition?.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppComposition? composition = _composition;
    final MediaQueryData base = MediaQuery.maybeOf(context) ??
        MediaQueryData.fromView(View.of(context));
    if (composition == null) {
      final RhineLayout layout = RhineLayout.fromMediaQuery(base);
      final String message = (_error?.toString() ?? '应用未能装配').trim();
      return MaterialApp(
        theme: RhineTheme.light(layout),
        darkTheme: RhineTheme.dark(layout),
        themeMode: ThemeMode.system,
        home: Scaffold(
          body: Center(
            child: RhineErrorState(
              title: '应用装配失败',
              message: message + '\n请重启应用进程。',
            ),
          ),
        ),
      );
    }
    return MediaQuery(
      data: base,
      child: Builder(
        builder: (BuildContext context) {
          final MediaQueryData media = MediaQuery.of(context);
          final RhineLayout layout = RhineLayout.fromMediaQuery(media);
          return AnimatedBuilder(
            animation: Listenable.merge(<Listenable>[
              composition.effects.theme,
              composition.effects.reducedMotion,
            ]),
            builder: (BuildContext context, Widget? _) {
              final ThemeMode mode = _themeMode(composition.effects.theme.value);
              final Brightness brightness = switch (mode) {
                ThemeMode.light => Brightness.light,
                ThemeMode.dark => Brightness.dark,
                ThemeMode.system => media.platformBrightness,
              };
              final bool reduceMotion = composition.effects.reducedMotion.value;
              return RhineSystemUiScope(
                colors: RhineColors.resolve(brightness),
                child: MaterialApp(
                  title: 'Rhine Music Database',
                  debugShowCheckedModeBanner: false,
                  navigatorKey: composition.navigatorKey,
                  theme: RhineTheme.light(layout),
                  darkTheme: RhineTheme.dark(layout),
                  themeMode: mode,
                  builder: (BuildContext context, Widget? child) {
                    return MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        disableAnimations: reduceMotion,
                      ),
                      child: RhineMediaQuery(
                        child: child ?? const SizedBox.shrink(),
                      ),
                    );
                  },
                  home: AppShell(composition: composition),
                ),
              );
            },
          );
        },
      ),
    );
  }

  static ThemeMode _themeMode(String value) {
    return switch (value) {
      'dark' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => ThemeMode.light,
    };
  }
}
