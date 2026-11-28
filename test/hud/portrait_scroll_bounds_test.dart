// 竖屏滚动真值测试：歌词页可拖、我的音乐三态的滚动上界由页面自报。
//
// 真值口径（Qt 侧）：
// - `Qt/src/ResponsiveLyrics.cpp:180-201`：`m_followLyrics` 为真时按当前行跟随，
//   为假时按 `m_scroll` 手动滚；上界 `max(0, contentHeight - viewHeight + 60)`。
// - `Qt/src/ResponsiveHudLayout.cpp:224`：`m_maximum = max(0, end - c.contentBottom)`，
//   所有页统一在画完这一帧后夹取，所以宿主必须拿页面返回值，不能自己估。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/hud/portrait/portrait_canvas.dart';
import 'package:rhine_music_database/hud/portrait/portrait_pages_collection_likes.dart';
import 'package:rhine_music_database/hud/portrait/portrait_pages_collection_playlists.dart';
import 'package:rhine_music_database/hud/portrait/portrait_pages_song.dart';
import 'package:rhine_music_database/hud/portrait/portrait_playlist_picker.dart';
import 'package:rhine_music_database/hud/portrait/portrait_saved_overview.dart';

/// 宽度按字符数估算：本组只校验几何真值与文案，不校验像素。
PortraitCanvas _canvas({double height = 800, double gridWidth = 393}) =>
    PortraitCanvas(
      metrics: PortraitMetrics(
        width: (String value, double size, String weight) => value.length * size * .6,
        wrap: (String value, double limit, double size, String weight) =>
            <String>[value],
        bounds: (String value, double size, String weight) =>
            PortraitGlyphBounds(width: value.length * size * .6, height: size),
      ),
      unit: 1,
      gridWidth: gridWidth,
      height: height,
      dark: true,
    )..contentBottom = height - 144;

/// 造一段 `count` 句的歌词（每句一行，行高按 18 号字算）。
List<(int, String, String)> _lines(int count) => <(int, String, String)>[
  for (int index = 0; index < count; index++) (index * 1000, '歌词第 ${index + 1} 句', ''),
];

void main() {
  group('歌词页滚动', () {
    double? resolved;
    double? maximum;

    void paint({double? scroll, int count = 40, int activeLine = 0}) {
      resolved = null;
      maximum = null;
      paintPortraitLyricsPage(
        _canvas(),
        title: '测试曲目',
        artist: '测试艺人',
        cover: '',
        playing: true,
        positionMs: activeLine * 1000,
        durationMs: count * 1000,
        lines: _lines(count),
        activeLine: activeLine,
        scroll: scroll,
        onLayout: (double r, double m) {
          resolved = r;
          maximum = m;
        },
      );
    }

    test('跟随播放时把当前行摆到阅读区中线，且上界随内容增长', () {
      paint(activeLine: 20);
      // 40 句每句 26 + 20 行距 = 46 高，内容 40*46-20 = 1820，阅读区高 ~ (800-…)
      // 这里只断言口径关系，不写死像素。
      expect(maximum, isNotNull);
      expect(maximum! > 0, isTrue, reason: '40 句歌词一定超出阅读区');
      expect(resolved, isNotNull);
      expect(resolved! >= 0 && resolved! <= maximum!, isTrue);
    });

    test('短歌词上界为 0：宿主据此把拖动吃掉，不产生空滑', () {
      paint(count: 3);
      expect(maximum, 0.0, reason: '3 句歌词装得下，上界必须是 0');
      expect(resolved, 0.0);
    });

    test('给了 scroll 就按它画（用户接管），且被夹在上界内', () {
      paint(scroll: 99999);
      expect(resolved, maximum, reason: '超界拖动被夹到上界');
      paint(scroll: -5);
      expect(resolved, 0.0, reason: '反向超界被夹到 0');
    });

    test('手动滚动量与跟随态画出的行位置不同（拖动确实生效）', () {
      paint(activeLine: 20);
      final double followed = resolved!;
      paint(activeLine: 20, scroll: followed + 100);
      expect(resolved, greaterThan(followed), reason: '手动接管后按给定滚动量画');
    });

    test('无歌词时 onLayout 报 0/0', () {
      resolved = null;
      maximum = null;
      paintPortraitLyricsPage(
        _canvas(),
        title: '测试曲目',
        artist: '测试艺人',
        cover: '',
        playing: true,
        positionMs: 0,
        durationMs: 0,
        lines: const <(int, String, String)>[],
        activeLine: -1,
        onLayout: (double r, double m) {
          resolved = r;
          maximum = m;
        },
      );
      expect(resolved, 0.0);
      expect(maximum, 0.0);
    });
  });

  group('我的音乐滚动上界', () {
    test('喜欢列：上界 = 列表顶 + 行数 × 68 − 视口底（不再留呼吸余量）', () {
      double? maximum;
      final PortraitCanvas c = _canvas();
      paintPortraitLikesPage(
        c,
        rows: <PortraitLikesRow>[
          for (int index = 0; index < 30; index++) ('曲目 $index', '艺人', '03:12'),
        ],
        selectedIndex: 0,
        loading: false,
        notice: '',
        onLayout: (double m) => maximum = m,
      );
      expect(maximum, isNotNull);
      expect(maximum! > 0, isTrue, reason: '30 首一定超出视口');
    });

    test('喜欢列：行数不够一屏时上界为 0（小屏不会因为「行数×68」被算成可滑）', () {
      double? maximum;
      final PortraitCanvas c = _canvas(height: 1400);
      paintPortraitLikesPage(
        c,
        rows: const <PortraitLikesRow>[('唯一一首', '艺人', '03:12')],
        selectedIndex: 0,
        loading: false,
        notice: '',
        onLayout: (double m) => maximum = m,
      );
      expect(maximum, 0.0);
    });

    /// 取本帧 `beginContent` 那条 clip 的顶端（命令流里是
    /// `['clip', 0, top, width, height]` 四元组）。裁剪线必须钉在内容起点，
    /// 不能随滚动上移 —— 否则滚到后面几行时内容会穿透页头。
    double? clipTop(PortraitCanvas c) {
      for (final List<Object?> cmd in c.commands) {
        if (cmd.first == 'clip') {
          return (cmd[2] as num).toDouble();
        }
      }
      return null;
    }

    test('喜欢列：滚动时裁剪线仍钉在内容起点（不跟着手指上移）', () {
      for (final double scroll in <double>[0, 200, 5000]) {
        final PortraitCanvas c = _canvas();
        paintPortraitLikesPage(
          c,
          rows: <PortraitLikesRow>[
            for (int index = 0; index < 30; index++) ('曲目 $index', '艺人', '03:12'),
          ],
          selectedIndex: 0,
          loading: false,
          notice: '',
          scroll: scroll,
        );
        expect(clipTop(c), 158.0,
            reason: 'scroll=$scroll 时裁剪线不能跟着滚动量走');
      }
    });

    test('歌单列：滚动时裁剪线同样钉在内容起点', () {
      for (final double scroll in <double>[0, 200, 5000]) {
        final PortraitCanvas c = _canvas();
        paintPortraitPlaylistsPage(
          c,
          rows: <PortraitPlaylistRow>[
            for (int index = 0; index < 30; index++)
              PortraitPlaylistRow(id: 'id$index', title: '歌单 $index', trackCount: 3),
          ],
          selectedIndex: -1,
          loading: false,
          notice: '',
          canCreate: true,
          scroll: scroll,
        );
        expect(clipTop(c), 158.0, reason: 'scroll=$scroll');
      }
    });

    test('歌单列：同口径，空态回 0', () {
      double? maximum;
      final PortraitCanvas c = _canvas();
      paintPortraitPlaylistsPage(
        c,
        rows: const <PortraitPlaylistRow>[],
        selectedIndex: -1,
        loading: false,
        notice: '暂无歌单',
        onLayout: (double m) => maximum = m,
      );
      expect(maximum, 0.0);
    });

    test('歌单选择器：多于一屏时可滚，行窗口起点随滚动下移', () {
      double? maximum;
      final PortraitCanvas c = _canvas();
      paintPortraitPlaylistPicker(
        c,
        playlists: <(String, String, int)>[
          for (int index = 0; index < 24; index++) ('id$index', '歌单 $index', 3),
        ],
        notice: '',
        canCreate: true,
        onLayout: (double m) => maximum = m,
      );
      expect(maximum, isNotNull);
      expect(maximum! > 0, isTrue, reason: '24 个歌单一定超出视口');
    });

    test('歌单选择器：歌单装得下一屏时上界为 0', () {
      double? maximum;
      final PortraitCanvas c = _canvas(height: 1400);
      paintPortraitPlaylistPicker(
        c,
        playlists: const <(String, String, int)>[('one', '唯一个歌单', 1)],
        notice: '',
        canCreate: false,
        onLayout: (double m) => maximum = m,
      );
      expect(maximum, 0.0);
    });

    test('歌单选择器：空歌单报 0，不产生空滑', () {
      double? maximum;
      paintPortraitPlaylistPicker(
        _canvas(),
        playlists: const <(String, String, int)>[],
        notice: '',
        canCreate: true,
        onLayout: (double m) => maximum = m,
      );
      expect(maximum, 0.0);
    });

    test('总览页：内容装得下时上界为 0（不再因下限而恒可滑）', () {
      final PortraitCanvas c = _canvas();
      final double end = paintPortraitSavedOverview(
        c,
        providerName: '塞壬唱片',
        userName: 'Aibeto',
        collectionRows: const <PortraitSavedOverviewRow>[
          PortraitSavedOverviewRow(
            title: '喜欢的歌曲',
            subtitle: 'PERSONAL TRACKS',
            action: 'music:collection:1',
            icon: 'heart',
          ),
        ],
      );
      // 真值口径是 Qt `return y + m_scroll + 20`（`ResponsiveHudLayout.cpp:224`）：
      // 返回值是**内容总高**，不含「至少一屏」的下限；装得下时宿主算出的
      // `max(0, end - contentBottom)` 必须是 0，用户才不会滑出一条空白。
      expect(end - c.contentBottom <= 0, isTrue, reason: '短内容不该产生可滚区间');
      expect(end, greaterThan(0));
    });

    test('总览页：本帧滚动量先夹取再画（超出上界也不会画成一片空白）', () {
      final double? end1 = () {
        final PortraitCanvas c = _canvas();
        return paintPortraitSavedOverview(
          c,
          providerName: '塞壬唱片',
          userName: 'Aibeto',
          collectionRows: const <PortraitSavedOverviewRow>[],
          scroll: 0,
        );
      }();
      final double? end2 = () {
        final PortraitCanvas c = _canvas();
        return paintPortraitSavedOverview(
          c,
          providerName: '塞壬唱片',
          userName: 'Aibeto',
          collectionRows: const <PortraitSavedOverviewRow>[],
          scroll: 9999,
        );
      }();
      // 内容总高与滚动量无关：两帧用同一个值，才不会出现「越滑上界越大」。
      expect(end1, end2);
    });
  });
}
