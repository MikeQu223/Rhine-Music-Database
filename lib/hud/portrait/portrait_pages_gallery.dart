/// 竖屏（compact）「收藏歌单/收藏专辑」封面网格页：命令流排版，不建 widget。
///
/// 真源是 `Qt/src/ResponsiveHudPages.cpp:916-941` 的 `library()` gallery 分支：
/// ```
/// for (int index = 2; index < columns.size(); ++index)
///     c.chip({20 + (index - 2) * 120., y, 113, 36}, columns[index], "music:collection:" + index,
///            s["musicCollection"].toInt() == index);
/// y += 53;
/// for (int index = 0; index < entries.size(); ++index) {
///     row = entry["index"];  x = 20 + (row % 2) * 184.;  top = y + (row / 2) * 224.;
///     cover(c, value["image"], {x, top, 169, 169});
///     c.text(value["title"], x, top + 179, 13, 104, "demibold");
///     c.text(value["artist"], x, top + 201, 10, 169, "regular", muted);
///     c.hit({x, top, 169, 217}, entry["action"], value["title"]);
///     if (value["kind"] == "playlist") {
///         c.text("▶ 全部", x + 114, top + 180, 9, 55);
///         c.hit({x + 110, top + 169, 59, 44}, collectionPlayRoute(value), "播放全部");
///     }
/// }
/// return y + m_scroll + ((resultCount + 1) / 2) * 224 + 20;
/// ```
/// 393 网格下卡片 169、卡间距 15、列距 184 = 169 + 15，行距 224 = 169 + 55。
/// 这里把 169 换成 `(gridWidth - 40 - 15) / 2`（页宽变宽时两列仍铺满），
/// 标题/艺人/命中/行距的**相对偏移**（+10 / +32 / +48 / +55）原样保留。
///
/// 列数与发现页同口径：都走 [portraitTileColumnsForWidth]（单卡上限
/// [portraitTileMaxWidth] = 150，2..6 列）。Qt 稿的卡宽 169 就是「393 页宽两列」的
/// 结果；页宽涨到 586 网格后仍钉死两列会把卡片拉到 265 宽，一格比 393 稿两格还宽。
///
/// 与 Qt 的另一处差异：chip 行写死 `(index-2)*120`、宽 113，页宽变宽后
/// 四个 chip 挤在左半屏；这里按页宽均分（`(gridWidth-40)/n`），同
/// `lib/hud/portrait/portrait_pages_search_kinds.dart` 的 indexTab 做法。
library;

import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'portrait_canvas.dart';
import 'portrait_layout.dart';

/// 网格里的一格：标题、副标题（艺人或歌单说明）、封面 key、命中动作、是否歌单。
class PortraitGalleryTile {
  const PortraitGalleryTile({
    required this.title,
    required this.subtitle,
    required this.cover,
    required this.action,
    this.isPlaylist = false,
    this.playAction = '',
  });

  /// 主标题（Qt `value["title"]`）。
  final String title;

  /// 副标题（Qt `value["artist"]`；专辑列是艺人，歌单列是说明串）。
  final String subtitle;

  /// 封面 key（`BasicCoverImages` 的 key，空串 = 无图，不画占位）。
  final String cover;

  /// 卡片命中动作（Qt `entry["action"]`，竖屏是 `music:result:<lane>:<index>`）。
  final String action;

  /// 是否为歌单（只有歌单格才画 `▶ 全部`，Qt 的 `if (value["kind"] == "playlist")`）。
  final bool isPlaylist;

  /// `▶ 全部` 的动作（Qt `collectionPlayRoute(value)` = `mobile:play-collection:<json>`）。
  final String playAction;
}

/// 「封面网格」页的返回动作：Qt 把 saved 页的 `close-modal` 改写成 `mobile:mine`
/// （`Qt/src/ResponsiveHudLayout.cpp:181-189`）。
const String portraitGalleryBackAction = 'mobile:mine';

/// 画一页封面网格。
///
/// [title] 是页头标题（= 当前列名，Qt 由 `arrange()` 的页头画）。
/// [chips] 是 lane≥2 的切换 chip（Qt 从 columns[2] 起），[chipLane] 用来对位
/// （`list[0]` 对应 lane [chipLaneBase]）。
/// [selectedLane] 决定哪个 chip 高亮。
///
/// [onLayout] 回存本帧算出的滚动上界（`max(0, 内容总高 - 内容底)`），
/// 与 Qt `ResponsiveHudLayout.cpp:224` 的 `m_maximum = max(0, end - contentBottom)` 同源。
/// 宿主不能自己按「格数 × 224 − 半屏」估算：小屏会算成拖不动、大屏会算成无限滑。
void paintPortraitGalleryPage(
  PortraitCanvas c, {
  required String title,
  required List<(String label, String action, int lane)> chips,
  required int selectedLane,
  required List<PortraitGalleryTile> tiles,
  required bool loading,
  required String notice,
  double scroll = 0,
  /// 相邻一行封面预热方向：`>0` 取可见区间之后一行、`<0` 取之前一行、`0` 不预热。
  ///
  /// 与发现页同口径：只读可见行区间之外的那一行，不新增任何绘制命令或命中。
  int scrollDirection = 0,
  /// 收集相邻行封面 key 的回调；`null` 时完全不做预热。
  void Function(String key)? onPrefetchImage,
  void Function(double maximumScroll)? onLayout,
}) {
  final double w = c.gridWidth;
  c.fill(Rect.fromLTWH(0, 0, w, math.max(0, c.height)), c.paper);
  c.header(title, back: true, backAction: portraitGalleryBackAction);

  // 内容起点：与 saved 其他列相同的 158（Qt `library()` 的 `y = 158 - m_scroll`），
  // 矮屏按比例收，避免 chip 行直接落到裁剪线以下。
  final double top = math.min(158.0, math.max(0.0, c.height * .22));
  final double bottom = math.max(top + 60, math.min(c.contentBottom, c.height) - 6);

  // 卡片：Qt 稿 169 = (353 - 15) / 2（393 两列），这里按同一间距换成动态列数。
  const double gap = 15;
  final int columns = portraitTileColumnsForWidth(w);
  final double cardWidth = math.max(80.0, (w - 40 - gap * (columns - 1)) / columns);
  final double columnStep = cardWidth + gap;
  const double titleDy = 10;
  const double artistDy = 32;
  const double hitHeight = 48;
  final double stride = cardWidth + 55;
  final double chipRow = chips.isEmpty ? 0 : 53;

  final int rows = (tiles.length + columns - 1) ~/ columns;
  final double contentHeight =
      top + chipRow + (tiles.isEmpty ? 60 : rows * stride) + 20;
  final double maximum = math.max(0.0, contentHeight - bottom);
  final double offset = scroll.clamp(0.0, maximum);

  double y = top - offset;
  // chip 行：按页宽均分（Qt 的 `(index-2)*120` 在宽页上会挤在一起）。
  if (chips.isNotEmpty) {
    final double cell = (w - 40) / chips.length;
    for (int i = 0; i < chips.length; i += 1) {
      final (String label, String action, int lane) chip = chips[i];
      c.chip(
        Rect.fromLTWH(20 + cell * i, y, cell - 7, 36),
        chip.$1,
        chip.$2,
        selected: chip.$3 == selectedLane,
      );
    }
    y += 53;
  }

  // 裁剪线固定在内容起点（Qt `arrange` 在调 painter 前就把裁剪区定成 158），
  // 传含 `-offset` 的 y 会让裁剪线跟着上爬、chip 与标题穿透页头。
  final double previousBottom = c.contentBottom;
  c.contentBottom = bottom;
  c.beginContent(top);
  if (tiles.isEmpty) {
    c.text(loading ? '正在读取…' : notice, 20, y + 8, size: 12, width: w - 40, color: c.muted);
  } else {
    // 行数按**完整格数**算（内容总高/滚动上界口径不变），但只索引可见行：
    // 旧写法整表遍历再 `continue` 判裁剪，千格收藏列会把整张表读一遍。
    final int tileRows = (tiles.length + columns - 1) ~/ columns;
    final (int first, int last) = c.visibleRows(y, stride, tileRows);
    // 相邻一行预热：只取可见区间之外那一行的现存格子，最多一行，不整表扫描。
    final int? prefetchRow = _adjacentRow(scrollDirection, first, last, tileRows);
    if (prefetchRow != null && onPrefetchImage != null) {
      final Set<String> seen = <String>{};
      for (int column = 0; column < columns; column += 1) {
        final int index = prefetchRow * columns + column;
        if (index >= tiles.length) break;
        final String key = tiles[index].cover;
        if (key.isNotEmpty && seen.add(key)) onPrefetchImage(key);
      }
    }
    for (int row = first; row < last; row += 1) {
      for (int column = 0; column < columns; column += 1) {
        final int index = row * columns + column;
        if (index >= tiles.length) break;
        final PortraitGalleryTile tile = tiles[index];
        final double x = 20 + column * columnStep;
        final double tileTop = y + row * stride;
        // Qt `cover()` 对任何 key 都先画一块 surface 底、再贴图（ResponsiveHudCanvas.cpp
        // 的 `cover`）。这里必须先铺底：封面像素是**异步**解码的（`BasicCoverImages`
        // 首帧返回 null），只画 image 并等它到位会让整页头几帧是纯纸色，
        // 实机上就是「封面网格一片空白」（收藏歌单尤其明显，本机无缓存）。
        c.fill(Rect.fromLTWH(x, tileTop, cardWidth, cardWidth), c.surface);
        if (tile.cover.isNotEmpty) {
          c.image(tile.cover, Rect.fromLTWH(x, tileTop, cardWidth, cardWidth));
        }
        // 标题宽度：歌单格要让出右侧的 `▶ 全部`（Qt 的 104 就是这么来的：
        // 169 - 65），专辑格吃满卡宽。
        final double textWidth = tile.isPlaylist
            ? math.max(48.0, cardWidth - 65)
            : cardWidth;
        c.text(tile.title, x, tileTop + titleDy + cardWidth, size: 13,
            width: textWidth, weight: 'demibold');
        c.text(tile.subtitle, x, tileTop + artistDy + cardWidth, size: 10,
            width: cardWidth, color: c.muted);
        c.hit(
          Rect.fromLTWH(x, tileTop, cardWidth, cardWidth + hitHeight),
          tile.action,
          tile.title,
        );
        if (tile.isPlaylist && tile.playAction.isNotEmpty) {
          final double playWidth = c.measure('▶ 全部', 9);
          // Qt 把 `▶ 全部` 钉在卡片右缘（x+114 起的 55 宽），不是 `▶` 图标位置估算。
          c.text('▶ 全部', x + cardWidth - playWidth - 2, tileTop + cardWidth + 11,
              size: 9, width: playWidth + 2);
          c.hit(
            Rect.fromLTWH(x + cardWidth - playWidth - 6, tileTop + cardWidth, playWidth + 6, 44),
            tile.playAction,
            '播放全部',
          );
        }
      }
    }
  }
  c.endContent();
  c.contentBottom = previousBottom;
  c.finish();
  onLayout?.call(maximum);
}

/// 相邻一行预热的目标行（半开区间 `[first, last)`）。
///
/// 正方向取 `last`、负方向取 `first - 1`、`0` 或越界返回 `null`；区间被夹成空
/// （scroll 超出上界）时同样返回 `null`，避免报出一条远离屏幕的封面。
int? _adjacentRow(int direction, int first, int last, int count) {
  if (last <= first) return null;
  if (direction > 0) {
    return last < count ? last : null;
  }
  if (direction < 0) {
    return first > 0 ? first - 1 : null;
  }
  return null;
}
