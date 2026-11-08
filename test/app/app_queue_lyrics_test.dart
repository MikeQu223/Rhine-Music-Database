/// 二级页面静态契约：队列模式与歌词校准控件必须直接驱动真实控制器。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_pages.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/lyrics/lyrics_controller.dart';
import 'package:rhine_music_database/features/lyrics/lyrics_repository.dart';
import 'package:rhine_music_database/features/queue/queue_controller.dart';

const Track _track = Track(
  provider: 'netease',
  id: '1',
  title: '测试曲目',
);

LyricDocument _document() {
  return const LyricDocument(
    version: 1,
    source: 'test',
    timing: LyricsTiming.line,
    lines: <LyricLine>[
      LyricLine(
        start: Duration.zero,
        end: Duration(seconds: 5),
        text: '第一句',
      ),
      LyricLine(
        start: Duration(seconds: 5),
        end: Duration(seconds: 10),
        text: '第二句',
        translation: '第二句翻译',
      ),
    ],
  );
}

void main() {
  testWidgets('队列页可在四态间切换播放模式', (WidgetTester tester) async {
    final PlaybackQueueController queue = PlaybackQueueController();
    addTearDown(queue.dispose);

    await tester.pumpWidget(MaterialApp(home: QueuePage(controller: queue)));
    expect(find.text('列表循环'), findsOneWidget);
    expect(queue.mode, PlaybackMode.all);

    await tester.tap(find.byKey(const ValueKey<String>('queue.mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('随机播放').last);
    await tester.pumpAndSettle();

    expect(queue.mode, PlaybackMode.shuffle);
    expect(find.text('随机播放'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('queue.mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('顺序播放').last);
    await tester.pumpAndSettle();
    expect(queue.mode, PlaybackMode.off);
  });

  testWidgets('歌词页显示来源与偏移控件，偏移直接写入控制器', (WidgetTester tester) async {
    final LyricsController controller = LyricsController(
      repository: StaticLyricsRepository(_document()),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: LyricsPage(controller: controller, track: _track),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('第一句'), findsOneWidget);
    expect(find.text('第二句翻译'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('lyrics.source')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('lyrics.follow')), findsOneWidget);
    expect(find.text('0.0s'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('lyrics.offset-later')));
    await tester.pump();
    expect(controller.offset, const Duration(milliseconds: -500));
    expect(find.text('-0.5s'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('lyrics.offset-reset')));
    await tester.pump();
    expect(controller.offset, Duration.zero);
    expect(find.text('0.0s'), findsOneWidget);
  });

  testWidgets('歌词来源可选择并交给控制器记忆', (WidgetTester tester) async {
    final LyricsController controller = LyricsController(
      repository: StaticLyricsRepository(_document()),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: LyricsPage(controller: controller, track: _track),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.source, 'auto');

    await tester.tap(find.byKey(const ValueKey<String>('lyrics.source')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地').last);
    await tester.pumpAndSettle();

    expect(controller.source, 'local');
  });

  testWidgets('单曲偏移可提升为全局偏移', (WidgetTester tester) async {
    final LyricsController controller = LyricsController(
      repository: StaticLyricsRepository(_document()),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: LyricsPage(controller: controller, track: _track),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('lyrics.offset-later')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('lyrics.offset-promote')));
    await tester.pumpAndSettle();

    expect(controller.globalOffset, const Duration(milliseconds: -500));
    expect(find.text('全局 -0.5s'), findsOneWidget);
  });
}
