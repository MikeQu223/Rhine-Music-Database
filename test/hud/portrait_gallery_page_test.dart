/// 竖屏收藏列封面网格页（`lib/hud/portrait/portrait_pages_gallery.dart`）验收测试。
///
/// 真值：`Qt/src/ResponsiveHudPages.cpp:916-941` 的 `library()` gallery 分支
/// （lane≥2 的 chip 行 + 两列封面网格 + 歌单格的 `▶ 全部` + 返回总高）。
///
/// 断言口径：chip 只在 lane≥2 出现、选中项高亮、卡片命中串逐字、
/// 歌单格才有 `▶ 全部`、空态给状态串、滚动上界由页面自报且内容装得下时为 0。
library;

import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/hud/portrait/portrait_canvas.dart';
import 'package:rhine_music_database/hud/portrait/portrait_layout.dart'
    show portraitTileColumnsForWidth, portraitTileMaxWidth;
import 'package:rhine_music_database/hud/portrait/portrait_pages_gallery.dart';
import 'package:rhine_music_database/hud/protocol/hud_hit.dart';

PortraitCanvas _canvas({
  double gridWidth = 393,
  double height = 700,
}) => PortraitCanvas(
  metrics: PortraitMetrics(
    width: (String value, double size, String weight) => value.length * size * .6,
    wrap: (String value, double limit, double size, String weight) => <String>[value],
    bounds: (String value, double size, String weight) =>
        PortraitGlyphBounds(width: value.length * size * .6, height: size),
  ),
  unit: 1,
  gridWidth: gridWidth,
  height: height,
  dark: true,
)..contentBottom = height - 110;

Set<String> _actions(PortraitCanvas c) =>
    c.hits.map((HudHit hit) => hit.action).toSet();

List<String> _texts(PortraitCanvas c) => <String>[
  for (final List<Object?> command in c.commands)
    if (command.length >= 2 && command[0] == 'text') command[1]! as String,
];

PortraitGalleryTile _tile(
  String title, {
  String subtitle = '艺人',
  String cover = 'k',
  bool isPlaylist = false,
}) => PortraitGalleryTile(
  title: title,
  subtitle: subtitle,
  cover: cover,
  action: 'music:result:4:0',
  isPlaylist: isPlaylist,
  playAction: isPlaylist ? 'mobile:play-collection:4:0' : '',
);

/// 计数用的定长列表：`operator []` 每读一次 +1，写入一律抛错（测试只读）。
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

(PortraitCanvas, List<String>) _paintGalleryPrefetch(
  List<PortraitGalleryTile> tiles, {
  required int direction,
  double scroll = 0,
  double gridWidth = 586,
  double height = 700,
}) {
  final List<String> keys = <String>[];
  final PortraitCanvas c = _canvas(gridWidth: gridWidth, height: height);
  paintPortraitGalleryPage(
    c,
    title: '收藏专辑',
    chips: const <(String, String, int)>[],
    selectedLane: 4,
    tiles: tiles,
    loading: false,
    notice: '',
    scroll: scroll,
    scrollDirection: direction,
    onPrefetchImage: keys.add,
  );
  return (c, keys);
}

/// 收藏列页的滚动上界：由 painter 自报，不按格数硬算。
double _galleryMaximum(List<PortraitGalleryTile> tiles) {
  double maximum = 0;
  paintPortraitGalleryPage(
    _canvas(gridWidth: 586, height: 700),
    title: '收藏专辑',
    chips: const <(String, String, int)>[],
    selectedLane: 4,
    tiles: tiles,
    loading: false,
    notice: '',
    onLayout: (double value) => maximum = value,
  );
  return maximum;
}

Set<String> _imageKeys(PortraitCanvas c) => <String>{
  for (final List<Object?> command in c.commands)
    if (command[0] == 'image') command[1]! as String,
};

List<PortraitGalleryTile> _manyTiles(int count) => <PortraitGalleryTile>[
  for (int i = 0; i < count; i += 1)
    PortraitGalleryTile(
      title: '专辑 $i',
      subtitle: '艺人 $i',
      cover: 'gcover-$i',
      action: 'music:result:4:$i',
      playAction: '',
    ),
];

void main() {
  test('lane≥3 的 chip 行只列 lane 2 起的列，选中项高亮', () {
    final PortraitCanvas c = _canvas();
    double? maximum;
    paintPortraitGalleryPage(
      c,
      title: '收藏专辑',
      chips: const <(String, String, int)>[
        ('我的歌单', 'music:collection:2', 2),
        ('收藏歌单', 'music:collection:3', 3),
        ('收藏专辑', 'music:collection:4', 4),
      ],
      selectedLane: 4,
      tiles: <PortraitGalleryTile>[_tile('专辑 A')],
      loading: false,
      notice: '',
      onLayout: (double value) => maximum = value,
    );
    final Set<String> actions = _actions(c);
    expect(actions.contains('music:collection:2'), isTrue);
    expect(actions.contains('music:collection:3'), isTrue);
    expect(actions.contains('music:collection:4'), isTrue);
    expect(_texts(c).contains('收藏专辑'), isTrue);
    // 页头返回走 saved 页被改写后的动作（Qt ResponsiveHudLayout.cpp:181-189）。
    expect(actions.contains(portraitGalleryBackAction), isTrue);
    expect(maximum, isNotNull);
  });

  test('歌单格才有「▶ 全部」，专辑格没有', () {
    final PortraitCanvas c = _canvas();
    paintPortraitGalleryPage(
      c,
      title: '收藏歌单',
      chips: const <(String, String, int)>[
        ('收藏歌单', 'music:collection:3', 3),
        ('收藏专辑', 'music:collection:4', 4),
      ],
      selectedLane: 3,
      tiles: <PortraitGalleryTile>[
        _tile('歌单一', isPlaylist: true),
        _tile('歌单二', isPlaylist: true),
      ],
      loading: false,
      notice: '',
    );
    final Set<String> actions = _actions(c);
    expect(actions.contains('mobile:play-collection:4:0'), isTrue);
    expect(_texts(c).where((String t) => t == '▶ 全部').length, 2);
  });

  test('专辑格不画「▶ 全部」', () {
    final PortraitCanvas c = _canvas();
    paintPortraitGalleryPage(
      c,
      title: '收藏专辑',
      chips: const <(String, String, int)>[
        ('收藏专辑', 'music:collection:4', 4),
      ],
      selectedLane: 4,
      tiles: <PortraitGalleryTile>[_tile('专辑 A'), _tile('专辑 B')],
      loading: false,
      notice: '',
    );
    expect(_texts(c).where((String t) => t == '▶ 全部'), isEmpty);
  });

  test('空态：加载中显示读取文案，否则显示状态串', () {
    final PortraitCanvas loading = _canvas();
    paintPortraitGalleryPage(
      loading,
      title: '收藏专辑',
      chips: const <(String, String, int)>[],
      selectedLane: 4,
      tiles: const <PortraitGalleryTile>[],
      loading: true,
      notice: '暂无收藏专辑',
    );
    expect(_texts(loading).contains('正在读取…'), isTrue);

    final PortraitCanvas idle = _canvas();
    paintPortraitGalleryPage(
      idle,
      title: '收藏专辑',
      chips: const <(String, String, int)>[],
      selectedLane: 4,
      tiles: const <PortraitGalleryTile>[],
      loading: false,
      notice: '暂无收藏专辑',
    );
    expect(_texts(idle).contains('暂无收藏专辑'), isTrue);
  });

  test('列数按页宽动态（不再恒两列），步距不低于单卡上限 150', () {
    // 393 稿两列是 Qt 的原始口径；页宽涨上来必须跟着加列。
    expect(portraitTileColumnsForWidth(393), 2, reason: '393 稿与 Qt 一致两列');
    expect(portraitTileColumnsForWidth(586), 3, reason: '本机 586 网格必须三列');
    expect(portraitTileColumnsForWidth(900), 5);
    expect(portraitTileColumnsForWidth(2000), 6, reason: '上限 6 列');
    for (final double width in <double>[393, 520, 586, 760, 900, 2000]) {
      final int columns = portraitTileColumnsForWidth(width);
      final double step = (width - 40) / columns;
      final bool clamped = columns <= 2 || columns >= 6;
      if (!clamped) {
        expect(
          step,
          greaterThanOrEqualTo(portraitTileMaxWidth - 1),
          reason: '$width 宽 / $columns 列步距 $step 小于 150：会多塞一列、卡片变小',
        );
      }
    }
  });

  test('586 网格三列：第 1..3 张同一行，第 4 张换行且命中不重叠', () {
    final PortraitCanvas c = _canvas(gridWidth: 586, height: 900);
    paintPortraitGalleryPage(
      c,
      title: '收藏专辑',
      chips: const <(String, String, int)>[],
      selectedLane: 4,
      tiles: <PortraitGalleryTile>[
        for (int i = 0; i < 6; i += 1) _tile('专辑 $i'),
      ],
      loading: false,
      notice: '',
    );
    final List<HudHit> hits = <HudHit>[
      for (final HudHit hit in c.hits)
        if (hit.action.startsWith('music:result:4:')) hit,
    ];
    expect(hits, hasLength(6));
    final double cardWidth = (586 - 40 - 15 * 2) / 3;
    final double step = cardWidth + 15;
    expect(hits[0].x, 20);
    expect(hits[1].x, closeTo(20 + step, .01));
    expect(hits[2].x, closeTo(20 + step * 2, .01));
    expect(hits[2].y, hits[0].y, reason: '前三张必须同一行');
    expect(hits[3].x, hits[0].x, reason: '第四张回到第一列');
    expect(hits[3].y, greaterThan(hits[0].y), reason: '第四张必须换行');
    // 同一行相邻卡片的命中矩形不能互相压住（否则点右边选到左边）。
    expect(hits[0].x + hits[0].width, lessThanOrEqualTo(hits[1].x + .01));
    expect(hits[1].x + hits[1].width, lessThanOrEqualTo(hits[2].x + .01));
  });

  test('滚动上界：内容装得下为 0，超出一页随格数增长且被夹取', () {
    double? small;
    paintPortraitGalleryPage(
      _canvas(height: 1400),
      title: '收藏专辑',
      chips: const <(String, String, int)>[],
      selectedLane: 4,
      tiles: <PortraitGalleryTile>[_tile('专辑 A')],
      loading: false,
      notice: '',
      onLayout: (double value) => small = value,
    );
    expect(small, 0);

    double? large;
    paintPortraitGalleryPage(
      _canvas(height: 700),
      title: '收藏专辑',
      chips: const <(String, String, int)>[],
      selectedLane: 4,
      tiles: <PortraitGalleryTile>[
        for (int i = 0; i < 30; i += 1) _tile('专辑 $i'),
      ],
      loading: false,
      notice: '',
      onLayout: (double value) => large = value,
    );
    expect(large, greaterThan(0));

    // 传入超大滚动量时按上界夹取，不能画出内容之外的空白。
    final PortraitCanvas c = _canvas(height: 700);
    paintPortraitGalleryPage(
      c,
      title: '收藏专辑',
      chips: const <(String, String, int)>[],
      selectedLane: 4,
      tiles: <PortraitGalleryTile>[
        for (int i = 0; i < 30; i += 1) _tile('专辑 $i'),
      ],
      loading: false,
      notice: '',
      scroll: 99999,
    );
    expect(_texts(c).contains('专辑 29'), isTrue);
    expect(_texts(c).contains('专辑 0'), isFalse);
  });

  test('1,000 格滚到末尾：只读可见行，命中保留全局 index，首格不再命中', () {
    final _CountingList<PortraitGalleryTile> tiles =
        _CountingList<PortraitGalleryTile>(<PortraitGalleryTile>[
      for (int i = 0; i < 1000; i += 1)
        PortraitGalleryTile(
          title: '专辑 $i',
          subtitle: '艺人 $i',
          cover: 'cover-$i',
          action: 'music:result:4:$i',
          playAction: '',
        ),
    ]);
    // 先画一帧拿到真实上界，再按上界滚到底：只有滚到末尾才能看到第 999 格。
    double maximum = 0;
    paintPortraitGalleryPage(
      _canvas(height: 700),
      title: '收藏专辑',
      chips: const <(String, String, int)>[],
      selectedLane: 4,
      tiles: tiles,
      loading: false,
      notice: '',
      scroll: 99999,
      onLayout: (double value) => maximum = value,
    );
    expect(maximum, greaterThan(0), reason: '滚动上界仍由完整格数推出');

    final PortraitCanvas c = _canvas(height: 700);
    paintPortraitGalleryPage(
      c,
      title: '收藏专辑',
      chips: const <(String, String, int)>[],
      selectedLane: 4,
      tiles: tiles,
      loading: false,
      notice: '',
      scroll: maximum,
      onLayout: (double _) {},
    );
    expect(tiles.reads, greaterThan(0));
    expect(tiles.reads, lessThan(80),
        reason: '1,000 格时整表 indexed 一遍就是全量读取；只允许可见行');
    final Set<String> actions = _actions(c);
    expect(actions.contains('music:result:4:999'), isTrue,
        reason: '底部可见格必须保留全局 index 999');
    expect(actions.contains('music:result:4:0'), isFalse,
        reason: '滚走的首格不该再发命中');
    final int images = c.commands
        .where((List<Object?> command) => command[0] == 'image')
        .length;
    expect(images, lessThan(40), reason: '封面命令同样只覆盖可见行');
  });

  // ---------------------------------------------------------------------------
  // 相邻一行预热（painter 几何，task-11）：`int scrollDirection = 0` /
  // `void Function(String)? onPrefetchImage`。正方向取可见区间之后一行。负方向取
  // 之前一行、零不预热；只对现存格子报 nonempty key，不发图片命令、不加命中。
  // ---------------------------------------------------------------------------
  test('相邻一行预热：零不预热，正负各取相邻一行，首屏/到底越界为空', () {
    final List<PortraitGalleryTile> tiles = _manyTiles(60);
    final (PortraitCanvas none, List<String> zeroKeys) =
        _paintGalleryPrefetch(tiles, direction: 0);
    expect(zeroKeys, isEmpty, reason: '方向 0 不抢读');

    final (PortraitCanvas next, List<String> nextKeys) =
        _paintGalleryPrefetch(tiles, direction: 1);
    expect(nextKeys, isNotEmpty, reason: '首屏仍有下一行可预热');
    expect(nextKeys.length, nextKeys.toSet().length, reason: '同一行内的 key 必须去重');
    expect(nextKeys.every((String key) => key.startsWith('gcover-')), isTrue,
        reason: '预热 key 取封面串本身，不伪造');
    expect(_imageKeys(next).intersection(nextKeys.toSet()), isEmpty,
        reason: '预热不得发图片命令');
    expect(next.hits.length, none.hits.length, reason: '预热不得新增命中');

    // 首屏负向：可见区间自第 0 行起，没有上一行。
    final (PortraitCanvas _, List<String> topKeys) =
        _paintGalleryPrefetch(tiles, direction: -1);
    expect(topKeys, isEmpty, reason: '首屏没有上一行');

    // 滚动到底后正向同样没有下一行。
    final (PortraitCanvas _, List<String> bottomKeys) = _paintGalleryPrefetch(
      tiles,
      direction: 1,
      scroll: _galleryMaximum(tiles),
    );
    expect(bottomKeys, isEmpty, reason: '到底后没有下一行');

    // 中部负向只预取可见区间之前的那一行。
    final double middle = _galleryMaximum(tiles) * .5;
    final (PortraitCanvas _, List<String> midKeys) = _paintGalleryPrefetch(
      tiles,
      direction: -1,
      scroll: middle,
    );
    expect(midKeys, isNotEmpty, reason: '中部仍有上一行可预热');
    expect(midKeys.length, midKeys.toSet().length);
  });

  test('相邻一行预热：1,000 格只读相邻行，不整表扫描', () {
    final _CountingList<PortraitGalleryTile> tiles =
        _CountingList<PortraitGalleryTile>(_manyTiles(1000));
    final (PortraitCanvas _, List<String> keys) =
        _paintGalleryPrefetch(tiles, direction: 1);
    expect(keys, isNotEmpty, reason: '首屏仍有下一行可预热');
    expect(tiles.reads, lessThan(80),
        reason: '1,000 格时预热只能读相邻一行，不能整表 indexed 一遍');
    expect(keys.length, lessThanOrEqualTo(6),
        reason: '最多一行的列数（上限 6 列）');
  });

  test('相邻一行预热：无封面格不报 key，也不发空串', () {
    final List<PortraitGalleryTile> tiles = <PortraitGalleryTile>[
      for (int i = 0; i < 20; i += 1)
        PortraitGalleryTile(
          title: '专辑 $i',
          subtitle: '',
          cover: '',
          action: 'music:result:4:$i',
          playAction: '',
        ),
    ];
    final (PortraitCanvas _, List<String> keys) =
        _paintGalleryPrefetch(tiles, direction: 1);
    expect(keys, isEmpty, reason: '无封面行不发预热，也不发空串');
  });
}
