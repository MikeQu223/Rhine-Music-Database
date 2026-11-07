/// 应用根：创建组合根、按 [RhineLayout] 构建主题并安装系统栏样式。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/core/rhine_core.dart';
import 'app_composition.dart';
import 'app_shell.dart';

class RhineApp extends StatefulWidget {
  const RhineApp({super.key, this.composition});

  /// 测试或预览可注入共享组合根；为空时由本组件创建并负责释放。
  final AppComposition? composition;

  @override
  State<RhineApp> createState() => _RhineAppState();
}

class _RhineAppState extends State<RhineApp> {
  late final AppComposition _composition;
  late final bool _ownsComposition;

  @override
  void initState() {
    super.initState();
    _ownsComposition = widget.composition == null;
    _composition = widget.composition ?? AppComposition.create();
    unawaited(_composition.bootstrap());
  }

  @override
  void dispose() {
    if (_ownsComposition) {
      _composition.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RhineMediaQuery(
      child: Builder(
        builder: (BuildContext context) {
          final MediaQueryData media = MediaQuery.of(context);
          final RhineLayout layout = RhineLayout.fromMediaQuery(media);
          return ValueListenableBuilder<String>(
            valueListenable: _composition.effects.theme,
            builder: (BuildContext context, String themeValue, Widget? _) {
              final ThemeMode mode = _themeMode(themeValue);
              final Brightness brightness = switch (mode) {
                ThemeMode.light => Brightness.light,
                ThemeMode.dark => Brightness.dark,
                ThemeMode.system => media.platformBrightness,
              };
              return RhineSystemUiScope(
                colors: RhineColors.resolve(brightness),
                child: MaterialApp(
                  title: 'Rhine Music Database',
                  debugShowCheckedModeBanner: false,
                  theme: RhineTheme.light(layout),
                  darkTheme: RhineTheme.dark(layout),
                  themeMode: mode,
                  home: AppShell(composition: _composition),
                ),
              );
            },
          );
        },
      ),
    );
  }

  ThemeMode _themeMode(String value) {
    return switch (value) {
      'dark' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => ThemeMode.light,
    };
  }
}
