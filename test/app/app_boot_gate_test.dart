import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_boot_gate.dart';

const Widget _shell = ColoredBox(
  key: Key('test.shell'),
  color: Colors.black,
  child: SizedBox.expand(),
);

void main() {
  testWidgets('结束开场后停在主界面，重播 token 再次显示动画', (tester) async {
    var token = 0;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              setHostState = setState;
              return AppBootGate(
                enabled: true,
                replayToken: token,
                child: _shell,
              );
            },
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey<String>('app.boot')), findsOneWidget);
    expect(find.byKey(const Key('test.shell')), findsNothing);

    await tester.pump(const Duration(seconds: 27));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('app.boot')), findsNothing);
    expect(find.byKey(const Key('test.shell')), findsOneWidget);

    setHostState(() => token += 1);
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('app.boot')), findsOneWidget);
    expect(find.byKey(const Key('test.shell')), findsNothing);

    await tester.pump(const Duration(seconds: 27));
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('app.boot')), findsNothing);
    expect(find.byKey(const Key('test.shell')), findsOneWidget);
  });

  testWidgets('跳过立即进入主界面，重播可从片头重新开始', (tester) async {
    var token = 0;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              setHostState = setState;
              return AppBootGate(
                enabled: true,
                replayToken: token,
                child: _shell,
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('boot-skip')));
    await tester.pump();
    expect(find.byKey(const Key('test.shell')), findsOneWidget);

    setHostState(() => token += 1);
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('app.boot')), findsOneWidget);

    // 第二轮的跳过同样有效，不被上一轮状态吞掉。
    await tester.tap(find.byKey(const Key('boot-skip')));
    await tester.pump();
    expect(find.byKey(const Key('test.shell')), findsOneWidget);
  });

  testWidgets('关闭开场时不渲染动画，重新开启后仍可播放', (tester) async {
    var enabled = false;
    var token = 0;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              setHostState = setState;
              return AppBootGate(
                enabled: enabled,
                replayToken: token,
                child: _shell,
              );
            },
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey<String>('app.boot')), findsNothing);
    expect(find.byKey(const Key('test.shell')), findsOneWidget);

    setHostState(() => enabled = true);
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('app.boot')), findsOneWidget);

    setHostState(() => token += 1);
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('app.boot')), findsOneWidget);

    setHostState(() => enabled = false);
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('app.boot')), findsNothing);
    expect(find.byKey(const Key('test.shell')), findsOneWidget);
  });
}
