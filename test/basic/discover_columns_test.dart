/// 发现页瓦片列数按页宽动态：竖屏单卡上限 150（586 网格 ⇒ 3 列，393 稿 2 列），
/// 与「收藏歌单 / 收藏专辑」封面网格共用同一个列数函数。
/// 列数一变，条目的列/行位置也要跟着换。横屏走 Qt 的 `DiscoverCard`（固定五列）。
library;


import 'dart:collection';
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/hud/portrait/portrait_canvas.dart';
import 'package:rhine_music_database/hud/portrait/portrait_discover_page.dart';
import 'package:rhine_music_database/hud/portrait/portrait_layout.dart'
    show portraitTileColumnsForWidth;
import 'package:rhine_music_database/hud/protocol/hud_hit.dart';

PortraitCanvas _canvas({required double gridWidth, required double height}) =>
    PortraitCanvas(
      metrics: PortraitMetrics(
        width: (String value, double size, String weight) =>
            value.length * size * .6,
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

List<HudHit> _paintTiles(double gridWidth) {
  final PortraitCanvas c = _canvas(gridWidth: gridWidth, height: 1400);
  final List<PortraitDiscoverEntry> entries = <PortraitDiscoverEntry>[
    for (int i = 0; i < 13; i += 1)
      PortraitDiscoverEntry(
        index: i,
        title: '条目 $i',
        artist: '艺人 $i',
      ),
  ];
  paintPortraitDiscoverPage(
    c,
    tabs: const <PortraitDiscoverChip>[
      PortraitDiscoverChip(
        label: '推荐歌单',
        action: '${portraitDiscoverTabPrefix}playlists',
        selected: true,
      ),
    ],
    tab: 'playlists',
    entries: entries,
  );
  return <HudHit>[
    for (final HudHit hit in c.hits)
      if (hit.action.startsWith(portraitDiscoverItemPrefix)) hit,
  ];
}

HudHit _tileHit(List<HudHit> hits, int index) => hits.firstWhere(
  (HudHit hit) => hit.action == '$portraitDiscoverItemPrefix$index',
);

/// 计数用的定长列表：`operator []` 每读一次 +1，写入一律抛错（测试只读）。
///
/// 发现页有 1,000 条时，旧实现先 `skip(1)`/整表遍历再按矩形裁剪，等于把整张表
/// 都 indexed 一遍；这里把「读取次数」变成可断言的上界。
class _CountingList<E> extends ListBase<E> {
  _CountingList(this.values);
  final List<E> values;
  int reads = 0;

  @override
  int get length => values.length;

  @override
  E operator [](int index) {
    reads += 1;
    return values[index];
  }

  @override
  set length(int value) => throw UnsupportedError('fixed test list');

  @override
  void operator []=(int index, E value) =>
      throw UnsupportedError('fixed test list');
}

List<PortraitDiscoverEntry> _largeEntries(int count) => <PortraitDiscoverEntry>[
  for (int i = 0; i < count; i += 1)
    PortraitDiscoverEntry(
      index: i,
      title: '条目 $i',
      artist: '艺人 $i',
      kind: i.isOdd ? 'playlist' : 'song',
      image: 'cover-$i',
    ),
];

List<HudHit> _itemHits(PortraitCanvas c) => <HudHit>[
  for (final HudHit hit in c.hits)
    if (hit.action.startsWith(portraitDiscoverItemPrefix)) hit,
];

int _imageCommands(PortraitCanvas c) => c.commands
    .where((List<Object?> command) => command[0] == 'image')
    .length;

void main() {
  test('列数按可用宽度除以单卡最大宽度 150，夹在 2..6', () {
    expect(portraitDiscoverColumnsForWidth(393), 2, reason: '393 稿两列（与 Qt 稿一致）');
    expect(portraitDiscoverColumnsForWidth(520), 3);
    expect(portraitDiscoverColumnsForWidth(586), 3, reason: '本机 586 网格三列');
    expect(portraitDiscoverColumnsForWidth(760), 4);
    expect(portraitDiscoverColumnsForWidth(900), 5);
    expect(portraitDiscoverColumnsForWidth(2000), 6, reason: '上限 6 列');
    // 与「收藏歌单 / 收藏专辑」封面网格同口径：两处列数必须永远一致。
    for (final double width in <double>[393, 520, 586, 760, 900, 2000]) {
      expect(
        portraitDiscoverColumnsForWidth(width),
        portraitTileColumnsForWidth(width),
        reason: '$width 宽：发现页与收藏列网格列数不一致',
      );
    }
  });

  test('本机竖屏格宽（586）三列：第 1..3 条同一行，第 4 条换行', () {
    final List<HudHit> hits = _paintTiles(586);
    final double step = (586 - 40) / 3;
    final HudHit first = _tileHit(hits, 1);
    final HudHit second = _tileHit(hits, 2);
    final HudHit third = _tileHit(hits, 3);
    final HudHit fourth = _tileHit(hits, 4);
    expect(first.x, 20);
    expect(second.x, closeTo(20 + step, .01));
    expect(third.x, closeTo(20 + step * 2, .01));
    expect(third.y, first.y);
    expect(fourth.x, first.x, reason: '三列时第 4 条必须换行');
    expect(fourth.y, greaterThan(first.y));
  });

  test('393 稿仍是两列，第 3 条换行', () {
    final List<HudHit> hits = _paintTiles(393);
    final double step = (393 - 40) / 2;
    final HudHit first = _tileHit(hits, 1);
    final HudHit second = _tileHit(hits, 2);
    final HudHit third = _tileHit(hits, 3);
    expect(first.x, 20);
    expect(second.x, closeTo(20 + step, .01));
    expect(second.y, first.y);
    expect(third.x, first.x);
    expect(third.y, greaterThan(first.y));
  });

  test('未触到列数上下限时步距不小于 150（宁可略宽也不多塞一列）', () {
    for (final double width in <double>[520, 586, 760, 900]) {
      final int columns = portraitDiscoverColumnsForWidth(width);
      final bool clamped = columns <= 2 || columns >= 6;
      final double tileStep = (width - 40) / columns;
      if (!clamped) {
        expect(
          tileStep,
          greaterThanOrEqualTo(portraitDiscoverTileMaxWidth - 1),
          reason: '$width 宽 / $columns 列的步距 $tileStep 小于 150：会多塞一列、卡片变小',
        );
      }
    }
  });

  test('1,000 条瓦片：只索引可见行，读取与图片命令有界，底部命中仍是全局 999', () {
    final _CountingList<PortraitDiscoverEntry> entries =
        _CountingList<PortraitDiscoverEntry>(_largeEntries(1000));
    final PortraitCanvas c = _canvas(gridWidth: 586, height: 1400);
    double maximum = 0;
    paintPortraitDiscoverPage(
      c,
      tabs: const <PortraitDiscoverChip>[
        PortraitDiscoverChip(
          label: '推荐歌单',
          action: '${portraitDiscoverTabPrefix}playlists',
          selected: true,
        ),
      ],
      tab: 'playlists',
      entries: entries,
      onLayout: (double value) => maximum = value,
    );
    expect(entries.reads, lessThan(80),
        reason: '1,000 条时整表 indexed 一遍就是全量读取；只允许可见行');
    expect(_itemHits(c).length, lessThan(40), reason: '命中按可见行裁剪，不该有 999 个');
    expect(_imageCommands(c), lessThan(40), reason: '封面命令同样按可见行有界');
    expect(maximum, greaterThan(0), reason: '滚动上界必须来自完整 1,000 条');
    expect(_tileHit(_itemHits(c), 1).x, 20, reason: '首屏第一条仍在第一列');

    // 滚到接近末尾：仍然只读可见行，且底部那条用的是全局 index 999。
    final _CountingList<PortraitDiscoverEntry> tailEntries =
        _CountingList<PortraitDiscoverEntry>(_largeEntries(1000));
    final PortraitCanvas bottom = _canvas(gridWidth: 586, height: 1400);
    paintPortraitDiscoverPage(
      bottom,
      tabs: const <PortraitDiscoverChip>[
        PortraitDiscoverChip(
          label: '推荐歌单',
          action: '${portraitDiscoverTabPrefix}playlists',
          selected: true,
        ),
      ],
      tab: 'playlists',
      entries: tailEntries,
      scroll: maximum,
      onLayout: (double _) {},
    );
    expect(tailEntries.reads, lessThan(80));
    final List<HudHit> bottomHits = _itemHits(bottom);
    expect(bottomHits, isNotEmpty, reason: '滚到底仍要有可见瓦片');
    expect(
      bottomHits.map((HudHit hit) => hit.action),
      contains('${portraitDiscoverItemPrefix}999'),
      reason: '底部可见瓦片必须保留全局 index 999',
    );
    final HudHit last = bottomHits.firstWhere(
      (HudHit hit) => hit.action == '${portraitDiscoverItemPrefix}999',
    );
    expect(last.y, greaterThan(0));
  });

  test('1,000 条行表：按 68 步进只索引可见行，命中保留全局 index', () {
    final _CountingList<PortraitDiscoverEntry> entries =
        _CountingList<PortraitDiscoverEntry>(_largeEntries(1000));
    final PortraitCanvas c = _canvas(gridWidth: 586, height: 1400);
    paintPortraitDiscoverPage(
      c,
      tabs: const <PortraitDiscoverChip>[
        PortraitDiscoverChip(
          label: '新歌速递',
          action: '${portraitDiscoverTabPrefix}charts',
          selected: true,
        ),
      ],
      tab: 'charts',
      entries: entries,
      scroll: 500 * 68,
    );
    expect(entries.reads, lessThan(80),
        reason: '行表滚到第 500 行时不该把 1,000 行全读一遍');
    final List<HudHit> hits = _itemHits(c);
    expect(hits.length, lessThan(20));
    expect(
      hits.map((HudHit hit) => hit.action),
      contains('${portraitDiscoverItemPrefix}500'),
      reason: '第 500 行必须可见且带全局 index',
    );
    expect(
      hits.map((HudHit hit) => hit.action),
      isNot(contains('${portraitDiscoverItemPrefix}0')),
      reason: '已经滚走的行不该还被画出来',
    );
  });

/// 「▶ 全部」贴整张卡片右缘；只对齐封面右侧会把长标题截成「二次元小…」。
test('播放全部按钮贴卡片右缘，标题可用宽变宽', () {
  for (final double width in <double>[393, 586, 900]) {
    final PortraitCanvas c = _canvas(gridWidth: width, height: 1400);
    final List<PortraitDiscoverEntry> entries = <PortraitDiscoverEntry>[
      PortraitDiscoverEntry(index: 0, title: '精选', artist: '艺人'),
      for (int i = 1; i < 5; i += 1)
        PortraitDiscoverEntry(
          index: i,
          title: '条目 $i',
          artist: '艺人 $i',
          kind: 'playlist',
        ),
    ];
    paintPortraitDiscoverPage(
      c,
      tabs: const <PortraitDiscoverChip>[
        PortraitDiscoverChip(
          label: '推荐歌单',
          action: '${portraitDiscoverTabPrefix}playlists',
          selected: true,
        ),
      ],
      tab: 'playlists',
      entries: entries,
    );

    final int columns = portraitDiscoverColumnsForWidth(width);
    final double tileStep = (width - 40) / columns;
    final double cardWidth = tileStep - 15;
    final double coverSize = math.max(72, cardWidth - 25);

    // 第二个条目（index=1）落在第一列，取它的播放命中矩形。
    final List<HudHit> plays = <HudHit>[
      for (final HudHit hit in c.hits)
        if (hit.action == '${portraitPlayDiscoverPrefix}1') hit,
    ];
    expect(plays, hasLength(1), reason: '$width 宽时列 1 的「▶ 全部」应恰好一个命中');
    final HudHit play = plays.single;
    final double tileLeft = 20;
    expect(play.x + play.width, closeTo(tileLeft + cardWidth, 1.5),
        reason: '$width 宽：命中右缘必须与卡片右缘对齐（cardWidth $cardWidth）');

    // 标题的绘制宽度必须比「只按封面算」更宽，且不被封面右缘截住。
    final List<List<Object?>> texts = <List<Object?>>[
      for (final List<Object?> command in c.commands)
        if (command[0] == 'text') command,
    ];
    final List<Object?> title = texts.firstWhere(
      (List<Object?> command) => command[1] == '条目 1',
      orElse: () => <Object?>[],
    );
    expect(title, isNotEmpty, reason: '$width 宽：标题必须画出来（不能被截成空）');
    final double playTextLeft = play.x + 4;
    final double titleUsed = math.max(48, playTextLeft - 6 - tileLeft);
    expect(titleUsed, greaterThan(coverSize - 40 + 1),
        reason: '$width 宽：标题可用宽应超过旧的 coverSize-40 口径');
  }
});
}
