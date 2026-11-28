/// 竖屏「加入歌单」选择器（Qt compact `playlist-picker`）。
///
/// Qt 真值：`Qt/src/NativeHudMusic.cpp:483-486` 的 `music:add-to-playlist`
/// 只做两件事 —— `openModal("playlist-picker")`，歌单列表为空时再
/// `music.loadMoreSource(2)`。选择器本体在 `Qt/src/NativeHudModal.cpp`
/// 的通用列表分支（`playlists` + `music:playlist-pick:<id>`），393 网格下
/// 没有独立版式；这里按同一份网格拟一页：页头 + 歌单行 + 空态/新建入口。
library;

import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../scale/portrait_rhythm.dart';
import 'portrait_canvas.dart';

/// 「加入歌单」选择器的固定动作串（Qt `NativeHudMusic.cpp:487`）。
const String portraitPlaylistPickPrefix = 'music:playlist-pick:';

/// 选择器页头标题。
const String portraitPlaylistPickerTitle = '加入歌单';

/// 行高与 Qt 的列表行一致（`ResultRowHeight = 68`）。
const double portraitPlaylistPickerRowStride = 68;

/// 选择器的内容起点：终端页头之下（与其它 modal 页相同的 158）。
const double portraitPlaylistPickerContentTop = 158;

/// 画一页「加入歌单」选择器。
///
/// [playlists] 是 `(歌单 id, 歌单名, 曲目数)` 三元组；[notice] 非空时画在
/// 页头下的一行（承接「这首歌已在当前歌单」这类回话）；[canCreate] 为真时
/// 底部给「＋ 创建歌单」入口（Qt 在 `canCreatePlaylist` 时才给）。
void paintPortraitPlaylistPicker(
  PortraitCanvas c, {
  required List<(String, String, int)> playlists,
  required String notice,
  required bool canCreate,
  /// 歌单列表的滚动量（网格单位）。
  ///
  /// 歌单数超过可视行数时，原先的 `visible = ((contentBottom - y) / 68).floor()`
  /// 直接把后面的截掉，等于「后面的歌单永远加不进去」。Qt 的
  /// `music:add-to-playlist` 打开的是通用列表弹层（`NativeHudMusic.cpp:483-486`
  /// + `NativeHudModal.cpp` 的列表分支），列表可滚。
  double scroll = 0,
  /// 回存本帧算出的滚动上界（网格单位，口径 `max(0, 行数 × 68 - 视口高)`）。
  void Function(double maximumScroll)? onLayout,
}) {
  final double w = c.gridWidth;
  c.fill(Rect.fromLTWH(0, 0, w, c.height), c.paper);
  c.text('ADD TO PLAYLIST', 20, 40, size: 8, width: w - 40, color: c.muted);
  c.text(portraitPlaylistPickerTitle, 20, 62, size: 23, width: w - 60, weight: 'demibold');
  c.icon('close', w - 41, 58, size: 18, color: c.ink);
  c.hit(Rect.fromLTWH(w - 52, 46, 44, 44), 'close-modal', '关闭');
  c.fill(Rect.fromLTWH(20, 92, w - 40, .6), c.line);
  if (notice.isNotEmpty) {
    c.text(notice, 20, 104, size: 10, width: w - 40, color: c.muted);
  }
  // 起点按页高节奏收（矮屏上固定 158 + 每行 68 会把底部「创建歌单」按钮挤掉）。
  double y = PortraitRhythm.below(110, portraitPlaylistPickerContentTop, c.height);
  if (playlists.isEmpty) {
    onLayout?.call(0);
    c.text('还没有本地歌单', 20, y + 8, size: 16, width: w - 40, weight: 'demibold');
    c.paragraph('先创建一个歌单，之后可以把曲目加进去。', 20, y + 40, size: 11, width: w - 40,
        color: c.muted);
  } else {
    c.section(y, '本机歌单  ${playlists.length}', 'LOCAL PLAYLISTS');
    y += 29;
    // 「＋ 创建歌单」是贴在内容底的操作条：列表视口要把它让出来，否则最后一
    // 行永远压在按钮底下、既看不见也点不到。
    final double listBottom =
        math.max(y + portraitPlaylistPickerRowStride, c.contentBottom - 8);
    final double maximum =
        math.max(0, playlists.length * portraitPlaylistPickerRowStride - (listBottom - y));
    onLayout?.call(maximum);
    final double offset = scroll.clamp(0.0, maximum);
    // 行窗口：只画视口内的行（先滚再裁，与其它竖屏列表同口径）。
    c.contentBottom = listBottom;
    c.beginContent(y);
    final int first = math.max(0, (offset / portraitPlaylistPickerRowStride).floor());
    for (int i = first; i < playlists.length; i += 1) {
      final double rowY = y + i * portraitPlaylistPickerRowStride - offset;
      if (rowY >= listBottom) {
        break;
      }
      if (rowY + portraitPlaylistPickerRowStride <= y) {
        continue;
      }
      final (String id, String title, int trackCount) row = playlists[i];
      c.row(
        rowY,
        title: row.$2,
        artist: '本地歌单 · ${row.$3} 首',
        stamp: '${row.$3} 首',
        action: '$portraitPlaylistPickPrefix${row.$1}',
        number: (i + 1).toString().padLeft(2, '0'),
      );
    }
    c.endContent();
  }
  // 「＋ 创建歌单」入口按用户指令**暂时关闭**（Qt `NativeHudMusic.cpp:483-486`
  // 的通用列表弹层在 `canCreatePlaylist` 时才给这个按钮）。恢复时打开这里与
  // 上面 `listBottom` 的 `canCreate ? 56 : 8` 收窄。
  // if (canCreate) {
  //   // 按钮钉在内容底（不再用 `y + 60`：那会压在第一行上，且列表一滚就错位）。
  //   final double buttonY = math.max(y, c.contentBottom - 52);
  //   c.button(Rect.fromLTWH(20, buttonY, w - 40, 44), '＋ 创建歌单', 'music:create-playlist');
  // }
  c.finish();
}
