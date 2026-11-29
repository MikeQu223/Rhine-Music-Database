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

/// 瓦片分支的可见行窗口 `[firstRow, lastRow)`：与 painter 用同一份 `visibleRows`
/// 口径（`y = 130 - scroll + tab 行 56 + 头图 132 + section 25`，步进 = 封面 + 52）。
///
/// 测试不按「画出来的封面」反推——贴裁剪线上沿的那一行封面会被 `image()` 挡掉，
/// 但 painter 的可见行区间仍包含它；预热的目标行必须以这个区间为准。
(int firstRow, int lastRow, int tileRows, int columns) _tileWindow(
  List<PortraitDiscoverEntry> entries,
  double scroll, {
  double height = 700,
  int tabCount = 1,
}) {
  const double w = 586;
  final int columns = portraitDiscoverColumnsForWidth(w);
  final double tileStep = (w - 40) / columns;
  final double cardWidth = tileStep - 15;
  final double coverSize = math.max(72, cardWidth - 25);
  final double stride = coverSize + 52;
  final double clipTop = portraitDiscoverContentTop;
  final double contentBottom = height - 144;
  final double y =
      portraitDiscoverContentTop - scroll + ((tabCount + 3) ~/ 4) * 44 + 12 + 132 + 25;
  final int tileRows =
      entries.length <= 1 ? 0 : ((entries.length - 1 + columns - 1) ~/ columns);
  final int first = math.max(0, math.min(tileRows, ((clipTop - y) / stride).floor()));
  final int last =
      math.max(first, math.min(tileRows, ((contentBottom - y) / stride).ceil()));
  return (first, last, tileRows, columns);
}

/// 从 [row] 起按列序的全局下标（越界截断到 [count]）。
List<int> _rowOffsets(int row, int columns, int count) => <int>[
  for (int column = 0; column < columns; column += 1)
    if (1 + row * columns + column < count) 1 + row * columns + column,
];

/// 画一帧发现页并收集相邻行预热 key。
///
/// [tiles] 为 true 走「推荐歌单」瓦片分支（首条是头图），否则走 68 步进行表分支。
(PortraitCanvas, List<String>) _paintDiscoverPrefetch(
  List<PortraitDiscoverEntry> entries, {
  required int direction,
  double scroll = 0,
  double height = 700,
  bool tiles = true,
}) {
  final List<String> keys = <String>[];
  final PortraitCanvas c = _canvas(gridWidth: 586, height: height);
  paintPortraitDiscoverPage(
    c,
    tabs: <PortraitDiscoverChip>[
      PortraitDiscoverChip(
        label: tiles ? '推荐歌单' : '新歌速递',
        action: '$portraitDiscoverTabPrefix${tiles ? 'playlists' : 'charts'}',
        selected: true,
      ),
    ],
    tab: tiles ? 'playlists' : 'charts',
    entries: entries,
    scroll: scroll,
    scrollDirection: direction,
    onPrefetchImage: keys.add,
  );
  return (c, keys);
}

/// 行表页（68 步进）的滚动上界：由页面自报的 `maximumScroll`，不按条数硬算。
double _listMaximum(List<PortraitDiscoverEntry> entries) {
  double maximum = 0;
  paintPortraitDiscoverPage(
    _canvas(gridWidth: 586, height: 700),
    tabs: <PortraitDiscoverChip>[
      PortraitDiscoverChip(label: '新歌速递', action: 'a', selected: true),
    ],
    tab: 'charts',
    entries: entries,
    onLayout: (double value) => maximum = value,
  );
  return maximum;
}

Set<String> _imageKeys(PortraitCanvas c) => <String>{
  for (final List<Object?> command in c.commands)
    if (command[0] == 'image') command[1]! as String,
};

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

  // ---------------------------------------------------------------------------
  // 相邻一行预热（painter 几何，task-11）：参数 `int scrollDirection = 0` /
  // `void Function(String)? onPrefetchImage`。正方向取可见区间之后一行、负方向取
  // 之前一行、零不抢读；只对存在的那一行（按 count 截断）报 nonempty key；
  // 不发图片命令、不加命中，可见行为逐字不变。
  // ---------------------------------------------------------------------------
  test('瓦片页：scrollDirection 0 不预热（零不抢读）', () {
    final (PortraitCanvas c, List<String> keys) =
        _paintDiscoverPrefetch(_largeEntries(40), direction: 0);
    expect(keys, isEmpty);
    expect(_imageCommands(c), lessThan(40), reason: '预热不新增图片命令');
  });

  test('瓦片页：正向预热恰好可见行之后的那一行', () {
    final List<PortraitDiscoverEntry> entries = _largeEntries(40);
    final int columns = portraitDiscoverColumnsForWidth(586);
    final (PortraitCanvas visible, List<String> baseline) =
        _paintDiscoverPrefetch(entries, direction: 0);
    // 半开区间 `[firstRow, lastRow)`：正向的那一行就是 `lastRow` 本身。
    final (int _, int lastRow, _, _) = _tileWindow(entries, 0);
    final (PortraitCanvas c, List<String> keys) =
        _paintDiscoverPrefetch(entries, direction: 1);

    expect(
      keys.toSet(),
      <String>{
        for (final int offset in _rowOffsets(lastRow, columns, 40)) 'cover-$offset',
      },
      reason: '正向只能预取可见区间之后的一行，按列序取全局下标',
    );
    expect(keys.length, keys.toSet().length, reason: '预热 key 必须去重');
    expect(
      keys.toSet().intersection(_imageKeys(visible)),
      isEmpty,
      reason: '可见行封面已在画，预热不得混入',
    );
    expect(
      _imageKeys(c).intersection(keys.toSet()),
      isEmpty,
      reason: '预热行不能发图片命令（等于画到屏幕外）',
    );
    expect(_itemHits(c).length, _itemHits(visible).length, reason: '预热不得新增命中');
    expect(baseline, isEmpty);
  });

  test('瓦片页：负向预热恰好可见行之前的那一行，首屏无可预热', () {
    final List<PortraitDiscoverEntry> entries = _largeEntries(40);
    final int columns = portraitDiscoverColumnsForWidth(586);
    // 首屏：可见行从第 0 行开始，向前没有行可预热。
    final (PortraitCanvas top, List<String> none) =
        _paintDiscoverPrefetch(entries, direction: -1);
    expect(none, isEmpty, reason: '首屏没有上一行可预热');
    expect(_itemHits(top), isNotEmpty, reason: '首屏本身照常绘制');

    // 滚到中部：可见区间之前那一行才预热。
    final (PortraitCanvas visible, List<String> _) =
        _paintDiscoverPrefetch(entries, direction: 0, scroll: 600);
    final (int firstVisibleRow, int _, _, _) = _tileWindow(entries, 600);
    final (PortraitCanvas scrolled, List<String> keys) =
        _paintDiscoverPrefetch(entries, direction: -1, scroll: 600);
    expect(
      keys.toSet(),
      <String>{
        for (final int offset in _rowOffsets(firstVisibleRow - 1, columns, 40)) 'cover-$offset',
      },
      reason: '负向只预取可见区间之前的一行',
    );
    expect(
      keys.toSet().intersection(_imageKeys(scrolled)),
      isEmpty,
      reason: '预热行不能发图片命令',
    );
    expect(_itemHits(scrolled).length, _itemHits(visible).length, reason: '预热不得新增命中');
  });

  test('瓦片页：到底后正方向越界不预热，中间行按 count 截断', () {
    // 23 条 = 头图 + 22 张瓦片，586 宽三列：8 行瓦片（末行只有 1 格）。
    final List<PortraitDiscoverEntry> entries = _largeEntries(23);
    double maximum = 0;
    paintPortraitDiscoverPage(
      _canvas(gridWidth: 586, height: 700),
      tabs: const <PortraitDiscoverChip>[
        PortraitDiscoverChip(
          label: '推荐歌单',
          action: '${portraitDiscoverTabPrefix}playlists',
          selected: true,
        ),
      ],
      tab: 'playlists',
      entries: entries,
      scroll: 99999,
      onLayout: (double value) => maximum = value,
    );
    expect(maximum, greaterThan(0), reason: '滚动上界仍由完整条数推出');

    // 已滚到底：正方向没有下半行，必须零预热。
    final (PortraitCanvas _, List<String> keys) =
        _paintDiscoverPrefetch(entries, direction: 1, scroll: maximum);
    expect(keys, isEmpty, reason: '已到底时正方向没有相邻行');

    // 到底时 painter 的可见行区间已经吃掉最后一行，正方向无行可预热。
    final (int _, int lastVisible, int tileRows, int cols) = _tileWindow(entries, maximum);
    expect(lastVisible, tileRows, reason: '到底后可见区间必须覆盖末行');
    expect(_rowOffsets(tileRows - 1, cols, 23).last, 22, reason: '末行最后一格就是全局 22');
  });

  test('瓦片页：大列表预热只读相邻行，不整表扫描', () {
    final _CountingList<PortraitDiscoverEntry> entries =
        _CountingList<PortraitDiscoverEntry>(_largeEntries(1000));
    final (PortraitCanvas _, List<String> keys) =
        _paintDiscoverPrefetch(entries, direction: 1);
    expect(keys, isNotEmpty, reason: '首屏仍有下一行可预热');
    expect(entries.reads, lessThan(80), reason: '1,000 条时预热只能读相邻一行');
    expect(keys.length, lessThanOrEqualTo(6), reason: '最多一行的列数（上限 6 列）');
  });

  test('行表页：正负方向各取相邻一行，零不预热，且不发图片命令', () {
    final List<PortraitDiscoverEntry> entries = _largeEntries(200);
    final double middle = _listMaximum(entries) * .5;
    final (PortraitCanvas visible, List<String> none) =
        _paintDiscoverPrefetch(entries, direction: 0, scroll: middle, tiles: false);
    expect(none, isEmpty);
    final Set<String> visibleKeys = _imageKeys(visible);
    expect(visibleKeys, isNotEmpty, reason: '行表封面照常绘制');

    final (PortraitCanvas next, List<String> nextKeys) =
        _paintDiscoverPrefetch(entries, direction: 1, scroll: middle, tiles: false);
    final (PortraitCanvas prev, List<String> prevKeys) =
        _paintDiscoverPrefetch(entries, direction: -1, scroll: middle, tiles: false);
    expect(nextKeys, hasLength(1), reason: '行表一行只有一格，正方向恰好 1 个 key');
    expect(prevKeys, hasLength(1), reason: '行表一行只有一格，负方向恰好 1 个 key');
    expect(nextKeys.single, isNot(prevKeys.single), reason: '正负方向必须取不同行');
    expect(<String>{...nextKeys, ...prevKeys}.intersection(visibleKeys), isEmpty,
        reason: '预热不得混入可见行封面');
    expect(<String>{..._imageKeys(next), ..._imageKeys(prev)}, visibleKeys,
        reason: '预热不得改变可见行图片命令');
    expect(_itemHits(next).length, _itemHits(visible).length);
    expect(_itemHits(prev).length, _itemHits(visible).length);
  });

  test('行表页：首屏负向无可预热，末屏正向无可预热', () {
    final List<PortraitDiscoverEntry> entries = _largeEntries(200);
    final (PortraitCanvas _, List<String> top) =
        _paintDiscoverPrefetch(entries, direction: -1, tiles: false);
    expect(top, isEmpty, reason: '首屏没有上一行');
    final (PortraitCanvas _, List<String> bottom) =
        _paintDiscoverPrefetch(entries, direction: 1, scroll: _listMaximum(entries), tiles: false);
    expect(bottom, isEmpty, reason: '末屏没有下一行');
  });

  test('无封面条目永不预热（不伪造 key、不发空串）', () {
    final List<PortraitDiscoverEntry> entries = <PortraitDiscoverEntry>[
      const PortraitDiscoverEntry(index: 0, title: '头图', artist: ''),
      for (int i = 1; i < 20; i += 1)
        PortraitDiscoverEntry(index: i, title: '条目 $i', artist: ''),
    ];
    final (PortraitCanvas _, List<String> keys) = _paintDiscoverPrefetch(entries, direction: 1);
    expect(keys, isEmpty, reason: '无封面行不发预热，也不发空串');
  });
}
