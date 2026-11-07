import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/features/content/startup/boot_animation_view.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('enabled=false 时不渲染动画并立即结束', (tester) async {
    var finished = 0;
    await tester.pumpWidget(_host(BootAnimationView(enabled: false, onFinished: () => finished += 1)));
    await tester.pump();
    expect(finished, 1);
    expect(
      find.descendant(of: find.byType(BootAnimationView), matching: find.byType(CustomPaint)),
      findsNothing,
    );
  });

  testWidgets('播放到 26.92 秒后只回调一次', (tester) async {
    var finished = 0;
    await tester.pumpWidget(_host(BootAnimationView(onFinished: () => finished += 1)));
    expect(finished, 0);
    expect(
      find.descendant(of: find.byType(BootAnimationView), matching: find.byType(CustomPaint)),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 1));
    expect(finished, 0);
    await tester.pump(const Duration(seconds: 26));
    await tester.pump();
    expect(finished, 1);

    await tester.pump(const Duration(seconds: 5));
    expect(finished, 1);
  });

  testWidgets('restartToken 变化会从头重播', (tester) async {
    var finished = 0;
    var token = 0;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return BootAnimationView(
                restartToken: token,
                onFinished: () => finished += 1,
              );
            },
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 27));
    await tester.pump();
    expect(finished, 1);

    setHostState(() => token += 1);
    await tester.pump();
    expect(finished, 1);
    await tester.pump(const Duration(seconds: 27));
    await tester.pump();
    expect(finished, 2);
  });

  testWidgets('点击跳过回传 onSkip，reducedMotion 不崩溃', (tester) async {
    var skipped = 0;
    await tester.pumpWidget(
      _host(BootAnimationView(
        reducedMotion: true,
        onSkip: () => skipped += 1,
        onFinished: () {},
      )),
    );
    await tester.tap(find.byType(BootAnimationView));
    expect(skipped, 1);

    for (var second = 1; second <= 25; second += 1) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('显式跳过按钮可点，关闭状态重播不重复回调', (tester) async {
    var skipped = 0;
    var finished = 0;
    var token = 0;
    var enabled = true;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return BootAnimationView(
                enabled: enabled,
                restartToken: token,
                onFinished: () => finished += 1,
                onSkip: () => skipped += 1,
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('boot-skip')));
    expect(skipped, 1);

    setHostState(() {
      token += 1;
      enabled = false;
    });
    await tester.pump();
    await tester.pump();
    expect(finished, 1);

    setHostState(() => token += 1);
    await tester.pump();
    await tester.pump();
    expect(finished, 1);
  });
}
