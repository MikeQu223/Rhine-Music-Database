// HUD-SYNC-TEXT-142 · 列表 <-> 3D 双向连续跟随（HUD 侧接线回归）。
//
// 列表拖动期间每次 move 都发连续条目位置；抬手仍只走 onLibraryScroll。
// 本文件只证明 HUD 这一侧在抬手前多次回调。

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_hud.dart';
import 'package:rhine_music_database/basic/basic_hud_resources.dart';
import 'package:rhine_music_database/basic/basic_art_cache.dart';
import 'package:rhine_music_database/basic/basic_cover_images.dart';
import 'package:rhine_music_database/basic/basic_discover_mapper.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/hud/input/hit_layer.dart';
import 'package:rhine_music_database/hud/protocol/hud_command.dart' show HudCommand, HudText, decodeHudCommands;
import 'package:rhine_music_database/hud/protocol/hud_frame.dart' show HudStage;
import 'package:rhine_music_database/hud/render/hud_painter.dart' show HudStagePainter;
import 'package:rhine_music_database/hud/text/glyph_font.dart';
import 'package:rhine_music_database/hud/modals/discover_modal.dart'
    show discoverModalBounds;
import 'package:rhine_music_database/hud/portrait/portrait_discover_page.dart'
    show PortraitDiscoverChip, PortraitDiscoverEntry, portraitDiscoverTabPrefix;
import 'package:rhine_music_database/hud/portrait/portrait_pages_gallery.dart'
    show PortraitGalleryTile;
import 'package:rhine_music_database/hud/widgets/discover_card.dart';
import 'package:rhine_music_database/hud/text/glyph_run.dart';
import 'package:rhine_music_database/ui/layout/portrait_bands.dart';
import 'package:rhine_music_database/ui/layout/portrait_stage.dart';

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

BasicViewState _library({double? listPosition}) => BasicViewState(
      phase: BasicPhase.library,
      songs: <SirenSong>[
        _song('s1', '第一首'),
        _song('s2', '第二首'),
        _song('s3', '第三首'),
        _song('s4', '第四首'),
        _song('s5', '第五首'),
      ],
      catalogLoaded: true,
      dark: true,
      listPosition: listPosition,
    );

/// 列表带右侧（landscape x>1100, y 219..829）的行 text 指纹：value@y。
///
/// 只取 ruler 行文字：滚动标题在列表带左侧（x<1100），不会被动画命令形状污染；
/// 同一 state 下的行位置只由滚动窗口决定，窗口不同则指纹必然不同。
List<String> _listBandRows(List<HudCommand> commands) => <String>[
      for (final HudCommand command in commands)
        if (command is HudText &&
            command.x > 1100 &&
            command.y > 219 &&
            command.y < 829)
          '${command.value}@${command.y}',
    ];

/// 40 行 + 语义 lane 的状态：`ready=false` 时 [BasicViewState.currentLaneItems] 恒空。
///
/// 行数必须够多，惯性用例才能越过拖动落点还不夹边。
BasicViewState _libraryLane({
  required bool ready,
  double? listPosition,
  int generation = 0,
}) {
  const int rows = 40;
  return BasicViewState(
    phase: BasicPhase.library,
    songs: <SirenSong>[for (int i = 0; i < rows; i++) _song('s$i', '第 $i 首')],
    catalogLoaded: true,
    dark: true,
    listPosition: listPosition,
    laneItems: <List<BasicListItem>>[
      const <BasicListItem>[],
      const <BasicListItem>[],
      const <BasicListItem>[],
      <BasicListItem>[
        for (int i = 0; i < rows; i++)
          BasicListItem(title: '第 $i 首', kind: 'song', index: i, id: 's$i', artist: '塞壬唱片'),
      ],
      const <BasicListItem>[],
    ],
    laneOffsets: const <int>[0, 0, 0, 0, 0],
    laneIndexReady: ready,
    laneItemsGeneration: generation,
    selectedLaneIndex: 0,
  );
}

/// pending 帧的列表行文字：`basicLibraryItems` 在 lane 就绪时也逐条画同一批行，
/// 因此只靠行文字分不出 pending —— 分界靠「可交互 vs 不可交互」，见下面的输入断言。
Widget _laneSurface(BasicViewState state, {
  required List<double> updates,
  required List<double> commits,
}) =>
    BasicHudSurface(
      state: state,
      ports: _ports(),
      onAction: (String _) {},
      onLibraryScrollUpdate: updates.add,
      onLibraryScroll: commits.add,
      geometry: const StageGeometry(logicalWidth: 1920, logicalHeight: 1080),
      stage: const HudStage(scale: 1, width: 1920, height: 1080),
    );

/// 真实 Surface 的发现页宿主：只为了让「方向 → 相邻行预热」在 widget 层可测。
Widget _discoverSurface(
  BasicDiscoverSnapshot page, {
  required double scroll,
  required BasicGlyphPorts ports,
}) =>
    BasicHudSurface(
      state: BasicViewState(phase: BasicPhase.library, dark: true),
      ports: ports,
      onAction: (String _) {},
      onDiscoverScrollChanged: (double _) {},
      discover: page,
      discoverScroll: scroll,
      modal: 'discover',
      geometry: const StageGeometry(logicalWidth: 1920, logicalHeight: 1080),
      stage: const HudStage(scale: 1, width: 1920, height: 1080),
    );

/// 竖屏发现页（真实 `PortraitStage`，几何由它自己注入）。
Widget _portraitDiscoverSurface(
  BasicDiscoverSnapshot page, {
  required double scroll,
  required BasicGlyphPorts ports,
}) =>
    PortraitStage(
      child: BasicHudSurface(
        state: BasicViewState(phase: BasicPhase.library, dark: true),
        ports: ports,
        onAction: (String _) {},
        onDiscoverScrollChanged: (double _) {},
        discover: page,
        discoverScroll: scroll,
        modal: 'discover',
      ),
    );

/// 竖屏「收藏专辑」封面网格（lane 4）。
Widget _portraitGallerySurface(
  List<PortraitGalleryTile> tiles, {
  required double scroll,
  required BasicGlyphPorts ports,
}) =>
    PortraitStage(
      child: BasicHudSurface(
        state: BasicViewState(phase: BasicPhase.library, dark: true),
        ports: ports,
        onAction: (String _) {},
        onGalleryScrollChanged: (double _) {},
        savedGalleryTiles: tiles,
        galleryScroll: scroll,
        savedOverview: false,
        savedLane: 4,
        modal: 'saved',
      ),
    );

/// 收藏封面网格的一页长瓦片。
List<PortraitGalleryTile> _galleryTiles({int count = 40}) => <PortraitGalleryTile>[
  for (int i = 0; i < count; i += 1)
    PortraitGalleryTile(
      title: '歌单 $i',
      subtitle: '艺人 $i',
      cover: 'https://c/cover-$i.jpg',
      action: 'music:index:$i',
      isPlaylist: true,
      playAction: 'mobile:play-collection:$i',
    ),
];

/// 横屏发现页的一页长条目（首图 + 足够多的瓦片，保证滚一帧就能换行）。
BasicDiscoverSnapshot _discoverPage(String tab, {int count = 40}) =>
    BasicDiscoverSnapshot(
      tabs: <PortraitDiscoverChip>[
        PortraitDiscoverChip(
          label: tab == 'playlists' ? '推荐歌单' : '新歌速递',
          action: '$portraitDiscoverTabPrefix$tab',
          selected: true,
        ),
      ],
      tab: tab,
      entries: <PortraitDiscoverEntry>[
        for (int i = 0; i < count; i += 1)
          PortraitDiscoverEntry(
            index: i,
            title: '条目 $i',
            artist: '艺人 $i',
            kind: 'playlist',
            image: 'https://c/cover-$i.jpg',
          ),
      ],
    );

void main() {
  testWidgets('pending 索引：拖动全程零回调、抬手零提交 onLibraryScroll',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final List<double> updates = <double>[];
    final List<double> commits = <double>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _laneSurface(_libraryLane(ready: false), updates: updates, commits: commits),
      ),
    ));
    await tester.pump();

    final Rect list = basicLibraryListStageRect(portrait: false, width: 1920);
    final Offset start = Offset(list.center.dx, list.top + 120);

    final TestGesture gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -40), timeStamp: Duration(milliseconds: 16 * (i + 1)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // pending 的起手位置没有语义（currentLaneItems 恒空）：起点回调、每次 move 的
    // 小数位置、抬手落点一个都不能发，否则 3D 会按旧代次的行号跳一下。
    expect(updates, isEmpty, reason: 'pending 期间不许发连续位置');
    expect(commits, isEmpty, reason: 'pending 期间不许提交落点');

    await gesture.up();
    await tester.pump();
    expect(commits, isEmpty, reason: 'pending 抬手不得提交 onLibraryScroll');
    expect(updates, isEmpty);
  });

  testWidgets('拖动中途转 pending：当场取消拖动，后续 move/抬手都不提交',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final List<double> updates = <double>[];
    final List<double> commits = <double>[];
    late StateSetter rebuild;
    BasicViewState state = _libraryLane(ready: true);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (BuildContext context, StateSetter setState) {
          rebuild = setState;
          return _laneSurface(state, updates: updates, commits: commits);
        }),
      ),
    ));
    await tester.pump();

    final Rect list = basicLibraryListStageRect(portrait: false, width: 1920);
    final Offset start = Offset(list.center.dx, list.top + 120);
    final TestGesture gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 3; i++) {
      await gesture.moveBy(const Offset(0, -40), timeStamp: Duration(milliseconds: 16 * (i + 1)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(updates, isNotEmpty, reason: '就绪时先真的拖起来，才能验证中途转 pending');
    final int readyUpdates = updates.length;
    final int readyCommits = commits.length;

    // 拖动第 2 段：controller 的下一批 lane 还没到，就绪位翻成 false。
    rebuild(() => state = _libraryLane(ready: false));
    await tester.pump();
    for (var i = 0; i < 2; i++) {
      await gesture.moveBy(const Offset(0, -40), timeStamp: Duration(milliseconds: 16 * (i + 5)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(updates.length, readyUpdates, reason: '转 pending 后不再发连续位置');
    expect(commits.length, readyCommits, reason: '转 pending 后不发落点');

    await gesture.up();
    await tester.pump();
    expect(commits.length, readyCommits, reason: 'pending 中的抬手不得提交');
  });

  testWidgets('惯性途中转 pending：立即停住且永不提交吸附行',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final List<double> updates = <double>[];
    final List<double> commits = <double>[];
    late StateSetter rebuild;
    BasicViewState state = _libraryLane(ready: true);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (BuildContext context, StateSetter setState) {
          rebuild = setState;
          return _laneSurface(state, updates: updates, commits: commits);
        }),
      ),
    ));
    await tester.pump();

    final Rect list = basicLibraryListStageRect(portrait: false, width: 1920);
    final Offset start = Offset(list.center.dx, list.top + 400);
    Duration stamp = const Duration(milliseconds: 32);
    final TestGesture gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 32));
    for (var i = 0; i < 5; i++) {
      stamp += const Duration(milliseconds: 32);
      await gesture.moveBy(const Offset(0, -20), timeStamp: stamp);
      await tester.pump(const Duration(milliseconds: 32));
    }
    stamp += const Duration(milliseconds: 32);
    await gesture.up(timeStamp: stamp);
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(commits, isEmpty, reason: '滑行途中不能提交');
    final int coastingUpdates = updates.length;

    // 惯性还没停就翻代次：滑行/吸行必须当场收尾，绝不能在 pending 里落一次提交。
    rebuild(() => state = _libraryLane(ready: false));
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(updates.length, coastingUpdates, reason: '转 pending 后滑行必须停住，不再发位置');
    expect(commits, isEmpty, reason: 'pending 收尾不得提交吸附行');

    await tester.pumpAndSettle(
      const Duration(milliseconds: 16),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 10),
    );
    expect(commits, isEmpty, reason: 'pending 收尾后也不得补交');
  });

  testWidgets('就绪→pending→就绪（中途无 move）：抬手不得提交陈旧窗口，新代次按新位置起手',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final List<double> updates = <double>[];
    final List<double> commits = <double>[];
    late StateSetter rebuild;
    BasicViewState state = _libraryLane(ready: true);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (BuildContext context, StateSetter setState) {
          rebuild = setState;
          return _laneSurface(state, updates: updates, commits: commits);
        }),
      ),
    ));
    await tester.pump();

    final Rect list = basicLibraryListStageRect(portrait: false, width: 1920);
    final Offset start = Offset(list.center.dx, list.top + 120);
    final TestGesture gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, -60), timeStamp: const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(updates, isNotEmpty, reason: '就绪时先真的拖起来');

    // 拖动中途翻成 pending（无任何 move），再在下一批索引到达时翻回就绪——
    // 这就是 controller 换 lane 代次的真实时序。
    rebuild(() => state = _libraryLane(ready: false));
    await tester.pump();
    rebuild(() => state = _libraryLane(ready: true, generation: 1, listPosition: 12.0));
    await tester.pump();

    // 中途没有 move，抬手是唯一的"落点候选"。陈旧窗口若没被清掉，这里会提交它。
    final int commitsBefore = commits.length;
    final int updatesBefore = updates.length;
    await gesture.up();
    await tester.pump();
    expect(commits.length, commitsBefore,
        reason: '没有一次 move 落在这个代次里：抬手不得把旧窗口提交成新代次的行号');
    expect(updates.length, updatesBefore, reason: '被取消的手势不该补发位置');

    // 下一次拖动必须从新代次给出的窗口（12.0）起手，而不是残留的旧窗口。
    updates.clear();
    final TestGesture next = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    await next.moveBy(const Offset(0, -60), timeStamp: const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(updates, isNotEmpty);
    expect(updates.first, closeTo(12.0, 1e-9),
        reason: '新就绪帧的窗口由 listPosition=12.0 决定，陈旧 _dragPosition 会遮住它');
    expect(updates.first, isNot(closeTo(0.0, 1e-9)),
        reason: '旧窗口从 0 起手；起点必须已换成新代次的 12.0');
    await next.up();
    await tester.pump();
  });

  group('相邻行封面预热', () {
  test('方向只由同一页相邻两次滚动量决定，换 identity 不算反向滚动', () {
    final BasicPrefetchDirection direction = BasicPrefetchDirection();
    expect(direction.sample(identity: 'discover:tab:a', scroll: 0), 0,
        reason: '第一次采样没有可比的前值，不该猜方向');
    expect(direction.sample(identity: 'discover:tab:a', scroll: 240), 1,
        reason: '向下滚 → 读下一行');
    expect(direction.sample(identity: 'discover:tab:a', scroll: 240), 0,
        reason: '同一滚动量不是方向');
    expect(direction.sample(identity: 'discover:tab:a', scroll: 120), -1,
        reason: '向上滚 → 读上一行');
    // 切页/切 tab/切 lane：identity 换了，归零不能算成「向上滚」。
    expect(direction.sample(identity: 'discover:tab:b', scroll: 0), 0,
        reason: '换页后首帧必须重新落种，否则会去读上一行');
    expect(direction.sample(identity: 'discover:tab:b', scroll: 90), 1);
    direction.reset();
    expect(direction.sample(identity: 'discover:tab:b', scroll: 0), 0,
        reason: 'reset 之后同样要重新落种');
  });

  testWidgets('真实 Surface：横屏发现页向下滚一帧 → 只预热可见行之后的相邻行',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _HoldingArtWorker worker = _HoldingArtWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: () async => '/nonexistent/basic_art',
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    final BasicGlyphPorts ports = BasicGlyphPorts(
      glyphs: GlyphFontSet.empty,
      text: GlyphText.resourceOnly(GlyphFontSet.empty),
      covers: covers,
    );
    final BasicDiscoverSnapshot page = _discoverPage('playlists', count: 400);

    // 首帧：方向未知（没有可比的前值），不许预热。可见封面的请求会照常出现
    // （`imageFor` 走 visible），所以只对「预热」这一批断言。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _discoverSurface(page, scroll: 0, ports: ports),
      ),
    ));
    await tester.pump();
    expect(worker.prefetchRequests, isEmpty, reason: '没有可比的前值时不猜方向');

    // 向下滚一帧：方向 = +1，只排「可见行之后那一行」的封面。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _discoverSurface(page, scroll: 300, ports: ports),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(worker.prefetchRequests, isNotEmpty, reason: '向下滚必须预热相邻行');
    // 预热 key 必须落在「相邻行」里，不能是当前可见的那批。
    final Rect bounds = discoverModalBounds(1920);
    final List<int> adjacent =
        DiscoverCard.adjacentIndices(bounds, page.entries.length, 300, 1);
    expect(
      worker.prefetchRequests.toSet(),
      <String>{
        for (final int index in adjacent) page.entries[index].image,
      },
      reason: '一帧只预热可见行之外的那一行',
    );
    expect(
      worker.prefetchRequests.toSet().length,
      worker.prefetchRequests.length,
      reason: '相邻行内同一封面只排一次',
    );

    covers.dispose();
    await cache.close();
  });

  testWidgets('真实 Surface：切到另一页/tab 后不派旧页面的预热任务',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _HoldingArtWorker worker = _HoldingArtWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: () async => '/nonexistent/basic_art',
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    final BasicGlyphPorts ports = BasicGlyphPorts(
      glyphs: GlyphFontSet.empty,
      text: GlyphText.resourceOnly(GlyphFontSet.empty),
      covers: covers,
    );

    // 首帧就停在「playlists 已滚到 300」：同一帧内没有可比的前值，方向未知；
    // 下一次 pump 才是同一页的 +1 方向。这样「切 tab」不会撞上一个已经合法
    // 排出的旧页面回调（`pumpWidget` 自己会结束帧并执行 post-frame）。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _discoverSurface(_discoverPage('playlists'), scroll: 300, ports: ports),
      ),
    ));
    await tester.pump();
    expect(worker.prefetchRequests, isEmpty, reason: '首帧没有前值，不猜方向');

    // 这一帧排出 playlists 的相邻行；`pumpWidget` 结束时旧回调已经合法执行。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _discoverSurface(_discoverPage('playlists'), scroll: 600, ports: ports),
      ),
    ));
    final int beforeSwitch = worker.prefetchRequests.length;
    expect(beforeSwitch, greaterThan(0), reason: '向下滚必须预热相邻行，先建立基线');

    // 切 tab（identity 换了）且滚动量归零：归零不得被算成「向上滚」，所以
    // 切 tab 之后一帧不许再排任何预热；旧页面的那批已在上一次 pump 里派出，
    // 不再重复追加，也不会去预取「上一行」。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _discoverSurface(_discoverPage('charts', count: 400), scroll: 0, ports: ports),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(worker.prefetchRequests.length, beforeSwitch,
        reason: '切 tab 后归零不得被当成向上滚，也不许把旧页面的相邻行再排一次');
    covers.dispose();
    await cache.close();
  });

  testWidgets('真实 Surface：竖屏发现页向下滚 → 相邻行入预取队列，切 tab 后不再排',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _HoldingArtWorker worker = _HoldingArtWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: () async => '/nonexistent/basic_art',
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    final BasicGlyphPorts ports = BasicGlyphPorts(
      glyphs: GlyphFontSet.empty,
      text: GlyphText.resourceOnly(GlyphFontSet.empty),
      covers: covers,
    );
    final BasicDiscoverSnapshot page = _discoverPage('playlists', count: 400);

    // 首帧：竖屏发现页没有可比的前值，不许预热（可见封面照常走 visible）。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _portraitDiscoverSurface(page, scroll: 0, ports: ports),
      ),
    ));
    await tester.pump();
    expect(worker.prefetchRequests, isEmpty, reason: '首帧不猜方向');

    // 向下滚：竖屏 painter 的可见行区间之后那一行进入 prefetch。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _portraitDiscoverSurface(page, scroll: 240, ports: ports),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final Set<String> pageCovers = <String>{
      for (final PortraitDiscoverEntry entry in page.entries) entry.image,
    };

    expect(worker.prefetchRequests, isNotEmpty,
        reason: '竖屏发现页的「相邻行」接线必须真的把 key 交出来');
    expect(worker.prefetchRequests.toSet().difference(pageCovers), isEmpty,
        reason: '预热的 key 必须都来自这一页的条目');
    final int beforeSwitch = worker.prefetchRequests.length;

    // 切 tab（identity 换了）且归零：不许被算成向上滚，也不许再排一次。
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _portraitDiscoverSurface(_discoverPage('charts', count: 400), scroll: 0, ports: ports),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(worker.prefetchRequests.length, beforeSwitch,
        reason: '切 tab 后归零不得被当成向上滚');
    covers.dispose();
    await cache.close();
  });

  testWidgets('真实 Surface：竖屏收藏封面网格向下滚 → 相邻行入预取队列',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _HoldingArtWorker worker = _HoldingArtWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: () async => '/nonexistent/basic_art',
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    final BasicGlyphPorts ports = BasicGlyphPorts(
      glyphs: GlyphFontSet.empty,
      text: GlyphText.resourceOnly(GlyphFontSet.empty),
      covers: covers,
    );
    final List<PortraitGalleryTile> tiles = _galleryTiles(count: 400);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _portraitGallerySurface(tiles, scroll: 0, ports: ports),
      ),
    ));
    await tester.pump();
    expect(worker.prefetchRequests, isEmpty, reason: '首帧不猜方向');

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: _portraitGallerySurface(tiles, scroll: 120, ports: ports),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final Set<String> tileCovers = <String>{
      for (final PortraitGalleryTile tile in tiles) tile.cover,
    };
    expect(worker.prefetchRequests, isNotEmpty,
        reason: 'saved 封面网格 lane≥3 的接线必须真的把相邻行 key 交出来');
    expect(worker.prefetchRequests.toSet().difference(tileCovers), isEmpty,
        reason: '预热的 key 必须都来自这一列的瓦片');
    expect(worker.prefetchRequests.toSet().length, worker.prefetchRequests.length,
        reason: '同一行内同一封面只排一次');
    covers.dispose();
    await cache.close();
  });

  test('帧内预热收集器：同一帧重复 key 只排一次，flush 后清空', () async {
    final _RecordingArtWorker worker = _RecordingArtWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: () async => '/nonexistent/basic_art',
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    final BasicGlyphPorts ports = BasicGlyphPorts(
      glyphs: GlyphFontSet.empty,
      text: GlyphText.resourceOnly(GlyphFontSet.empty),
      covers: covers,
    );
    final BasicHudPrefetch prefetch = BasicHudPrefetch();

    // 首图与列表行可能指向同一张封面；多面板也可能给同一 key。
    prefetch
      ..add('https://a/1.jpg')
      ..add('https://a/2.jpg')
      ..add('https://a/1.jpg')
      ..add('  ');
    expect(prefetch.keys, <String>['https://a/1.jpg', 'https://a/2.jpg'],
        reason: '同帧重复（含空串）在收集层就该合并');

    prefetch.flush(ports);
    await _settleArtQueue();
    expect(worker.requests, <String>['https://a/1.jpg', 'https://a/2.jpg']);
    expect(prefetch.keys, isEmpty, reason: 'flush 之后待发集合必须清空，否则下一帧会重复排');

    // 下一帧再收集同样两张：primeImages 自己会挡住在飞，这里只验证不会重复下单。
    prefetch
      ..add('https://a/1.jpg')
      ..add('https://a/2.jpg')
      ..flush(ports);
    await _settleArtQueue();
    expect(worker.requests, <String>['https://a/1.jpg', 'https://a/2.jpg'],
        reason: '跨帧重复同样不得重复下单');

    prefetch.reset();
    expect(prefetch.keys, isEmpty);
    covers.dispose();
    await cache.close();
  });

  test('primeImages 用 prefetch 排队，同一批/跨帧重复的 URL 只排一次', () async {
    final _RecordingArtWorker worker = _RecordingArtWorker();
    final BasicArtCache cache = BasicArtCache(
      directory: () async => '/nonexistent/basic_art',
      worker: worker,
    );
    final BasicCoverImages covers = BasicCoverImages(cache: cache);
    final BasicGlyphPorts ports = BasicGlyphPorts(
      glyphs: GlyphFontSet.empty,
      text: GlyphText.resourceOnly(GlyphFontSet.empty),
      covers: covers,
    );

    ports.primeImages(<String>['https://a/1.jpg', 'https://a/2.jpg', 'https://a/1.jpg']);
    await _settleArtQueue();
    expect(worker.requests, <String>['https://a/1.jpg', 'https://a/2.jpg'],
        reason: '同一批里的重复 URL 只排一次');
    expect(worker.priorities, everyElement(BasicArtRequestPriority.prefetch),
        reason: '相邻行是预热，不能抢可见请求的位置');

    // 滚一帧后又算到同一批：还要排队就会被 worker 记成第二次请求。
    ports.primeImages(<String>['https://a/1.jpg', 'https://a/2.jpg']);
    await _settleArtQueue();
    expect(worker.requests, <String>['https://a/1.jpg', 'https://a/2.jpg'],
        reason: '跨帧重复的相邻行必须去重');

    // 真要画的那张仍走 imageFor，并且把在飞的预热提成 visible。
    ports.imageFor('https://a/1.jpg');
    expect(worker.promoted, <String>['https://a/1.jpg'],
        reason: '可见查询必走 imageFor，不能靠 prime 冒充');
    covers.dispose();
    await cache.close();
  });
});

testWidgets('横屏列表拖动：抬手前连续发 ENTRY 位置，抬手才提交 onLibraryScroll',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final List<double> updates = <double>[];
    final List<double> commits = <double>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BasicHudSurface(
          state: _library(),
          ports: _ports(),
          onAction: (String _) {},
          onLibraryScrollUpdate: updates.add,
          onLibraryScroll: commits.add,
          geometry: const StageGeometry(logicalWidth: 1920, logicalHeight: 1080),
          stage: const HudStage(scale: 1, width: 1920, height: 1080),
        ),
      ),
    ));
    await tester.pump();

    final Rect list = basicLibraryListStageRect(portrait: false, width: 1920);
    expect(list.left, greaterThan(0));
    final Offset start = Offset(list.center.dx, list.top + 120);

    final TestGesture gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 3; i++) {
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 16));
    }

    // 抬手前必须已多次回调（start 一次 + 每次 move 一次），且是连续条目位置。
    expect(updates.length, greaterThanOrEqualTo(3),
        reason: '连续跟随要求拖动期间回调，而不是只在抬手时给一次');
    expect(commits, isEmpty, reason: '抬手前不能提交落点');
    expect(updates.first, closeTo(0, 1e-9), reason: '起点 = 当前窗口（选中项 0）');
    for (var i = 1; i < updates.length; i++) {
      expect(updates[i], greaterThanOrEqualTo(updates[i - 1]),
          reason: '手指向上 = 窗口朝更大的条目号连续推进');
      expect(updates[i], inInclusiveRange(0, 4));
    }
    expect(updates.last, greaterThan(updates.first), reason: '拖动必须真的改变窗口');

    await gesture.up();
    await tester.pump();
    expect(commits, hasLength(1), reason: '抬手只提交一次');
    expect(commits.single, closeTo(updates.last, 1e-9),
        reason: '提交落点必须等于最后一次连续位置（3D 与列表不跳变）');
  });

  testWidgets('抬手后外部 state.listPosition 生效：下一次拖动从新值起手（_dragPosition 不残留）',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final List<double> updates = <double>[];
    final BasicGlyphPorts ports = _ports();
    late StateSetter rebuild;
    BasicViewState state = _library();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (BuildContext context, StateSetter setState) {
          rebuild = setState;
          return BasicHudSurface(
            state: state,
            ports: ports,
            onAction: (String _) {},
            onLibraryScrollUpdate: updates.add,
            onLibraryScroll: (double _) {},
            geometry: const StageGeometry(logicalWidth: 1920, logicalHeight: 1080),
            stage: const HudStage(scale: 1, width: 1920, height: 1080),
          );
        }),
      ),
    ));
    await tester.pump();

    final Rect list = basicLibraryListStageRect(portrait: false, width: 1920);
    final Offset start = Offset(list.center.dx, list.top + 120);

    // 先真的拖一次再抬手：只有 _dragEnded 清掉 _dragPosition，下面外部值才可能生效；
    // 若清理丢失，残留的拖动窗口会遮住外部 listPosition，本用例必须红。
    TestGesture gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 16));
    expect(updates, isNotEmpty, reason: '拖动期间必须有连续位置');
    await gesture.up();
    await tester.pump();
    updates.clear();

    // 模拟宿主把 3D 层的连续位置投影回 state（141 的 controller.listPosition）。
    rebuild(() => state = _library(listPosition: 3.0));
    await tester.pump();

    gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, -60));
    await tester.pump(const Duration(milliseconds: 16));

    expect(updates, isNotEmpty);
    expect(updates.first, closeTo(3.0, 1e-9),
        reason: '外部 listPosition 必须是非拖动状态的窗口；残留 _dragPosition 会遮住它');

    // 但回调只看 _windowOf，真正会露馅的是"非拖动帧画了哪个窗口"：把屏上
    // 列表带的 text 与同一 state/listPosition=3.0 的参考帧逐条比对，残留
    // _dragPosition（例如 0.68）会画出不同的行/基线 → 红。
    await gesture.up();
    await tester.pump();
    // 显式重建一次并等滚动动画收敛：读到的既是"非拖动帧"（_dragPosition 已清空），
    // 也是静态命令形状（滚动标签收敛为单条 text），与参考帧可直接逐条比对。
    rebuild(() {});
    await tester.pumpAndSettle(
      const Duration(milliseconds: 50),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 10),
    );
    final HudStagePainter painted = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((CustomPaint p) => p.painter)
        .whereType<HudStagePainter>()
        .single;
    final BasicHudFrame reference = BasicHudFrame.build(
      state: state,
      ports: ports,
      width: 1920,
      height: 1080,
      portrait: false,
      listPosition: 3.0,
    );
    expect(
      _listBandRows(painted.envelope.commands.commands),
      _listBandRows(decodeHudCommands(reference.commands).commands),
      reason: '非拖动帧必须按外部 listPosition=3.0 绘制列表',
    );
  });

  testWidgets('竖屏 PortraitStage：同一 scale 下连续回调，动画自然收敛（ticker 不空转）',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final List<double> updates = <double>[];
    final List<double> commits = <double>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PortraitStage(
          child: BasicHudSurface(
            state: _library(),
            ports: _ports(),
            onAction: (String _) {},
            onLibraryScrollUpdate: updates.add,
            onLibraryScroll: commits.add,
          ),
        ),
      ),
    ));

    // 初始帧的滚动动画必须自己走到终态并停 ticker：不停就是 pumpAndSettle 超时（红）。
    await tester.pumpAndSettle(
      const Duration(milliseconds: 50),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 10),
    );

    // 命中带用同一处真值算（DPI 适配后 1 网格 = 1.3dp，带顶不再固定在网上）：
    // 直接取 basicLibraryListStageRect 的中心，避免测试自己拍一套 1080/393 的旧坐标。
    final Rect band = basicLibraryListStageRect(
      portrait: true,
      width: 1080,
      height: 1920,
      stageScale: 1,
    );
    final TestGesture gesture = await tester.startGesture(band.center);
    await tester.pump(const Duration(milliseconds: 16));
    // 第一次 move 会被 VerticalDragGestureRecognizer 的 touch slop（18px）吃掉，
    // 不产生 onUpdate（interaction_133_native_test.dart:547-554 有同源说明）；
    // 因此发三次 move：start + 两次有效 update = 3 次连续位置。
    for (var i = 0; i < 3; i++) {
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(updates.length, greaterThanOrEqualTo(3));
    expect(commits, isEmpty);
    expect(updates.first, closeTo(0, 1e-9));
    expect(updates.last, greaterThan(updates.first));
    expect(updates.last, inInclusiveRange(0, 4));

    await gesture.up();
    await tester.pump();
    expect(commits, hasLength(1));
    expect(commits.single, closeTo(updates.last, 1e-9));
  });

  testWidgets('D7：720 逻辑宽仍是 1080 舞台 + 唯一 scale，列表命中不被 720-789<0 误判',
      (WidgetTester tester) async {
    // LOGICAL 宽 720，舞台恒 1080；用 720 去减舞台坐标是混用坐标系。这里走真实 PortraitStage。
    expect(portraitStageWidthConstant, 1080);
    expect(basicLibraryListStageRect(portrait: true, width: 1080).left, 287);

    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final List<double> updates = <double>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PortraitStage(
          child: BasicHudSurface(
            state: _library(),
            ports: _ports(),
            onAction: (String _) {},
            onLibraryScrollUpdate: updates.add,
            onLibraryScroll: (double _) {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 50),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 10),
    );

    // stageScale = 720/1080 = 0.6667：屏幕 (600,800) → 舞台 (900,1200)，落在
    // 1:1 分割后的列表带（listTop=960，四行到 1334）内。
    final TestGesture gesture = await tester.startGesture(const Offset(600, 800));
    await tester.pump(const Duration(milliseconds: 16));
    // 与其它拖动用例同规则：第一次 move 被 touch slop 吃掉（只 _checkStart），
    // 所以发两次 move 才有 start + 1 次有效 update = 2 次连续位置。
    for (var i = 0; i < 2; i++) {
      await gesture.moveBy(const Offset(0, -60));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(updates.length, greaterThanOrEqualTo(2),
        reason: '窗口缩放后列表仍必须收到拖动（命中与绘制共用同一 scale）');
    expect(updates.last, inInclusiveRange(0, 4));
    await gesture.up();
    await tester.pump();
  });
}

/// 请求挂着不完成、只记录 URL/优先级的 worker 替身。

///
/// 记录请求 URL 与优先级的封面 worker 替身（不触网、不落盘）。
///
/// 请求**挂着不完成**：真实场景里相邻行的预热要么还在队列里、要么正在下载，
/// 这期间重复预热必须合并（真失败了才允许重试，不在本用例的验证范围）。
class _RecordingArtWorker implements BasicArtCacheWorker {
  final List<String> requests = <String>[];
  final List<BasicArtRequestPriority> priorities = <BasicArtRequestPriority>[];
  final List<String> promoted = <String>[];
  final Map<String, Completer<String?>> _held = <String, Completer<String?>>{};

  @override
  Future<String?> localPath(
    String url, {
    required String? baseDirectory,
    required BasicArtRequestPriority priority,
  }) {
    requests.add(url);
    priorities.add(priority);
    final Completer<String?> held = Completer<String?>();
    _held[url] = held;
    return held.future;
  }

  @override
  Future<TransferableTypedData?> readBytes(String path) async => null;

  @override
  void promote(String url) {
    promoted.add(url);
  }

  @override
  Future<void> close() async {
    for (final Completer<String?> held in _held.values) {
      if (!held.isCompleted) {
        held.complete(null);
      }
    }
    _held.clear();
  }
}

Future<void> _settleArtQueue() async {
  for (int i = 0; i < 16; i += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// 请求挂着不完成、只记录 URL 与优先级的 worker 替身（真实 Surface 用例用）。
class _HoldingArtWorker implements BasicArtCacheWorker {
  final List<String> requests = <String>[];
  final List<BasicArtRequestPriority> priorities = <BasicArtRequestPriority>[];

  /// 只看预热请求：可见封面（真正画到屏幕上的那些）由 `imageFor` 走 visible
  /// 优先级，它们出现在 [requests] 里并不代表预热被触发。
  List<String> get prefetchRequests => <String>[
    for (int i = 0; i < requests.length; i += 1)
      if (priorities[i] == BasicArtRequestPriority.prefetch) requests[i],
  ];
  final Map<String, Completer<String?>> _held = <String, Completer<String?>>{};

  @override
  Future<String?> localPath(
    String url, {
    required String? baseDirectory,
    required BasicArtRequestPriority priority,
  }) {
    requests.add(url);
    priorities.add(priority);
    final Completer<String?> held = Completer<String?>();
    _held[url] = held;
    return held.future;
  }

  @override
  Future<TransferableTypedData?> readBytes(String path) async => null;

  @override
  void promote(String url) {}

  @override
  Future<void> close() async {
    for (final Completer<String?> held in _held.values) {
      if (!held.isCompleted) {
        held.complete(null);
      }
    }
    _held.clear();
  }
}
