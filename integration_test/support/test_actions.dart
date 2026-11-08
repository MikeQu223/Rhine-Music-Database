/// 集成测试的少量交互封装，避免每个用例重复定位导航与视口。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 点击底部导航标签；标签文本由 FixtureShell 固定提供。
Future<void> tapFixtureNav(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text(label),
    ),
  );
  await tester.pumpAndSettle();
}

/// 设置模拟视口并在用例结束时恢复，避免污染后续测试。
Future<void> useFixtureSurface(WidgetTester tester, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
}
