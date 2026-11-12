// RUNTIME-93 lane S — runtime regressions for the 3D scene mount and the HUD
// pointer gate in lib/basic/basic_hud.dart.
//
// WRITTEN ONLY: this worktree forbids flutter test / pub get / gradle / analyze,
// so nothing here was executed. Every expectation is either pure Dart (the
// geometry helper) or a source contract read from the real file, so the suite is
// self-consistent by construction:
//   flutter test test/basic/runtime_scene_test.dart

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_hud.dart';
import 'package:rhine_music_database/basic/scene_preview.dart';
import 'package:rhine_music_database/hud/input/hit_layer.dart';
import 'package:rhine_music_database/hud/protocol/hud_frame.dart';

/// 去掉 Dart 注释：注释里解释“曾经怎么写坏”的句子不能把断言喂饱。
String _stripDartComments(String text) {
  final String noBlocks = text.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  return noBlocks.replaceAll(RegExp(r'//[^\n]*'), '');
}

void main() {
  final String hudSource =
      _stripDartComments(File('lib/basic/basic_hud.dart').readAsStringSync());
  final String sceneSource =
      _stripDartComments(File('lib/basic/scene_preview.dart').readAsStringSync());

  group('basicSceneRect geometry', () {
    test('landscape maps the full stage onto the logical window exactly once', () {
      // 900x420 逻辑窗口：stageScale = 420/1080，stage 宽 = 900/(420/1080)。
      final StageGeometry geometry =
          StageGeometry(logicalWidth: 900, logicalHeight: 420);
      final HudStage stage = HudStage(
        scale: geometry.stageScale,
        width: geometry.stageWidth,
        height: StageGeometry.baseHeight,
      );
      expect(geometry.stageScale, closeTo(420 / 1080, 1e-12));
      expect(stage.width, closeTo(900 / (420 / 1080), 1e-9));

      final Rect? rect =
          basicSceneRect(portrait: false, geometry: geometry, stage: stage);
      expect(rect, isNotNull);
      // 横屏整窗 = 逻辑尺寸本身；如果这里只乘一次就够了，说明没有第二次换算。
      expect(rect!.left, closeTo(0, 1e-9));
      expect(rect.top, closeTo(0, 1e-9));
      expect(rect.width, closeTo(900, 1e-6));
      expect(rect.height, closeTo(420, 1e-6));
    });

    test('portrait returns stage units so the Transform stays the only scale', () {
      final StageGeometry geometry = StageGeometry.withScale(
        stageScale: 0.4,
        logicalWidth: 432,
        logicalHeight: 828,
        originY: 20,
      );
      const HudStage stage = HudStage(scale: 1, width: 1080, height: 2070);

      final Rect? rect =
          basicSceneRect(portrait: true, geometry: geometry, stage: stage);
      expect(rect, isNotNull);
      // 舞台单位原样返回：既不能被乘 stageScale（0.4），也不能被裁到 Qt 播放条
      // 上沿 984（那会在播放条下面露出 Scaffold 黑底）。
      expect(rect, const Rect.fromLTWH(0, 0, 1080, 2070));
    });

    test('refuses stages that cannot frame the model', () {
      final StageGeometry geometry = StageGeometry.withScale(
        stageScale: 0.4,
        logicalWidth: 432,
        logicalHeight: 828,
      );
      expect(basicSceneMinExtent, 320);
      // 高度不足一条窄缝 → 不挂场景（压扁的 1920x1080 取景没有意义）。
      expect(
        basicSceneRect(
          portrait: true,
          geometry: geometry,
          stage: const HudStage(scale: 1, width: 1080, height: 300),
        ),
        isNull,
      );
      // 非有限尺寸直接拒绝，绝不把 NaN/∞ 交给 PlatformView。
      expect(
        basicSceneRect(
          portrait: true,
          geometry: geometry,
          stage: const HudStage(scale: 1, width: double.infinity, height: 2070),
        ),
        isNull,
      );
    });
  });

  group('stage units are converted exactly once', () {
    test('the only stageScale in executable code is the portrait identity', () {
      // 注释已被剥离。判据落在 pointerSpace 这一块里（局部白盒断言，不惩罚
      // 别处合法新增的同名字符串），同时要求全局出现次数等于块内次数：只要
      // 还有任何一处 stageScale 在块外，就意味着又乘/又除了一次。
      final int blockStart = hudSource.indexOf('final StageGeometry pointerSpace');
      expect(blockStart, greaterThanOrEqualTo(0));
      final int blockEnd = hudSource.indexOf(': geometry;', blockStart);
      expect(blockEnd, greaterThan(blockStart));
      final String pointerBlock = hudSource.substring(blockStart, blockEnd);
      final int inBlock = 'stageScale'.allMatches(pointerBlock).length;
      expect(inBlock, 1);
      expect('stageScale'.allMatches(hudSource).length, inBlock);
      expect(pointerBlock.contains('stageScale: 1,'), isTrue);
    });

    test('landscape goes through rectToLogical, portrait does not', () {
      expect(
        hudSource.contains('portrait ? stageRect : geometry.rectToLogical(stageRect)'),
        isTrue,
      );
      expect(hudSource.contains('Rect.fromLTWH(0, 0, stage.width, stage.height)'), isTrue);
    });
  });

  group('scene is mounted on every screen, first screen included', () {
    test('the old null short-circuits are gone', () {
      // 竖屏（geometry == null）曾经整条短路，首屏（无歌无专辑）也曾被丢掉。
      expect(hudSource.contains('this.geometry == null ? null'), isFalse);
      expect(hudSource.contains('basicSceneContentHeight'), isFalse);
      expect(hudSource.contains('basicNavigationLeft(stage.width)'), isFalse);
      expect(
        hudSource.contains('_scene(state, geometry, stage, portrait: portrait)'),
        isTrue,
      );
    });

    test('the default GLB is mounted without a selected song or album', () {
      // _scene 把两个可能为空的 id 原样交给 ScenePreview；空 id 由 ScenePreview
      // 自己的默认 model 兜底（lib/basic/scene_preview.dart:32-33）。
      expect(hudSource.contains("songId: state.song?.id ?? ''"), isTrue);
      expect(
        hudSource.contains("albumId: state.album?.id ?? state.song?.albumId ?? ''"),
        isTrue,
      );
      expect(hudSource.contains('ScenePreview('), isTrue);
      expect(basicSceneDefaultModel, 'Assets/models/archive-assembly.glb');
    });

    test('only the lyrics phase hides it, and the source says why', () {
      expect(hudSource.contains('state.phase == BasicPhase.lyrics'), isTrue);
    });
  });

  group('HUD keeps the first claim on pointers', () {
    test('the gate only registers itself when the frame really hit something', () {
      expect(hudSource.contains('class _RenderHudPointerGate extends RenderBox'), isTrue);
      expect(
        hudSource.contains(
          'bool hitTest(BoxHitTestResult result, {required Offset position})',
        ),
        isTrue,
      );
      expect(hudSource.contains('if (resolve(position) == null)'), isTrue);
      final int firstFalse = hudSource.indexOf('return false;');
      final int registration =
          hudSource.indexOf('result.add(BoxHitTestEntry(this, position));');
      expect(registration, greaterThan(0));
      // 两个 false 分支都必须排在登记命中之前。
      expect(firstFalse, inInclusiveRange(0, registration));
      // 旧实现（无条件 translucent 手势层）不能再回来。
      expect(hudSource.contains('HitTestBehavior.translucent'), isFalse);
    });

    test('the paint layer cannot absorb pointers', () {
      final int ignore = hudSource.indexOf('IgnorePointer(');
      final int painter = hudSource.indexOf('painter: HudStagePainter(');
      expect(ignore, greaterThan(0));
      expect(painter, greaterThan(ignore));
    });

    test('scene sits at the bottom, gate on top', () {
      final int scene = hudSource.indexOf('if (scene != null) scene');
      final int painter = hudSource.indexOf('painter: HudStagePainter(');
      final int gate = hudSource.indexOf('child: HudPointerGate(');
      expect(scene, greaterThan(0));
      expect(painter, greaterThan(scene));
      expect(gate, greaterThan(painter));
    });

    test('dispatch still owns the player fraction branches', () {
      expect(hudSource.contains("hit.action.startsWith('player:seek-fraction:')"), isTrue);
      expect(hudSource.contains("hit.action.startsWith('player:volume-fraction:')"), isTrue);
      // 抬起点重新查一遍命中表：没命中就什么都不做（不吞、不发假命令）。
      expect(
        RegExp(r'final HudHit\? hit = layer\.hitAt\(frame\.hits, local\);\s*if \(hit == null\) \{\s*return;')
            .hasMatch(hudSource),
        isTrue,
      );
      expect(
        RegExp(r'final Offset stagePoint = layer\.geometry\.toStage\(local\);')
            .hasMatch(hudSource),
        isTrue,
      );
      // 比例算不出来时不许回落到命中表里的占位标签（'player:seek-fraction:0'
      // 会把一次进度条点击伪造为「跳到曲首」）：action == null 直接 return。
      expect(
        RegExp(r'if \(action == null\) \{\s*return;\s*\}\s*onAction\(action\);\s*return;')
            .hasMatch(hudSource),
        isTrue,
      );
      expect(hudSource.contains("action ?? 'player:seek-fraction:0'"), isFalse);
      final int nullBranch = hudSource.indexOf('if (action == null) {');
      final int fallback = hudSource.indexOf('\n    onAction(hit.action);');
      expect(nullBranch, greaterThanOrEqualTo(0));
      expect(fallback, greaterThan(nullBranch));
    });

    test('press and release must resolve to the same action (QML MouseArea)', () {
      // 旧实现只看抬起点：从控件 A 拖到 B 上松手会触发 B。Qt 侧 3D 交互全在
      // QML MouseArea 里，判定的是「按下与抬起同一 item」，这里对齐它。
      expect(hudSource.contains('String? _pressedAction;'), isTrue);
      expect(hudSource.contains('if (event is PointerDownEvent) {'), isTrue);
      expect(hudSource.contains('if (event is PointerCancelEvent) {'), isTrue);
      expect(
        hudSource.contains('if (resolve(event.localPosition)?.action != pressed) return;'),
        isTrue,
      );
      expect(hudSource.contains('if (pressed == null) return;'), isTrue);
    });
  });

  group('slow startup is a hint, real failures stay visible', () {
    test('the startup timeout never tears the platform view down', () {
      // 老 WebView 无 import maps 时模块解析失败既不触发 window error 也不触发
      // onReceivedError；到点只把 loading 文案升级成“仍在启动”，绝不置 _error，
      // 否则 build 会卸载 AndroidView、ready 又被 _error 挡住，场景永久打死。
      expect(sceneSource.contains('static const Duration _startupTimeout'), isTrue);
      expect(sceneSource.contains('Timer(_startupTimeout,'), isTrue);
      expect(sceneSource.contains('void _armStartupTimer()'), isTrue);
      expect(sceneSource.contains('void _cancelStartupTimer()'), isTrue);
      expect(sceneSource.contains('String? _slowHint;'), isTrue);
      expect(
        sceneSource.contains(r"'3D 场景仍在启动…（已 ${_startupTimeout.inSeconds} 秒）'"),
        isTrue,
      );
      // 计时器回调里只 setState 提示，不允许出现 _fail( 或 onReady 调用。
      final int timerStart = sceneSource.indexOf('Timer(_startupTimeout,');
      final int timerEnd = sceneSource.indexOf('void _cancelStartupTimer()', timerStart);
      final String timerBody = sceneSource.substring(timerStart, timerEnd);
      expect(timerBody.contains('setState('), isTrue);
      expect(timerBody.contains('_slowHint = '), isTrue);
      expect(timerBody.contains('_fail('), isFalse);
      expect(timerBody.contains('onReady'), isFalse);
      // 第二段提示（45s）：WebView 过旧时至少给一个说法；同样只换文案。
      expect(sceneSource.contains('_unsupportedHintTimeout = Duration(seconds: 45)'), isTrue);
      expect(
        sceneSource.contains(r"'3D 场景仍未就绪（已 ${_unsupportedHintTimeout.inSeconds} 秒）：'"),
        isTrue,
      );
      final int secondStart =
          sceneSource.indexOf('Timer(_unsupportedHintTimeout - _startupTimeout,');
      final int secondEnd = sceneSource.indexOf('void _cancelStartupTimer()', secondStart);
      final String secondBody = sceneSource.substring(secondStart, secondEnd);
      expect(secondBody.contains('setState('), isTrue);
      expect(secondBody.contains('_slowHint = '), isTrue);
      expect(secondBody.contains('_fail('), isFalse);
      expect(secondBody.contains('onReady'), isFalse);
      expect(secondBody.contains('_error = '), isFalse);
      // 超时起点必须在资源清单确认之后，而不是 initState。
      expect(
        sceneSource.indexOf('setState(() => _assetChecked = true);') <
            sceneSource.indexOf('_armStartupTimer();'),
        isTrue,
      );
    });

    test('only a real error unmounts the platform view; ready clears the hint', () {
      // 挂载条件只由 _error 决定：慢启动期间 AndroidView 必须继续在树上。
      expect(
        sceneSource.contains('if (_assetChecked && _error == null)\n              AndroidView('),
        isTrue,
      );
      expect(sceneSource.contains('_LoadingStatus(message: _slowHint)'), isTrue);
      expect(sceneSource.contains('final String? message;'), isTrue);
      // ready 分支必须清掉慢启动提示，迟到的就绪才能恢复成正常场景。
      final int readyCase = sceneSource.indexOf('case BasicSceneEventKind.ready:');
      final int errorCase = sceneSource.indexOf('case BasicSceneEventKind.error:');
      expect(readyCase, greaterThan(0));
      expect(errorCase, greaterThan(readyCase));
      final String readyBody = sceneSource.substring(readyCase, errorCase);
      expect(readyBody.contains('_slowHint = null;'), isTrue);
      expect(readyBody.contains('_ready = true;'), isTrue);
      // 真错误路径不变：首帧失败仍走 _fail(message) 落 _error，面板因此显示 _ErrorStatus。
      expect(sceneSource.contains('_fail(message);'), isTrue);
      expect(sceneSource.contains('_ErrorStatus(message: _error!)'), isTrue);
    });

    test('onReady is reported exactly once even after a ready', () {
      // 文档承诺 onReady 恰好一次：报过 true 之后失败只更新可见错误，不再回调。
      expect(
        RegExp(r'void _reportFailure\(\) \{\s*if \(_failureReported\) return;\s*_failureReported = true;')
            .hasMatch(sceneSource),
        isTrue,
      );
      expect(sceneSource.contains('if (_ready) return;'), isTrue);
      final int reportFailure = sceneSource.indexOf('void _reportFailure()');
      final int readyGuard = sceneSource.indexOf('if (_ready) return;');
      expect(reportFailure, greaterThan(0));
      expect(readyGuard, greaterThan(reportFailure));
      // 失败必须被杀掉在途超时，否则超时还会再调一次 _fail。
      expect(sceneSource.contains('_cancelStartupTimer();\n    setState(() {'), isTrue);
    });

    test('a ready-time error never unmounts the scene (late-error channel)', () {
      // renderer.js:222-227 的 window error / unhandledrejection 在 ready 之后依然会 post；
      // 若此时仍 _fail，挂载闸门会卸载正在显示的 AndroidView，3D 就“延迟消失”。
      expect(sceneSource.contains('String? _lateError;'), isTrue);
      // sceneSource 已剥注释，所以锚点一律用代码而不是注释文字。
      final int errorCase = sceneSource.indexOf('case BasicSceneEventKind.error:');
      final int notReady = sceneSource.indexOf('if (!_ready) {', errorCase);
      final int lateWrite = sceneSource.indexOf('_lateError = message;', notReady);
      final int selectionCase = sceneSource.indexOf('case BasicSceneEventKind.selection:');
      expect(errorCase, greaterThan(0));
      expect(notReady, greaterThan(errorCase));
      expect(lateWrite, greaterThan(notReady));
      expect(selectionCase, greaterThan(lateWrite));
      // 首帧之前：先取到 message，再诚实失败（卸载 + 错误面板）。
      final String firstFrameBody = sceneSource.substring(errorCase, notReady);
      expect(firstFrameBody.contains('final String message = event.message'), isTrue);
      final String fatalBody = sceneSource.substring(notReady, lateWrite);
      expect(fatalBody.contains('_fail(message);'), isTrue);
      // 首帧之后：只记文案，不写 _error、不 _fail、不二次 onReady。
      expect(sceneSource.contains('setState(() {
          _lateError = message;'), isTrue);
      final String lateBody = sceneSource.substring(lateWrite, selectionCase);
      expect(lateBody.contains('_lateError = message;'), isTrue);
      expect(lateBody.contains('_fail('), isFalse);
      expect(lateBody.contains('onReady'), isFalse);
      expect(lateBody.contains('_error = '), isFalse);
      // 挂载闸门仍只看 _error，且晚到错误徽标叠在 AndroidView 之后（绘制在其上）。
      expect(
        sceneSource.contains('if (_assetChecked && _error == null)\n              AndroidView('),
        isTrue,
      );
      final int lateGate = sceneSource.indexOf('if (_ready && _error == null && _lateError != null)');
      final int platformView = sceneSource.indexOf(
        'hitTestBehavior: PlatformViewHitTestBehavior.opaque',
      );
      expect(lateGate, greaterThan(platformView));
      expect(
        sceneSource.contains('_LateErrorBadge(message: _lateError!)'),
        isTrue,
      );
      // 文案必须说清“仍在显示”，否则用户会以为 3D 已经不可用。
      expect(
        sceneSource.contains(r"'3D 场景运行中出现问题：$message（场景仍在显示）'"),
        isTrue,
      );
      // 新 PlatformView = 新一轮生命周期，上一轮的徽标必须复位。
      final int created = sceneSource.indexOf('void _onPlatformViewCreated(int id) {');
      final int createdEnd = sceneSource.indexOf('void _handleEvent(', created);
      expect(created, greaterThan(0));
      expect(createdEnd, greaterThan(created));
      final String createdBody = sceneSource.substring(created, createdEnd);
      expect(createdBody.contains('BasicSceneBridge.attach(id, _handleEvent);'), isTrue);
      expect(createdBody.contains('_lateError = null;'), isTrue);
    });
  });
}
