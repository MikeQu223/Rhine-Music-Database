/// 竖屏「唱片旋转风险确认」弹层在宿主 widget 层真的走竖屏版式。
///
/// 钉住三件事：
/// 1. `portrait: true` 时命令流是 393 网格版式（`save` + `scale(unit)` 开头），
///    不是横屏 1080 舞台绝对坐标；
/// 2. 两个按钮按真实坐标点得动，且命中矩形（舞台单位）完整落在
///    「播放条 + 底栏 + 手势区」之上 —— 弹层不再把按钮挤出屏幕；
/// 3. 面板右缘/按钮宽度跟着 `portraitGridWidth` 走（DPI 相对化后是 586 网格，
///    不是 393）；横屏 `portrait: false` 仍然走 `DiscWarningModal` 的 Qt 1:1 坐标。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_hud_resources.dart';
import 'package:rhine_music_database/basic/basic_settings_view.dart';
import 'package:rhine_music_database/hud/modals/disc_warning_modal.dart';
import 'package:rhine_music_database/hud/portrait/portrait_canvas.dart';
import 'package:rhine_music_database/hud/portrait/portrait_disc_warning.dart';
import 'package:rhine_music_database/hud/portrait/portrait_layout.dart';
import 'package:rhine_music_database/hud/protocol/hud_command.dart';
import 'package:rhine_music_database/hud/protocol/hud_frame.dart';
import 'package:rhine_music_database/hud/protocol/hud_hit.dart';
import 'package:rhine_music_database/hud/render/hud_painter.dart';
import 'package:rhine_music_database/hud/text/glyph_font.dart';
import 'package:rhine_music_database/hud/text/glyph_run.dart';

/// 竖屏舞台：与 PortraitStage 注入的同一份（宽恒 1080，高 = 去掉安全区后的舞台高，
/// scale 恒 1.0）。
const HudStage _portraitStage = HudStage(scale: 1, width: 1080, height: 1727);

/// 竖屏 DPI 口径：逻辑宽 768dp / 1080（与 PortraitBands.stageScale 同源）。
const double _portraitStageScale = 768 / 1080;

Future<CustomPaint> _pumpOverlay(
  WidgetTester tester, {
  required BasicGlyphPorts ports,
  required bool portrait,
  required List<String> actions,
  HudStage stage = _portraitStage,
  double stageScale = _portraitStageScale,
  double safeBottomLogical = 0,
}) async {
  // 舞台是 1080 宽的坐标系，测试面必须比它大，否则 tapAt 落在表面外不派发。
  tester.view.physicalSize = Size(stage.width, stage.height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: BasicDiscWarningOverlay(
        stage: stage,
        ports: ports,
        dark: true,
        portrait: portrait,
        stageScale: stageScale,
        safeBottomLogical: safeBottomLogical,
        onAction: actions.add,
      ),
    ),
  ));
  await tester.pump();
  return tester.widget<CustomPaint>(
    find
        .descendant(
          of: find.byType(BasicDiscWarningOverlay),
          matching: find.byType(CustomPaint),
        )
        .first,
  );
}

List<HudCommand> _commands(CustomPaint paint) =>
    (paint.painter! as HudStagePainter).envelope.commands.commands;

/// 竖屏版式在舞台单位下的命中表：与宿主同一条构造路径
/// （[basicPortraitCanvas] + [paintPortraitDiscWarning]），只是不经过 widget。
List<HudHit> _portraitHits(BasicGlyphPorts ports) => paintPortraitDiscWarning(
      basicPortraitCanvas(
        ports: ports,
        stageWidth: _portraitStage.width,
        stageHeight: _portraitStage.height,
        stageScale: _portraitStageScale,
        safeBottomLogical: 0,
        dark: true,
      ),
    );

/// 逐条比对两份命令流的字面形态（解码后的对象带 index，toString 只含字段）。
List<String> _wire(List<HudCommand> commands) =>
    <String>[for (final HudCommand command in commands) command.toString()];

/// 舞台坐标 -> widget 本地坐标（舞台 scale 恒 1.0，视为同一坐标系）。
Offset _centerOf(HudHit hit) => Offset(hit.x + hit.width / 2, hit.y + hit.height / 2);

void main() {
  late BasicGlyphPorts ports;
  setUpAll(() async {
    // 字形表是 1.6 MB 资产：必须在 testWidgets 之外读，fake async 里真实 I/O 会挂住。
    final String glyphJson = await File(basicGlyphTableAsset).readAsString();
    final GlyphFontSet fonts =
        parseGlyphResources(glyphJson: glyphJson, letteringJson: '{}');
    ports = BasicGlyphPorts(glyphs: fonts, text: GlyphText.resourceOnly(fonts));
  });

  testWidgets('竖屏弹层：网格版式命令流，两个按钮按真实坐标都点得动',
      (WidgetTester tester) async {
    final List<String> actions = <String>[];
    final CustomPaint paint =
        await _pumpOverlay(tester, ports: ports, portrait: true, actions: actions);

    final List<HudCommand> commands = _commands(paint);
    expect(commands.first, isA<HudSave>());
    expect(commands[1], isA<HudScale>());
    // 网格版式的第一个 fill 是遮罩：铺满网格宽 × 网格高，而不是 1080 × 1080。
    expect(commands[2], isA<HudFill>());
    expect((commands[2]! as HudFill).width, isNot(1080.0));
    expect(commands.last, isA<HudRestore>());

    final List<HudHit> hits = _portraitHits(ports);
    expect(hits.map((HudHit hit) => hit.action).toList(), <String>[
      'close-modal',
      'disc-rotation:enable',
      'disc-rotation:cancel',
    ]);
    expect(hits[1].label, '了解风险，仍然开启');
    expect(hits[2].label, '保持关闭');

    // 宿主真的把这两个矩形接上了：点 enable / cancel 各自发出动作。
    await tester.tapAt(_centerOf(hits[1]));
    await tester.pump();
    expect(actions, <String>['disc-rotation:enable']);
    await tester.tapAt(_centerOf(hits[2]));
    await tester.pump();
    expect(actions, <String>['disc-rotation:enable', 'disc-rotation:cancel']);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('竖屏按钮完整落在页脚之上（播放条 110 + 手势区），面板跟着页宽走',
      (WidgetTester tester) async {
    final List<String> actions = <String>[];
    await _pumpOverlay(tester, ports: ports, portrait: true, actions: actions);

    final double unit = portraitUnit(_portraitStage.width, stageScale: _portraitStageScale);
    final double gridWidth =
        portraitGridWidth(_portraitStage.width, stageScale: _portraitStageScale);
    final double gridHeight = portraitGridHeight(_portraitStage.height, unit);
    final double gestureInset = portraitGestureInsetOf(
      unit: unit,
      stageScale: _portraitStageScale,
      safeBottomLogical: 0,
    );
    // 舞台单位下的页脚上沿 = (网格高 - 播放条 - 手势区) × unit。
    final double footerTop =
        (gridHeight - portraitFooterBarHeight - gestureInset) * unit;

    expect(gridWidth, greaterThan(393));

    final List<HudHit> hits = _portraitHits(ports);
    final HudHit enable = hits[1];
    final HudHit cancel = hits[2];

    // 1) 完整在舞台内（不再掉到屏幕外）。
    expect(enable.y + enable.height, lessThanOrEqualTo(_portraitStage.height));
    expect(cancel.y + cancel.height, lessThanOrEqualTo(_portraitStage.height));
    // 2) 底边在播放条/底栏/手势区之上。
    expect(enable.y + enable.height, lessThanOrEqualTo(footerTop));
    expect(cancel.y + cancel.height, lessThanOrEqualTo(footerTop));
    // 3) 内容宽内两列等分（不写死 260 / 180），右缘贴住内容右缘。
    expect(enable.width, closeTo(cancel.width, 1e-6));
    expect(enable.width, greaterThan(180));
    expect(cancel.x + cancel.width, closeTo((gridWidth - 40) * unit, 1e-6));
    // 4) 两个按钮 y 相同（同一行），且 enable 在 cancel 左边。
    expect(enable.y, cancel.y);
    expect(enable.x, lessThan(cancel.x));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('横屏路径不变：portrait: false 仍是 Qt 1:1 的 1080 舞台坐标',
      (WidgetTester tester) async {
    const HudStage landscape = HudStage(scale: 1, width: 1920, height: 1080);
    final List<String> actions = <String>[];
    final CustomPaint paint = await _pumpOverlay(
      tester,
      ports: ports,
      portrait: false,
      actions: actions,
      stage: landscape,
      stageScale: 0,
    );

    final List<HudCommand> commands = _commands(paint);
    expect(commands[0], isA<HudSave>());
    expect(commands[1], isA<HudAlpha>());
    expect((commands[1]! as HudAlpha).value, 1.0);
    expect(commands[2], isA<HudFill>());
    expect((commands[2]! as HudFill).width, 1920);
    expect((commands[2]! as HudFill).height, 1080);

    // 与 DiscWarningModal 单独构建的结果逐值一致（同一个 Qt 1:1 端口）。
    final BasicSettingsSink sink = BasicSettingsSink();
    final List<HudHit> expected =
        DiscWarningModal(width: 1920, dark: true).build(sink, ports).hits;
    expect(expected.length, 3);
    expect(expected[1].x, 383);
    expect(expected[1].y, 602);
    expect(expected[1].width, 260);
    expect(expected[2].x, 670);
    expect(expected[2].width, 180);
    // 命令流逐条比对：宿主走的就是 DiscWarningModal.build 的那一份，
    // 不是另起一条近似路径（解码后的对象携带 index，先拍平成同构 Map 再比）。
    expect(
      _wire(_commands(paint)),
      _wire(decodeHudCommands(sink.commands).commands),
      reason: '横屏绘制必须与 DiscWarningModal 同一份命令流',
    );

    // 横屏点 cancel 也走真实命中（坐标仍是 1080 舞台绝对坐标）。
    await tester.tapAt(_centerOf(expected[2]));
    await tester.pump();
    expect(actions, <String>['disc-rotation:cancel']);

    await tester.pumpWidget(const SizedBox());
  });
}
