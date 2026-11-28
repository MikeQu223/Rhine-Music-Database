// 竖屏「唱片旋转风险确认」弹层（lib/hud/portrait/portrait_disc_warning.dart）的版式断言。
//
// 竖屏没有 Qt compact 稿，版式是自拟的（与 portrait_song_options.dart 同一套网格
// 口径），所以这里只断言「相对 gridWidth 的几何关系」与「按钮不越过页脚」，不断言
// 具体像素常量；横屏的 Qt 1:1 坐标由 test/hud/modals_misc_test.dart 的
// DiscWarningModal 组继续守着。
//
// 口径来源：
// * 页脚 = 播放条 110 + 手势内缩（lib/hud/portrait/portrait_layout.dart 的
//   portraitFooterHeightOf）；
// * 页宽 = portraitGridWidth(stageWidth, stageScale)：DPI 相对化后 1 网格被压到
//   1.3dp，横向能容下的网格数比设计稿 393 多（本机 586.1），右缘必须按它算；
// * 正文四段来自 Qt/src/NativeHudModal.cpp:204-207，按钮动作串来自 :208-209。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/hud/modals/disc_warning_modal.dart'
    show DiscWarningModal;
import 'package:rhine_music_database/hud/portrait/portrait_canvas.dart';
import 'package:rhine_music_database/hud/portrait/portrait_disc_warning.dart';
import 'package:rhine_music_database/hud/protocol/hud_hit.dart';

/// 字形度量桩：宽度 = 字符数 × size × 0.5；折行按 limit 的字符数贪心切，
/// 用来验证「段落行数决定下面的 y」这条依赖（不是像素级断言）。
PortraitMetrics _metrics({double charWidth = .5}) => PortraitMetrics(
      width: (String value, double size, String weight) =>
          value.length * size * charWidth,
      wrap: (String value, double limit, double size, String weight) {
        final int perLine =
            limit <= 0 ? value.length : (limit / (size * charWidth)).floor().clamp(1, 1 << 20);
        final List<String> lines = <String>[];
        for (int start = 0; start < value.length; start += perLine) {
          lines.add(value.substring(start, (start + perLine).clamp(0, value.length)));
        }
        return lines.isEmpty ? <String>[value] : lines;
      },
      bounds: (String value, double size, String weight) =>
          PortraitGlyphBounds(width: value.length * size * charWidth, height: size),
    );

PortraitCanvas _canvas({
  double gridWidth = 586.1,
  double height = 800,
  double unit = 1,
  double gestureInset = 34,
  bool dark = true,
  double charWidth = .5,
}) =>
    PortraitCanvas(
      metrics: _metrics(charWidth: charWidth),
      unit: unit,
      gridWidth: gridWidth,
      height: height,
      gestureInset: gestureInset,
      dark: dark,
    );

List<Object?> _fillAt(PortraitCanvas c, int index) => c.commands[index];

List<String> _texts(PortraitCanvas c) => <String>[
      for (final List<Object?> command in c.commands)
        if (command[0] == 'text') command[1]! as String,
    ];

double _textY(PortraitCanvas c, String value) =>
    c.commands.firstWhere((List<Object?> c) => c[0] == 'text' && c[1] == value)[3]!
        as double;

void main() {
  group('portraitDiscWarningLayout', () {
    test('页宽跟着 gridWidth 走：393 与 586.1 的面板宽不同', () {
      final PortraitDiscWarningLayout narrow = portraitDiscWarningLayout(
        _canvas(gridWidth: 393),
      );
      final PortraitDiscWarningLayout wide = portraitDiscWarningLayout(
        _canvas(gridWidth: 586.1),
      );

      expect(narrow.panel.left, portraitDiscWarningGutter);
      expect(narrow.panel.width, 393 - portraitDiscWarningGutter * 2);
      expect(wide.panel.width, 586.1 - portraitDiscWarningGutter * 2);
      expect(wide.panel.width, greaterThan(narrow.panel.width));

      // 内容左右对称：面板左右各留 gutter，文字再各内缩 innerInset。
      expect(wide.contentX, portraitDiscWarningGutter + portraitDiscWarningInnerInset);
      expect(wide.contentX - wide.panel.left, portraitDiscWarningInnerInset);
      expect(
        wide.panel.right - (wide.contentX + wide.contentWidth),
        portraitDiscWarningInnerInset,
      );
      expect(wide.contentWidth, 586.1 - 80);

      // 两个按钮在内容宽内等分，右缘贴住内容右缘（不再写死 260 / 180）。
      final double buttonWidth =
          (wide.contentWidth - portraitDiscWarningButtonGap) / 2;
      expect(wide.enable.width, closeTo(buttonWidth, 1e-9));
      expect(wide.cancel.width, closeTo(buttonWidth, 1e-9));
      expect(wide.enable.left, wide.contentX);
      expect(
        wide.cancel.left,
        closeTo(wide.contentX + buttonWidth + portraitDiscWarningButtonGap, 1e-9),
      );
      expect(wide.cancel.right, closeTo(wide.contentX + wide.contentWidth, 1e-9));
    });

    test('按钮完整落在页脚之上（可用高 = 画布高 − 播放条 − 手势区）', () {
      for (final double height in <double>[640, 720, 800, 900]) {
        for (final double gridWidth in <double>[393, 586.1]) {
          final PortraitCanvas canvas = _canvas(gridWidth: gridWidth, height: height);
          final PortraitDiscWarningLayout layout = portraitDiscWarningLayout(canvas);

          expect(layout.availableBottom,
              height - portraitFooterBarHeight - canvas.gestureInset);
          expect(layout.enable.bottom, lessThanOrEqualTo(layout.availableBottom));
          expect(layout.cancel.bottom, lessThanOrEqualTo(layout.availableBottom));
          expect(layout.panel.top, greaterThanOrEqualTo(0));
          expect(layout.panel.bottom, lessThanOrEqualTo(layout.availableBottom));
          // 面板顶边不越过页头带（放得下时对齐 120）。
          expect(layout.panel.top, lessThanOrEqualTo(portraitDiscWarningHeaderHeight));
        }
      }
    });

    test('段落 y 由实际行数累加：行数变多，按钮整体下移但仍不越页脚', () {
      final PortraitDiscWarningLayout tight = portraitDiscWarningLayout(
        _canvas(gridWidth: 586.1, charWidth: .5),
      );
      // 同样的文案、字形更宽 → 每段折成更多行。
      final PortraitDiscWarningLayout longText = portraitDiscWarningLayout(
        _canvas(gridWidth: 586.1, charWidth: 2.2),
      );

      expect(longText.bodyYs.last, greaterThan(tight.bodyYs.last));
      expect(longText.enable.top, greaterThan(tight.enable.top));
      // 行距 1.5、16 号：相邻正文的间距至少是一行高。
      for (int index = 1; index < tight.bodyYs.length; index++) {
        expect(tight.bodyYs[index], greaterThan(tight.bodyYs[index - 1]));
      }
      expect(longText.enable.bottom, lessThanOrEqualTo(longText.availableBottom));
      expect(portraitDiscWarningLayout(_canvas(gridWidth: 586.1, charWidth: 2.2))
          .availableBottom, 800 - 110 - 34);
    });

    test('极短画布也不把按钮推出页脚', () {
      final PortraitCanvas canvas = _canvas(gridWidth: 586.1, height: 300, charWidth: 2.2);
      final PortraitDiscWarningLayout layout = portraitDiscWarningLayout(canvas);
      expect(layout.availableBottom, 300 - 110 - 34);
      expect(layout.enable.bottom, lessThanOrEqualTo(layout.availableBottom));
      expect(layout.cancel.bottom, lessThanOrEqualTo(layout.availableBottom));
    });
  });

  group('paintPortraitDiscWarning', () {
    test('命中顺序与动作串与横屏一致，label 是中文原文', () {
      final PortraitCanvas canvas = _canvas(dark: true);
      final List<HudHit> hits = paintPortraitDiscWarning(canvas);

      expect(hits.map((HudHit hit) => hit.action).toList(), <String>[
        portraitDiscWarningCloseAction,
        portraitDiscWarningEnableAction,
        portraitDiscWarningCancelAction,
      ]);
      expect(hits[1].label, portraitDiscWarningEnableLabel);
      expect(hits[2].label, portraitDiscWarningCancelLabel);
      expect(hits[1].label, '了解风险，仍然开启');
      expect(hits[2].label, '保持关闭');
      // 命中矩形是画布网格 × unit，与横屏命令流同一坐标口径。
      final PortraitDiscWarningLayout layout = portraitDiscWarningLayout(canvas);
      expect(hits[1].x, closeTo(layout.enable.left, 1e-9));
      expect(hits[1].y, closeTo(layout.enable.top, 1e-9));
      expect(hits[1].width, closeTo(layout.enable.width, 1e-9));
      expect(hits[1].height, closeTo(layout.enable.height, 1e-9));
    });

    test('unit 只影响命中，不影响网格版式', () {
      final PortraitCanvas plain = _canvas(unit: 1);
      final PortraitCanvas scaled = _canvas(unit: 2.7476);
      final PortraitDiscWarningLayout plainLayout = portraitDiscWarningLayout(plain);
      final PortraitDiscWarningLayout scaledLayout = portraitDiscWarningLayout(scaled);

      expect(scaledLayout.enable, plainLayout.enable);
      expect(scaledLayout.panel, plainLayout.panel);

      final List<HudHit> plainHits = paintPortraitDiscWarning(plain);
      final List<HudHit> scaledHits = paintPortraitDiscWarning(scaled);
      expect(scaledHits[1].x, closeTo(plainHits[1].x * 2.7476, 1e-9));
      expect(scaledHits[1].width, closeTo(plainHits[1].width * 2.7476, 1e-9));
    });

    test('四段正文 + 标题/副标题都在命令流里，正文走 paragraph 自动换行', () {
      final PortraitCanvas canvas = _canvas(dark: false);
      paintPortraitDiscWarning(canvas);
      final List<String> texts = _texts(canvas);

      expect(texts, contains(DiscWarningModal.title));
      expect(texts, contains(DiscWarningModal.subtitle));
      expect(texts, contains(portraitDiscWarningCategory));
      for (final String body in <String>[
        portraitDiscWarningLead,
        ...portraitDiscWarningBodies,
      ]) {
        expect(texts, contains(body));
      }
      // 首段 22 号 demibold，其余三段 16 号 regular。
      final List<Object?> lead = canvas.commands.firstWhere(
          (List<Object?> c) => c[0] == 'text' && c[1] == portraitDiscWarningLead);
      expect(lead[4], portraitDiscWarningLeadSize);
      expect(lead[5], 'demibold');

      // 命令流以 save/scale 开始、以 restore 收尾（save/restore 配平）。
      expect(canvas.commands.first, <Object?>['save']);
      expect(canvas.commands[1][0], 'scale');
      expect(canvas.commands.last, <Object?>['restore']);
    });

    test('深色 / 浅色两套墨色都取自画布，不写死 RGB', () {
      for (final bool dark in <bool>[true, false]) {
        final PortraitCanvas canvas = _canvas(dark: dark);
        paintPortraitDiscWarning(canvas);
        final List<Object?> scrim = _fillAt(canvas, 2);
        expect(scrim[0], 'fill');
        expect((scrim[1]! as List<Object?>).sublist(0, 3),
            canvas.paper.sublist(0, 3));
        expect((scrim[1]! as List<Object?>)[3], dark ? .6 : .45);

        final List<Object?> panel = _fillAt(canvas, 3);
        expect((panel[1]! as List<Object?>).sublist(0, 3),
            (dark ? canvas.surface : canvas.paper).sublist(0, 3));
        // 主按钮走 amber，次按钮走 surface（与 PortraitCanvas.button 同一口径）。
        final List<Object?> enableFill = canvas.commands.firstWhere((List<Object?> c) =>
            c[0] == 'fill' && (c[3] as double) == portraitDiscWarningLayout(canvas).enable.top
                && (c[2] as double) == portraitDiscWarningLayout(canvas).enable.left);
        expect((enableFill[1]! as List<Object?>).sublist(0, 3), canvas.amber.sublist(0, 3));
      }
    });

    test('正文 y 与版式一致（不再手写死 250 / 310 / 352 / 394）', () {
      final PortraitCanvas canvas = _canvas(gridWidth: 586.1, height: 800);
      final PortraitDiscWarningLayout layout = portraitDiscWarningLayout(canvas);
      paintPortraitDiscWarning(canvas);

      expect(_textY(canvas, portraitDiscWarningLead), layout.leadY);
      for (int index = 0; index < portraitDiscWarningBodies.length; index++) {
        expect(_textY(canvas, portraitDiscWarningBodies[index]), layout.bodyYs[index]);
      }
      expect(layout.leadY, isNot(250));
      expect(layout.bodyYs.first, isNot(310));
    });
  });
}
