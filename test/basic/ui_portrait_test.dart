import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_hud.dart';
import 'package:rhine_music_database/basic/basic_hud_resources.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/hud/input/hit_layer.dart';
import 'package:rhine_music_database/hud/protocol/hud_frame.dart';
import 'package:rhine_music_database/hud/text/glyph_font.dart';
import 'package:rhine_music_database/hud/text/glyph_run.dart';

SirenSong _song(String id, String title) => SirenSong(
      id: id,
      title: title,
      artist: '塞壬唱片',
      album: '专辑',
      albumId: 'album-1',
      cover: '',
      sourceUrl: 'https://example.invalid/$id.mp3',
      lyricUrl: '',
      durationMs: 180000,
    );

BasicGlyphPorts _ports() {
  final GlyphFontSet fonts = GlyphFontSet.empty;
  final GlyphText text = GlyphText.resourceOnly(fonts);
  return BasicGlyphPorts(glyphs: fonts, text: text);
}

BasicViewState _library() => BasicViewState(
      phase: BasicPhase.library,
      songs: <SirenSong>[_song('s1', '第一首'), _song('s2', '第二首'), _song('s3', '第三首')],
      albums: <SirenAlbum>[
        SirenAlbum(id: 'album-1', name: '测试专辑', artist: '塞壬唱片', cover: '', songCount: 2, songs: <SirenSong>[_song('s1', '第一首')]),
      ],
      catalogLoaded: true,
      dark: true,
    );

HudHit _hit(BasicHudFrame frame, String action) =>
    frame.hits.firstWhere((HudHit hit) => hit.action == action);

void main() {
  group('portrait re-layout keeps one stage coordinate space', () {
    testWidgets('track list hits shift by exactly the portrait list offset', (WidgetTester tester) async {
      final BasicGlyphPorts ports = _ports();
      final BasicHudFrame landscape = BasicHudFrame.build(
        state: _library(),
        ports: ports,
        width: 1920,
        height: 1080,
        portrait: false,
        trackListMode: true,
      );
      final BasicHudFrame portrait = BasicHudFrame.build(
        state: _library(),
        ports: ports,
        width: 1080,
        height: 1920,
        portrait: true,
        trackListMode: true,
      );
      final HudHit landscapeOpen = _hit(landscape, 'open');
      final HudHit portraitOpen = _hit(portrait, 'open');
      // x 随 navigationLeft(width)=width-789 变化，两屏宽度不同，差值必须是宽度差。
      expect(portraitOpen.x - landscapeOpen.x,
          basicNavigationLeft(1080) - basicNavigationLeft(1920));
      expect(portraitOpen.width, landscapeOpen.width);
      expect(portraitOpen.y - landscapeOpen.y, basicPortraitListOffset);
      expect(portraitOpen.action, landscapeOpen.action);
      // 竖屏命令流确实用 save/translate/restore 承载同一次平移。
      final bool hasShift = portrait.commands.any((List<Object?> command) =>
          command.length >= 3 && command[0] == 'translate' && command[1] == 0 && command[2] == basicPortraitListOffset);
      expect(hasShift, isTrue);
    });

    testWidgets('player bar stays pinned to the bottom in both orientations', (WidgetTester tester) async {
      final BasicGlyphPorts ports = _ports();
      final BasicHudFrame landscape = BasicHudFrame.build(
        state: _library(),
        ports: ports,
        width: 1920,
        height: 1080,
        portrait: false,
        trackListMode: true,
      );
      final BasicHudFrame portrait = BasicHudFrame.build(
        state: _library(),
        ports: ports,
        width: 1080,
        height: 1920,
        portrait: true,
        trackListMode: true,
      );
      expect(_hit(landscape, 'player:toggle').y, greaterThanOrEqualTo(984));
      expect(_hit(portrait, 'player:toggle').y, greaterThanOrEqualTo(1824));
      // 列表行不会盖到播放条上（竖屏平移量小于 stage 高度 - 播放条）。
      expect(_hit(portrait, 'open').y, lessThan(_hit(portrait, 'player:toggle').y));
    });

    testWidgets('PortraitStage injects stage geometry that the surface consumes', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final List<String> actions = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: PortraitStage(
          child: BasicHudSurface(
            state: _library(),
            ports: _ports(),
            onAction: actions.add,
            trackListMode: true,
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
