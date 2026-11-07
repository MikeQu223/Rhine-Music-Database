import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rhine_music_database/features/content/cover/cover_transform.dart';
import 'package:rhine_music_database/features/content/cover/cover_viewer_page.dart';

void main() {
  testWidgets('封面页显示提示、正面并翻转背面', (tester) async {
    final controller = CoverViewerController();
    await tester.pumpWidget(
      MaterialApp(home: CoverViewerPage(title: '封面标题', controller: controller)),
    );
    expect(find.byKey(const ValueKey('cover-hint')), findsOneWidget);
    expect(find.text('单指旋转 · 双指缩放 · 双指平移'), findsOneWidget);
    expect(find.byKey(const ValueKey('cover-front')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cover-toggle-side')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cover-back')), findsOneWidget);
    expect(find.text('封面标题'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('cover-toggle-side')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cover-front')), findsOneWidget);
  });

  testWidgets('重置按钮清空手势变换', (tester) async {
    final controller = CoverViewerController(viewport: const Size(400, 400));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(100, 100)),
    );
    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(120, 140),
        scale: 2,
        pointerCount: 2,
      ),
    );
    expect(controller.transform.isIdentity, isFalse);

    await tester.pumpWidget(
      MaterialApp(home: CoverViewerPage(title: '封面', controller: controller)),
    );
    await tester.tap(find.byKey(const ValueKey('cover-reset')));
    await tester.pumpAndSettle();
    expect(controller.transform.isIdentity, isTrue);
  });

  testWidgets('返回按钮回调与背面描述', (tester) async {
    var back = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: CoverViewerPage(
          title: '封面',
          subtitle: '副标题',
          backDescription: '背面说明',
          onBack: () => back += 1,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('cover-toggle-side')));
    await tester.pumpAndSettle();
    expect(find.text('副标题'), findsOneWidget);
    expect(find.text('背面说明'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cover-back')));
    expect(back, 1);
  });
}
