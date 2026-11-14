/// SCENE-PRODUCER-114：HUD → ScenePreview 的 theme/mode 生产者回归。
///
/// 真值来源：
/// - Qt/src/MusicSession.cpp:262：mode = (view["mode"] == "detail" && !music.current.isEmpty())
///   ? "detail" : "archive"——detail 必须同时满足“详情页”和“确实有当前曲目”。
/// - Qt/src/NativeScene.cpp:165-197 setMode / :199-202 theme(bool dark)：模式与昼夜是
///   两个独立输入，archive 只切换陈列状态，不销毁视图。
/// - lib/basic/scene_preview.dart:492-503：ready 之后 theme/mode 走 setScene 增量下发，
///   AndroidView 的 key 只跟 model 走，所以同一 model 下切歌/换专辑不需要重建视图。
///
/// 本文件的 widget 用例都在 iOS 覆盖下运行（ScenePreview 走可见说明分支），
/// 因为 widget 测试没有 Android 平台视图；寿命判据取 ScenePreview 的 Element 身份，
/// 身份键一旦回来，Element 必被替换，用例即失败。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_hud.dart';
import 'package:rhine_music_database/basic/basic_hud_resources.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/basic/scene_preview.dart';
import 'package:rhine_music_database/hud/input/hit_layer.dart';
import 'package:rhine_music_database/hud/protocol/hud_frame.dart';
import 'package:rhine_music_database/hud/text/glyph_font.dart';
import 'package:rhine_music_database/hud/text/glyph_run.dart';
import 'package:rhine_music_database/ui/layout/portrait_stage.dart';

SirenSong _song(String id, {String albumId = 'album-a'}) => SirenSong(
      id: id,
      title: '曲目 $id',
      artist: '塞壬唱片-MSR',
      album: '合集 $albumId',
      albumId: albumId,
      cover: '',
      sourceUrl: '',
      lyricUrl: '',
      durationMs: 0,
    );

SirenAlbum _album(String id, List<SirenSong> songs) => SirenAlbum(
      id: id,
      name: '专辑 $id',
      artist: '塞壬唱片-MSR',
      cover: '',
      songCount: songs.length,
      songs: songs,
    );

BasicGlyphPorts _ports() {
  final GlyphFontSet fonts = GlyphFontSet.empty;
  final GlyphText text = GlyphText.resourceOnly(fonts);
  return BasicGlyphPorts(glyphs: fonts, text: text);
}

Widget _landscapeHarness({required BasicViewState state}) {
  const Size size = Size(1920, 1080);
  final StageGeometry geometry = StageGeometry(
    logicalWidth: size.width,
    logicalHeight: size.height,
  );
  final HudStage stage = HudStage(
    scale: geometry.stageScale,
    width: geometry.stageWidth,
    height: StageGeometry.baseHeight,
  );
  return Directionality(
    textDirection: TextDirection.ltr,
    child: SizedBox(
      width: size.width,
      height: size.height,
      child: StageGeometryScope(
        geometry: geometry,
        child: HudStageScope(
          stage: stage,
          child: BasicHudSurface(
            state: state,
            ports: _ports(),
            onAction: (String _) {},
            geometry: geometry,
            stage: stage,
          ),
        ),
      ),
    ),
  );
}

/// 把一帧状态推进 HUD，返回 HUD 实际挂载的 ScenePreview。
Future<ScenePreview> _pump(WidgetTester tester, BasicViewState state) async {
  await tester.pumpWidget(_landscapeHarness(state: state));
  await tester.pump();
  expect(find.byType(ScenePreview), findsOneWidget);
  return tester.widget<ScenePreview>(find.byType(ScenePreview));
}

void _expectParams(
  ScenePreview preview, {
  required String songId,
  required String albumId,
  required double theme,
  required String mode,
}) {
  expect(preview.songId, songId);
  expect(preview.albumId, albumId);
  expect(preview.theme, theme);
  expect(preview.mode, mode);
  expect(preview.model, basicSceneDefaultModel);
  expect(preview.initialYaw, 0);
  expect(preview.onReady, isNull);
  // 不许出现第三种 mode/中间主题：契约只有这两个字符串与两端亮度。
  expect(
    <String>[basicSceneArchiveMode, basicSceneDetailMode],
    contains(preview.mode),
  );
  expect(preview.theme, anyOf(0.0, 1.0));
}

void main() {
  group('Qt 主题/模式生产者（纯）', () {
    test('dark 只映射 1.0，light 只映射 0.0（Qt bool，不造中间值）', () {
      expect(basicSceneTheme(const BasicViewState(dark: true)), 1.0);
      expect(basicSceneTheme(const BasicViewState(dark: false)), 0.0);
      expect(
        basicScenePreview(const BasicViewState(dark: false)).theme,
        0.0,
      );
      expect(
        basicScenePreview(const BasicViewState(dark: true)).theme,
        1.0,
      );
    });

    test('只有详情页且确实有当前曲目才请求 detail', () {
      final SirenSong song = _song('s1');
      expect(
        basicSceneMode(const BasicViewState(phase: BasicPhase.detail, song: song)),
        basicSceneDetailMode,
      );
      // 详情页但没有当前曲目：Qt 的 !music.current.isEmpty() 为假，必须 archive，
      // 场景绝不能凭空进入详情混合状态。
      expect(
        basicSceneMode(const BasicViewState(phase: BasicPhase.detail)),
        basicSceneArchiveMode,
      );
      final SirenAlbum album = _album('album-a', <SirenSong>[song]);
      expect(
        basicSceneMode(const BasicViewState(
          phase: BasicPhase.detail,
          album: album,
        )),
        basicSceneArchiveMode,
      );
    });

    test('曲库/启动有曲目也仍是 archive，歌词页按冻结契约回 archive', () {
      final SirenSong song = _song('s1');
      expect(
        basicSceneMode(const BasicViewState(phase: BasicPhase.library, song: song)),
        basicSceneArchiveMode,
      );
      expect(
        basicSceneMode(const BasicViewState(phase: BasicPhase.boot, song: song)),
        basicSceneArchiveMode,
      );
      // 契约分歧（已上报 Lead）：Qt 的歌词是覆盖层、不重新 setMode；
      // 112 的 producerContract 规定 phase == detail 才是 detail，本实现照契约执行。
      // 若 Lead 确认歌词应保持 detail，这里与 basic_hud.dart 的 basicSceneMode 一起改。
      expect(
        basicSceneMode(const BasicViewState(phase: BasicPhase.lyrics, song: song)),
        basicSceneArchiveMode,
      );
    });

    test('身份字段沿用原语义：无选中时是空串，专辑页用专辑 id', () {
      final SirenSong song = _song('s1');
      final SirenAlbum album = _album('album-a', <SirenSong>[song]);
      const BasicViewState empty = BasicViewState(phase: BasicPhase.library);
      expect(basicScenePreview(empty).songId, '');
      expect(basicScenePreview(empty).albumId, '');
      // 详情（从曲目进入）：albumId 回落到曲目自带的专辑 id。
      final ScenePreview fromSong = basicScenePreview(
        BasicViewState(phase: BasicPhase.detail, song: song),
      );
      expect(fromSong.songId, 's1');
      expect(fromSong.albumId, 'album-a');
      // 详情（从专辑进入）：显式打开的专辑优先，与既有实现一致。
      final ScenePreview fromAlbum = basicScenePreview(BasicViewState(
        phase: BasicPhase.detail,
        album: album,
        song: song,
      ));
      expect(fromAlbum.albumId, 'album-a');
      expect(fromAlbum.mode, basicSceneDetailMode);
    });

    test('生产函数本体不含任何身份键（补充守卫，主判据是元素寿命用例）', () {
      final String source = File('lib/basic/basic_hud.dart').readAsStringSync();
      final String body = _blockAfter(source, 'ScenePreview basicScenePreview(');
      expect(body.contains('key'), isFalse,
          reason: 'basicScenePreview 不得给 ScenePreview 传 key：'
              '身份键会销毁 AndroidView 并重载 GLB（RUNTIME-98 回归）');
      expect(body.contains('ValueKey'), isFalse);
      expect(body.contains('basicSceneIdentityKey'), isFalse);
    });
  });

  group('HUD 实际挂载的 ScenePreview 参数', () {
    testWidgets('light/dark × archive/detail × 有曲目/无曲目 都由状态决定',
        (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      // 启动空曲库：深色、archive、无 id。
      _expectParams(
        await _pump(tester, const BasicViewState(phase: BasicPhase.boot)),
        songId: '',
        albumId: '',
        theme: 1.0,
        mode: basicSceneArchiveMode,
      );

      // 曲库亮色：0.0，仍是 archive。
      _expectParams(
        await _pump(
          tester,
          const BasicViewState(phase: BasicPhase.library, dark: false),
        ),
        songId: '',
        albumId: '',
        theme: 0.0,
        mode: basicSceneArchiveMode,
      );

      // 详情 + 曲目 + 深色：1.0/detail。
      final SirenSong song = _song('s1');
      _expectParams(
        await _pump(
          tester,
          BasicViewState(phase: BasicPhase.detail, song: song),
        ),
        songId: 's1',
        albumId: 'album-a',
        theme: 1.0,
        mode: basicSceneDetailMode,
      );

      // 详情 + 无曲目：绝不允许 detail。
      _expectParams(
        await _pump(
          tester,
          const BasicViewState(phase: BasicPhase.detail, dark: false),
        ),
        songId: '',
        albumId: '',
        theme: 0.0,
        mode: basicSceneArchiveMode,
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('HUD 的参数与 basicScenePreview 逐字段一致（不是另一份字面量）',
        (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final SirenSong song = _song('s9', albumId: 'album-z');
      final BasicViewState state = BasicViewState(
        phase: BasicPhase.detail,
        song: song,
        dark: false,
      );
      final ScenePreview mounted = await _pump(tester, state);
      final ScenePreview produced = basicScenePreview(state);
      expect(mounted.songId, produced.songId);
      expect(mounted.albumId, produced.albumId);
      expect(mounted.model, produced.model);
      expect(mounted.theme, produced.theme);
      expect(mounted.mode, produced.mode);
      expect(mounted.initialYaw, produced.initialYaw);
      expect(mounted.onReady, produced.onReady);
    });
  });

  group('同一 model 下的视图寿命（切歌/换专辑/切昼夜/进出详情不重建）', () {
    testWidgets('连续状态变化保持同一个 ScenePreview Element，且始终没有身份键',
        (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final SirenSong songA = _song('s1', albumId: 'album-a');
      final SirenSong songB = _song('s2', albumId: 'album-b');
      final SirenAlbum albumB = _album('album-b', <SirenSong>[songB]);

      final ScenePreview preview = await _pump(
        tester,
        BasicViewState(phase: BasicPhase.library, song: songA, albums: <SirenAlbum>[albumB]),
      );
      final Element first = tester.element(find.byType(ScenePreview));
      expect(preview.key, isNull);
      expect(preview.mode, basicSceneArchiveMode);
      expect(tester.getSize(find.byType(ScenePreview)), const Size(1131, 984));

      Future<void> expectSameElement(
        BasicViewState next, {
        required String songId,
        required String albumId,
        required double theme,
        required String mode,
      }) async {
        final ScenePreview updated = await _pump(tester, next);
        // 元素身份 = 没有销毁重建；一旦身份键回来，这里必然换成新 Element。
        expect(identical(tester.element(find.byType(ScenePreview)), first), isTrue,
            reason: '同一 model 下状态变化不得重建 ScenePreview（禁止身份 key 重挂载）');
        expect(updated.key, isNull);
        _expectParams(
          updated,
          songId: songId,
          albumId: albumId,
          theme: theme,
          mode: mode,
        );
        expect(tester.getSize(find.byType(ScenePreview)), const Size(1131, 984));
        expect(find.byType(ScenePreview), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      // 1) 打开详情（同一首歌）：archive → detail。
      await expectSameElement(
        BasicViewState(phase: BasicPhase.detail, song: songA),
        songId: 's1',
        albumId: 'album-a',
        theme: 1.0,
        mode: basicSceneDetailMode,
      );

      // 2) 切到另一首歌（连同专辑变化）：只换参数，不换视图。
      await expectSameElement(
        BasicViewState(phase: BasicPhase.detail, song: songB),
        songId: 's2',
        albumId: 'album-b',
        theme: 1.0,
        mode: basicSceneDetailMode,
      );

      // 3) 打开专辑详情（album 显式提供）：albumId 走专辑，视图仍是同一个。
      await expectSameElement(
        BasicViewState(phase: BasicPhase.detail, album: albumB, song: songB),
        songId: 's2',
        albumId: 'album-b',
        theme: 1.0,
        mode: basicSceneDetailMode,
      );

      // 4) 切回亮色：theme 走 setScene，不重载。
      await expectSameElement(
        BasicViewState(phase: BasicPhase.detail, album: albumB, song: songB, dark: false),
        songId: 's2',
        albumId: 'album-b',
        theme: 0.0,
        mode: basicSceneDetailMode,
      );

      // 5) 进入歌词页：视图继续存活；mode 按冻结契约回 archive（分歧已上报）。
      await expectSameElement(
        BasicViewState(phase: BasicPhase.lyrics, album: albumB, song: songB, dark: false),
        songId: 's2',
        albumId: 'album-b',
        theme: 0.0,
        mode: basicSceneArchiveMode,
      );

      // 6) 返回曲库、清空选中：songId/albumId 回空串，视图仍然不重建。
      await expectSameElement(
        const BasicViewState(phase: BasicPhase.library, dark: false),
        songId: '',
        albumId: '',
        theme: 0.0,
        mode: basicSceneArchiveMode,
      );

      // 7) 再次选歌（跨专辑）：仍旧是同一个 Element。
      await expectSameElement(
        BasicViewState(phase: BasicPhase.detail, song: songA, dark: false),
        songId: 's1',
        albumId: 'album-a',
        theme: 0.0,
        mode: basicSceneDetailMode,
      );
    });
  });
}

/// 取出 [marker] 之后第一个花括号块（只用于把源码守卫限制在生产函数体内）。
String _blockAfter(String source, String marker) {
  final int at = source.indexOf(marker);
  expect(at, greaterThanOrEqualTo(0), reason: 'missing source marker: $marker');
  final int start = source.indexOf('{', at);
  expect(start, greaterThanOrEqualTo(0), reason: 'no block after: $marker');
  int depth = 0;
  for (int index = start; index < source.length; index++) {
    final String ch = source[index];
    if (ch == '{') {
      depth++;
    }
    if (ch == '}') {
      depth--;
      if (depth == 0) {
        return source.substring(at, index + 1);
      }
    }
  }
  return source.substring(at);
}
