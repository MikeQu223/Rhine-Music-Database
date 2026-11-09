/// 歌词 seek 接线契约：行点击只在可 seek 且时长已知时按当前时长换算比例，
/// 试听片段不会被点击越界成整曲 seek；行时间点已含文档/用户偏移，外层不重复校正。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_pages.dart';
import 'package:rhine_music_database/app/app_shell.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/lyrics/lyrics_controller.dart';
import 'package:rhine_music_database/features/lyrics/lyrics_repository.dart';

const Track _track = Track(provider: 'netease', id: '1', title: '测试曲目');

LyricDocument _document({Duration offset = Duration.zero}) {
  return LyricDocument(
    source: 'test',
    timing: LyricsTiming.line,
    offset: offset,
    lines: const <LyricLine>[
      LyricLine(start: Duration.zero, end: Duration(seconds: 5), text: '第一句'),
      LyricLine(start: Duration(seconds: 5), end: Duration(seconds: 10), text: '第二句'),
    ],
  );
}

void main() {
  group('lyricsSeekFraction', () {
    test('不可 seek 时不产生比例，点击不会制造播放', () {
      expect(
        lyricsSeekFraction(
          seekable: false,
          duration: const Duration(seconds: 30),
          position: const Duration(seconds: 10),
        ),
        isNull,
      );
    });

    test('时长未知时不产生比例', () {
      expect(
        lyricsSeekFraction(
          seekable: true,
          duration: Duration.zero,
          position: Duration.zero,
        ),
        isNull,
      );
      expect(
        lyricsSeekFraction(
          seekable: true,
          duration: const Duration(milliseconds: -1),
          position: const Duration(seconds: 3),
        ),
        isNull,
      );
    });

    test('按当前时长换算比例，试听片段越界只落到片段末尾', () {
      expect(
        lyricsSeekFraction(
          seekable: true,
          duration: const Duration(seconds: 30),
          position: const Duration(seconds: 15),
        ),
        closeTo(0.5, 1e-9),
      );
      expect(
        lyricsSeekFraction(
          seekable: true,
          duration: const Duration(seconds: 30),
          position: Duration.zero,
        ),
        0.0,
      );
      // 整曲歌词行落在 30 秒试听片段之外：只允许 seek 到片段结尾。
      expect(
        lyricsSeekFraction(
          seekable: true,
          duration: const Duration(seconds: 30),
          position: const Duration(seconds: 120),
        ),
        1.0,
      );
    });
  });

  testWidgets('歌词行点击把真实行时间点交给 onSeek', (WidgetTester tester) async {
    final LyricsController controller = LyricsController(
      repository: StaticLyricsRepository(_document()),
    );
    addTearDown(controller.dispose);

    Duration? seek;
    await tester.pumpWidget(
      MaterialApp(
        home: LyricsPage(
          controller: controller,
          track: _track,
          onSeek: (Duration value) {
            seek = value;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(seek, isNull);
    await tester.tap(find.text('第二句'));
    await tester.pump();
    expect(seek, const Duration(seconds: 5));
  });

  testWidgets('文档偏移已在行时间点内扣除，外层不再重复校正', (WidgetTester tester) async {
    final LyricsController controller = LyricsController(
      repository: StaticLyricsRepository(
        _document(offset: const Duration(seconds: 1)),
      ),
    );
    addTearDown(controller.dispose);

    Duration? seek;
    await tester.pumpWidget(
      MaterialApp(
        home: LyricsPage(
          controller: controller,
          track: _track,
          onSeek: (Duration value) {
            seek = value;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('第二句'));
    await tester.pump();
    expect(seek, const Duration(seconds: 4));
  });
}
