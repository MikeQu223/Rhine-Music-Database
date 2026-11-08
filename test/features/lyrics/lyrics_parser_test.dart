/// 歌词文本解析与文档归一化：格式、排序、翻译、脏数据与来源覆盖。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/lyrics/lyrics.dart';

import 'support/lyrics_fakes.dart';

void main() {
  test('解析多时间标签、行内翻译与 offset', () {
    const raw = '[ti:测试]\n'
        '[ar:歌手]\n'
        '[offset:120]\n'
        '[00:10.50]第二句【second】\n'
        '[00:01.5][00:20.000]第一句\n'
        '[00:30]间奏';
    final document = parseLyricsText(raw, source: 'netease');

    expect(document.source, 'netease');
    expect(document.version, LyricDocument.schemaVersion);
    expect(document.timing, LyricsTiming.line);
    expect(document.offset, const Duration(milliseconds: 120));
    expect(
      document.lines.map((line) => line.text).toList(),
      <String>['第一句', '第二句', '第一句', '间奏'],
    );
    expect(
      document.lines.map((line) => line.start.inMilliseconds).toList(),
      <int>[1500, 10500, 20000, 30000],
    );
    expect(document.lines[1].translation, 'second');
    expect(document.plainText, '');
  });

  test('解析独立翻译并按 700ms 容差对齐', () {
    const raw = '[00:01]第一句\n[00:10]第二句\n[00:20]第三句';
    const translation = '[00:01]first\n[00:10]second';
    final document = parseLyricsText(raw, translation: translation);

    expect(
      document.lines.map((line) => line.translation).toList(),
      <String>['first', 'second', ''],
    );
  });

  test('没有时间轴时退化为纯文本并清掉标签', () {
    const raw = '[ti:测试]\n[ar:歌手]\n第一行\n第二行\n';
    final document = parseLyricsText(raw);

    expect(document.timing, LyricsTiming.none);
    expect(document.lines, isEmpty);
    expect(document.plainText, '第一行\n第二行');
  });

  test('过滤署名行，纯音乐标记不构成时间轴', () {
    const raw = '[00:00]作词：某人\n[00:05]正文\n[00:10]纯音乐\n';
    final document = parseLyricsText(raw);

    expect(document.timing, LyricsTiming.line);
    expect(
      document.lines.map((line) => line.text).toList(),
      <String>['正文', '纯音乐'],
    );
  });

  test('只有署名与纯音乐时退化为纯文本', () {
    const raw = '[00:00]作曲：某人\n[00:05]纯音乐\n';
    final document = parseLyricsText(raw);

    expect(document.timing, LyricsTiming.none);
    expect(document.lines, isEmpty);
    expect(document.plainText, contains('作曲：某人'));
  });

  test('offset 越界归零，边界值与非法值', () {
    expect(
      parseLyricsText('[offset:10000]\n[00:01]a\n[00:02]b').offset,
      const Duration(seconds: 10),
    );
    expect(
      parseLyricsText('[offset:-10000]\n[00:01]a\n[00:02]b').offset,
      const Duration(seconds: -10),
    );
    expect(
      parseLyricsText('[offset:10001]\n[00:01]a\n[00:02]b').offset,
      Duration.zero,
    );
    expect(
      parseLyricsText('[offset:oops]\n[00:01]a\n[00:02]b').offset,
      Duration.zero,
    );
  });

  test('解码实体并统一换行', () {
    const raw = '[00:01]A &amp; B &#x4F60;\r\n[00:02]C &lt; D';
    final document = parseLyricsText(raw);

    expect(document.lines.first.text, 'A & B 你');
    expect(document.lines.last.text, 'C < D');
  });

  test('同一时间点保持输入顺序', () {
    const raw = '[00:01]甲\n[00:01]乙\n[00:02]丙';
    final document = parseLyricsText(raw);

    expect(
      document.lines.map((line) => line.text).toList(),
      <String>['甲', '乙', '丙'],
    );
  });

  test('解析 YRC 词级时间轴', () {
    const raw = '[1000,500](1000,200,0)你(1200,300,0)好\n'
        '[2000,500](2000,250,0)再(2250,250,0)见\n';
    final document = parseLyricsText(raw, format: LyricTextFormat.yrc);

    expect(document.timing, LyricsTiming.word);
    expect(document.lines.length, 2);
    expect(document.lines.first.text, '你好');
    expect(document.lines.first.end, const Duration(milliseconds: 1500));
    expect(
      document.lines.first.words.map((word) => word.start.inMilliseconds).toList(),
      <int>[1000, 1200],
    );
    expect(document.lines.first.words.last.end,
        const Duration(milliseconds: 1500));
  });

  test('解析 KRC 相对词起点', () {
    const raw = '[5000,1000]<0,300,0>你<300,700,0>好\n'
        '[8000,500]<0,500,0>再\n';
    final document = parseLyricsText(raw, format: LyricTextFormat.krc);

    expect(document.timing, LyricsTiming.word);
    expect(document.lines.first.start, const Duration(seconds: 5));
    expect(document.lines.first.end, const Duration(seconds: 6));
    expect(
      document.lines.first.words.map((word) => word.start.inMilliseconds).toList(),
      <int>[5000, 5300],
    );
  });

  test('YRC 缺少词级时间时回退到原文 LRC', () {
    const input = '[1000,500]词级坏行';
    const original = '[00:01]第一句\n[00:02]第二句';
    final document = parseLyricsText(
      input,
      format: LyricTextFormat.yrc,
      original: original,
    );

    expect(document.timing, LyricsTiming.line);
    expect(
      document.lines.map((line) => line.text).toList(),
      <String>['第一句', '第二句'],
    );
    expect(document.plainText, '');
  });

  test('YRC 无法形成时间轴时纯文本取原文', () {
    const input = '[1000,500](1000,200,0)你';
    const original = '[00:01]第一句\n[00:02]第二句';
    final document = parseLyricsText(
      input,
      format: LyricTextFormat.yrc,
      original: original,
    );

    expect(document.timing, LyricsTiming.none);
    expect(document.lines, isEmpty);
    expect(document.plainText, '第一句\n第二句');
    expect(document.plainText, isNot(contains('(1000')));
  });

  test('去掉文件头 BOM 后仍能解析首行', () {
    const raw = '\uFEFF[00:01]第一句\n[00:02]第二句';
    final document = parseLyricsText(raw);

    expect(
      document.lines.map((line) => line.text).toList(),
      <String>['第一句', '第二句'],
    );
  });

  test('归一化排序、去重、过滤坏行坏词并夹取偏移', () {
    final document = LyricDocument(
      source: 'netease',
      timing: LyricsTiming.word,
      offset: const Duration(seconds: 20),
      lines: <LyricLine>[
        LyricLine(
          start: const Duration(seconds: 5),
          end: const Duration(seconds: 4),
          text: '第二句',
          words: <LyricWord>[
            const LyricWord(
              start: Duration(seconds: 6),
              end: Duration(milliseconds: 5900),
              text: '坏',
            ),
            const LyricWord(
              start: Duration(milliseconds: 5200),
              end: Duration(milliseconds: 5300),
              text: '好',
            ),
          ],
        ),
        const LyricLine(start: Duration(seconds: 1), text: '第一句'),
        const LyricLine(start: Duration(seconds: 1), text: '第一句'),
        const LyricLine(
          start: Duration(milliseconds: -5),
          text: '负数',
        ),
      ],
    );

    final normalized = normalizeLyricDocument(document);

    expect(normalized.lines.length, 2);
    expect(
      normalized.lines.map((line) => line.text).toList(),
      <String>['第一句', '第二句'],
    );
    expect(normalized.lines.last.end, isNull);
    expect(
      normalized.lines.last.words.map((word) => word.text).toList(),
      <String>['好'],
    );
    expect(normalized.offset, const Duration(seconds: 10));
    expect(normalized.timing, LyricsTiming.word);
  });

  test('词级文档没有合法词时降级为行级', () {
    final document = LyricDocument(
      source: 'x',
      timing: LyricsTiming.word,
      lines: <LyricLine>[
        const LyricLine(
          start: Duration(seconds: 1),
          text: '一句',
          words: <LyricWord>[
            LyricWord(
              start: Duration(seconds: 1),
              end: Duration(milliseconds: 900),
              text: '坏',
            ),
          ],
        ),
      ],
    );

    expect(normalizeLyricDocument(document).timing, LyricsTiming.line);
  });

  test('缺失 timing 的文档按内容推断为行级', () {
    final document = LyricDocument(
      source: 'x',
      lines: <LyricLine>[
        const LyricLine(start: Duration(seconds: 1), text: '一句'),
        const LyricLine(start: Duration(seconds: 2), text: '二句'),
      ],
    );

    expect(normalizeLyricDocument(document).timing, LyricsTiming.line);
  });

  test('归一化仓库保留空结果并覆盖来源', () async {
    final track = Track(
      provider: MusicProvider.netease.wire,
      id: 't1',
      title: '曲目',
    );
    final inner = FakeLyricsRepository(
      document: LyricDocument(
        source: 'netease',
        lines: <LyricLine>[
          const LyricLine(start: Duration(seconds: 2), text: 'b'),
          const LyricLine(start: Duration(seconds: 1), text: 'a'),
        ],
      ),
    );
    final repository = NormalizingLyricsRepository(inner);

    final document = await repository.fetch(track, source: 'qq');
    expect(document!.source, 'qq');
    expect(document.timing, LyricsTiming.line);
    expect(
      document.lines.map((line) => line.text).toList(),
      <String>['a', 'b'],
    );
    expect(inner.sources, <String?>['qq']);

    inner.document = null;
    expect(await repository.fetch(track), isNull);
  });
}
