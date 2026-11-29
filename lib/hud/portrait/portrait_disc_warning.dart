// 竖屏（compact）的「唱片旋转风险确认」弹层：393 设计网格排版，纯命令流 + 命中。
//
// 横屏版式（1080 舞台绝对坐标，Qt/src/NativeHudModal.cpp:203-209 的 1:1 端口）
// 留在 lib/hud/modals/disc_warning_modal.dart；本文件只负责竖屏：
// DPI 相对化之后页宽是 `c.gridWidth`（本机 586.1 而不是 393），弹层若继续用
// 1080 舞台的绝对坐标（x+53 / y+480 / 宽 260·180），元素相对页宽就会过大、
// 底部两个按钮被页脚挤到屏幕外。这里把整张弹层（遮罩 / 面板 / 标题区 /
// 四段正文 / 两个按钮）按网格重排，正文走 `c.paragraph` 自动换行，
// 按钮 y 由段落实际行数累加得出。
//
// 口径：
// * 面板左右各留 [portraitDiscWarningGutter] 网格，顶边不高于页头带
//   （[portraitDiscWarningHeaderHeight]，与 portrait_canvas.dart 的页头 0..120 同一值）；
// * 内容下沿固定在 `c.height - c.footerHeight`（播放条 + 底栏 + 手势区），
//   面板顶边随内容高度上移，保证最后一个按钮完整可见；
// * 字号是网格单位（PortraitCanvas 已统一 `scale(unit, unit)`），不额外乘 unit；
//   右缘与宽度一律相对 `c.gridWidth`；两个按钮在内容宽内等分；
// * 墨色全部取 PortraitCanvas 构造出的 ink / paper / surface / line / muted / amber，
//   深色与浅色两套主题各自正确；
// * 命中走 `c.hit`，矩形在画布内自动乘 unit，和横屏命令流同一坐标口径。
//
// 只画弹层自己：宿主（lib/basic/basic_settings_view.dart 的 BasicDiscWarningOverlay）
// 负责把命令流交给 HudStagePainter，并按 `c.hits` 反向遍历命中。
// 纯 Dart：不 import Flutter、不 import 宿主。
library;

import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../modals/disc_warning_modal.dart' show DiscWarningModal;
import '../modals/modal_shell.dart'
    show kModalShellCategoryDefault, kModalShellCategoryPrefix;
import '../protocol/hud_hit.dart';
import 'portrait_canvas.dart';

/// 面板左右留白（网格）：`Qt/src/ResponsiveHudLayout.cpp` 的 compact 版式一律 20。
const double portraitDiscWarningGutter = 20;

/// 面板内文字的左右缩进（网格）：面板内再留 20，内容宽 = gridWidth - 80。
const double portraitDiscWarningInnerInset = 20;

/// 页头带高度（网格）：portrait_canvas.dart 的 `header()` 画在 0..120，
/// 弹层面板不盖住页头，顶边从这里开始。
const double portraitDiscWarningHeaderHeight = 120;

/// 标题区（相对面板顶边，网格）。
const double portraitDiscWarningCategoryTop = 22;
const double portraitDiscWarningTitleTop = 36;
const double portraitDiscWarningTitleSize = 25;
const double portraitDiscWarningSubtitleTop = 70;
const double portraitDiscWarningSubtitleSize = 13;
const double portraitDiscWarningRuleTop = 96;

/// 正文区：首段 22 号 demibold，其后三段 16 号；`c.paragraph` 默认行距 1.5。
const double portraitDiscWarningBodyTop = 120;
const double portraitDiscWarningLeadSize = 22;
const double portraitDiscWarningBodySize = 16;
const double portraitDiscWarningLineSpacing = 1.5;
const double portraitDiscWarningLeadGap = 16;
const double portraitDiscWarningBodyGap = 14;

/// 按钮：内容宽内两列等分，中间间隔 9（与 portrait_song_options.dart 同一网格口径）。
const double portraitDiscWarningButtonGap = 9;
const double portraitDiscWarningButtonTopGap = 26;
const double portraitDiscWarningButtonHeight = 48;
const double portraitDiscWarningBottomPad = 22;

/// 动作串：与 `DiscWarningModal.actions` / Qt NativeHudModal.cpp:199-209 一致。
const String portraitDiscWarningCloseAction = 'close-modal';
const String portraitDiscWarningEnableAction = 'disc-rotation:enable';
const String portraitDiscWarningCancelAction = 'disc-rotation:cancel';

/// 文案：标题/副标题直接引用横屏同一份字面量，正文是 Qt :204-207 的四段。
const String portraitDiscWarningCategory =
    kModalShellCategoryPrefix + kModalShellCategoryDefault;
const String portraitDiscWarningLead = '唱片旋转需要持续刷新画面。';
const List<String> portraitDiscWarningBodies = <String>[
  '开启后会增加 CPU / GPU 占用、耗电和发热，可能缩短电池续航。',
  '仅当前歌曲的详情页和歌词页旋转；资源库、暂停和后台均不旋转。',
  '该功能默认关闭，减少动态效果开启时也不会旋转。',
];
const String portraitDiscWarningEnableLabel = '了解风险，仍然开启';
const String portraitDiscWarningCancelLabel = '保持关闭';
const String portraitDiscWarningCloseLabel = '返回';

/// 一帧竖屏弹层的版式（网格单位）。
///
/// 单独暴露出来是为了让版式可以只做断言、不必解析命令流：
/// 面板宽随 `c.gridWidth` 变、按钮 bottom 不超过 [availableBottom]。
final class PortraitDiscWarningLayout {
  const PortraitDiscWarningLayout({
    required this.scrim,
    required this.panel,
    required this.contentX,
    required this.contentWidth,
    required this.categoryY,
    required this.titleY,
    required this.subtitleY,
    required this.ruleY,
    required this.leadY,
    required this.bodyYs,
    required this.enable,
    required this.cancel,
    required this.availableBottom,
  });

  /// 整页遮罩。
  final Rect scrim;

  /// 面板矩形（网格）。
  final Rect panel;

  final double contentX;
  final double contentWidth;
  final double categoryY;
  final double titleY;
  final double subtitleY;
  final double ruleY;
  final double leadY;

  /// 三段正文的 y，逐个由前一段的实际行数累加得出。
  final List<double> bodyYs;

  final Rect enable;
  final Rect cancel;

  /// 内容下沿 = 画布高 - 页脚（播放条 110 + 手势内缩）。
  final double availableBottom;
}

/// 量一段文字折成几行（与 `PortraitCanvas.paragraph` 的换行同源）。
int _lines(PortraitCanvas c, String value, double width, double size, String weight) =>
    c.wrap(value, width, size, weight).length;

/// 计算竖屏弹层版式：先量正文折行后的总高，再决定面板顶边与按钮位置。
PortraitDiscWarningLayout portraitDiscWarningLayout(PortraitCanvas c) {
  final double gridWidth = c.gridWidth;
  // 面板左右各留 gutter，文字再各内缩 innerInset：左右对称（586 网格上内容宽 506.1）。
  final double contentX = portraitDiscWarningGutter + portraitDiscWarningInnerInset;
  final double contentWidth =
      math.max(0, gridWidth - (portraitDiscWarningGutter + portraitDiscWarningInnerInset) * 2);
  final double availableBottom = math.max(0, c.height - c.footerHeight);

  final int leadLines = _lines(
      c, portraitDiscWarningLead, contentWidth, portraitDiscWarningLeadSize, 'demibold');
  final List<int> bodyLines = <int>[
    for (final String body in portraitDiscWarningBodies)
      _lines(c, body, contentWidth, portraitDiscWarningBodySize, 'regular'),
  ];

  final double leadHeight =
      leadLines * portraitDiscWarningLeadSize * portraitDiscWarningLineSpacing;
  final List<double> bodyBlocks = <double>[
    for (final int lines in bodyLines)
      lines * portraitDiscWarningBodySize * portraitDiscWarningLineSpacing,
  ];
  final double bodiesHeight = bodyBlocks.fold(0.0, (double sum, double block) => sum + block) +
      portraitDiscWarningBodyGap * (bodyBlocks.length - 1);

  // 内容从面板顶边到最后一个按钮 bottom 的总高：页头之后到正文的偏移 + 正文 + 按钮。
  final double needed = portraitDiscWarningBodyTop +
      leadHeight +
      portraitDiscWarningLeadGap +
      bodiesHeight +
      portraitDiscWarningButtonTopGap +
      portraitDiscWarningButtonHeight +
      portraitDiscWarningBottomPad;

  // 面板顶边：放得下就对齐页头带；放不下就整体上移，面板底边仍钉在可用下沿，
  // 保证按钮完整可见（不会像绝对坐标版那样掉到页脚里去）。
  final double panelTop =
      math.max(0, math.min(portraitDiscWarningHeaderHeight, availableBottom - needed));
  // 面板铺到可用下沿（播放条 + 底栏 + 手势区之上），与 Qt 的弹层一致：
  // NativeHudModal.cpp 里外壳面板是固定 836 高的一整张，不是贴着内容的窄条。
  // 若按内容高度收口，面板下方会露出一条被遮罩压暗的设置行，正文与它们互相
  // 叠印、读起来糊成一片。极短屏时 availableBottom 本身就在内容之上，
  // 按钮由下面的 clamp 钉在页脚之上，不会掉进播放条/底栏。
  final double panelBottom = math.max(panelTop, availableBottom);

  final double leadY = panelTop + portraitDiscWarningBodyTop;
  final List<double> bodyYs = <double>[];
  double cursor = leadY + leadHeight + portraitDiscWarningLeadGap;
  for (int index = 0; index < bodyBlocks.length; index++) {
    bodyYs.add(cursor);
    cursor += bodyBlocks[index];
    if (index != bodyBlocks.length - 1) {
      cursor += portraitDiscWarningBodyGap;
    }
  }
  final double buttonTop = math.max(
    panelTop,
    math.min(
      cursor + portraitDiscWarningButtonTopGap,
      availableBottom - portraitDiscWarningButtonHeight - 4,
    ),
  );

  // 两列等分：宽度跟着内容宽走（393 稿 172，586 稿 248.55），不再写死 260 / 180。
  final double buttonWidth = math.max(0, (contentWidth - portraitDiscWarningButtonGap) / 2);
  final Rect enable =
      Rect.fromLTWH(contentX, buttonTop, buttonWidth, portraitDiscWarningButtonHeight);
  final Rect cancel = Rect.fromLTWH(
    contentX + buttonWidth + portraitDiscWarningButtonGap,
    buttonTop,
    buttonWidth,
    portraitDiscWarningButtonHeight,
  );

  return PortraitDiscWarningLayout(
    scrim: Rect.fromLTWH(0, 0, gridWidth, c.height),
    panel: Rect.fromLTWH(
      portraitDiscWarningGutter,
      panelTop,
      math.max(0, gridWidth - portraitDiscWarningGutter * 2),
      panelBottom - panelTop,
    ),
    contentX: contentX,
    contentWidth: contentWidth,
    categoryY: panelTop + portraitDiscWarningCategoryTop,
    titleY: panelTop + portraitDiscWarningTitleTop,
    subtitleY: panelTop + portraitDiscWarningSubtitleTop,
    ruleY: panelTop + portraitDiscWarningRuleTop,
    leadY: leadY,
    bodyYs: List<double>.unmodifiable(bodyYs),
    enable: enable,
    cancel: cancel,
    availableBottom: availableBottom,
  );
}

/// 画一帧竖屏弹层，返回命中表（舞台单位，已乘 unit）。
///
/// 命令流以构造时发出的 `save` + `scale(unit, unit)` 开始，这里以 `finish()`
/// （`restore`）收尾，save/restore 配平。
List<HudHit> paintPortraitDiscWarning(PortraitCanvas c) {
  final PortraitDiscWarningLayout layout = portraitDiscWarningLayout(c);

  // 遮罩：取画布 paper 的色相 + 透明度，深色主题压暗、浅色主题提亮，不写死 RGB。
  c.fill(layout.scrim, <Object?>[
    c.paper[0],
    c.paper[1],
    c.paper[2],
    c.dark ? .6 : .45,
  ]);

  // 面板：深色主题用 surface（比 paper 亮一档），浅色主题用 paper，边框统一走 line。
  c.fill(layout.panel, c.dark ? c.surface : c.paper);
  c.border(layout.panel, c.line);

  // 关闭（close-modal）：与横屏标题区的 ← 返回同一动作串，命中顺序仍是
  // DiscWarningModal.actions 的 close-modal → enable → cancel。
  c.icon('back', layout.panel.right - 44, layout.panel.top + 18, size: 20, color: c.ink);
  c.hit(
    Rect.fromLTWH(layout.panel.right - 52, layout.panel.top + 8, 44, 44),
    portraitDiscWarningCloseAction,
    portraitDiscWarningCloseLabel,
  );

  c.text(portraitDiscWarningCategory, layout.contentX, layout.categoryY,
      size: 9, width: layout.contentWidth, color: c.muted);
  c.text(DiscWarningModal.title, layout.contentX, layout.titleY,
      size: portraitDiscWarningTitleSize,
      width: layout.contentWidth,
      weight: 'demibold');
  c.text(DiscWarningModal.subtitle, layout.contentX, layout.subtitleY,
      size: portraitDiscWarningSubtitleSize,
      width: layout.contentWidth,
      color: c.muted);
  c.fill(
    Rect.fromLTWH(layout.contentX, layout.ruleY, layout.contentWidth, .8),
    c.line,
  );

  // 正文：一律 c.paragraph 自动换行，y 由版式按实际行数累加；宽度按内容宽。
  c.paragraph(
    portraitDiscWarningLead,
    layout.contentX,
    layout.leadY,
    size: portraitDiscWarningLeadSize,
    width: layout.contentWidth,
    weight: 'demibold',
    lineSpacing: portraitDiscWarningLineSpacing,
  );
  for (int index = 0; index < portraitDiscWarningBodies.length; index++) {
    c.paragraph(
      portraitDiscWarningBodies[index],
      layout.contentX,
      layout.bodyYs[index],
      size: portraitDiscWarningBodySize,
      width: layout.contentWidth,
      lineSpacing: portraitDiscWarningLineSpacing,
    );
  }

  c.button(
    layout.enable,
    portraitDiscWarningEnableLabel,
    portraitDiscWarningEnableAction,
    primary: true,
  );
  c.button(
    layout.cancel,
    portraitDiscWarningCancelLabel,
    portraitDiscWarningCancelAction,
  );

  c.finish();
  return c.hits;
}
