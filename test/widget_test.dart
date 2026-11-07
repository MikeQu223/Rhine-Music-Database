import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app.dart';

/// 入口冒烟：模板计数器已被真实外壳替换，外壳只展示已提交的页面与
/// 明确标注“未接入”的播放条。此测试不接触设备、构建或网络。
void main() {
  testWidgets('RhineApp 组装真实外壳而非模板计数器', (WidgetTester tester) async {
    await tester.pumpWidget(const RhineApp());
    // 组合根的 bootstrap 是异步的：先让 microtask 与首帧队列跑完。
    for (int i = 0; i < 6; i += 1) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(find.text('RHINE LAB'), findsOneWidget);
    expect(find.text('音乐库'), findsOneWidget);
    expect(find.text('尚未接入播放引擎'), findsOneWidget);
    expect(find.text('运行状态'), findsWidgets);
    expect(find.byIcon(Icons.add), findsNothing);
  });
}
