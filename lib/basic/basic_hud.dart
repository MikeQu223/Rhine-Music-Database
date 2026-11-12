import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../hud/input/hit_layer.dart';
import '../hud/modals/lyrics_panel.dart' as lyrics;
import '../hud/pages/archive_page.dart';
import '../hud/pages/chrome.dart';
import '../hud/pages/directory_empty.dart';
import '../hud/pages/song_detail.dart' as detail;
import '../hud/player/player_bar.dart' as player;
import '../hud/protocol/hud_frame.dart';
import '../hud/protocol/hud_hit.dart';
import '../hud/render/hud_painter.dart';
import '../hud/widgets/track_ruler.dart' as ruler;
import '../ui/layout/portrait_stage.dart';
import 'basic_hud_resources.dart';
import 'basic_models.dart';
import 'scene_preview.dart';

/// 资料库名（Qt NativeHud.cpp:380 的 "MUSIC DATABASE / <libraryName>"）。
const String basicLibraryName = '塞壬唱片';

/// 竖屏重排时曲目列的平移量（stage unit）：列表 509 焦点行上下各 270 的
/// 可视带必须整体落在 1080 设计壳之下、播放条（stageHeight-96）之上；
/// 取 1000 时可视带为 1239..1779，1920 高竖屏的播放条从 1824 开始。
const double basicPortraitListOffset = 1000.0;

/// 侧栏起点：Qt NativeHud.cpp:408 `navigationLeft(width) = width - 789`。
double basicNavigationLeft(double width) => width - 789;

/// 一条可点条目：资料库首屏同时承载专辑与曲目，专辑页只承载该专辑曲目。
/// kind/index 指回 [BasicViewState] 的列表，绘制与命中共用。
class BasicListItem {
  const BasicListItem({required this.title, required this.kind, required this.index});

  final String title;
  final String kind;
  final int index;
}

/// 绘制与命中共用的一份列表真值。
List<BasicListItem> basicLibraryItems(BasicViewState state) {
  final SirenAlbum? album = state.album;
  if (state.phase == BasicPhase.detail && album != null) {
    return <BasicListItem>[
      for (var index = 0; index < album.songs.length; index++)
        BasicListItem(
          title: album.songs[index].title.isEmpty ? sirenUnknownTitle : album.songs[index].title,
          kind: 'song',
          index: index,
        ),
    ];
  }
  return <BasicListItem>[
    for (var index = 0; index < state.albums.length; index++)
      BasicListItem(
        title: state.albums[index].name.isEmpty ? '未命名专辑' : state.albums[index].name,
        kind: 'album',
        index: index,
      ),
    for (var index = 0; index < state.songs.length; index++)
      BasicListItem(
        title: state.songs[index].title.isEmpty ? sirenUnknownTitle : state.songs[index].title,
        kind: 'song',
        index: index,
      ),
  ];
}

/// 当前高亮条目：资料库首屏固定第一行，专辑页取当前曲目序号。
int basicSelectedItemIndex(BasicViewState state, List<BasicListItem> items) {
  if (items.isEmpty) {
    return 0;
  }
  final String? songId = state.song?.id;
  if (songId == null || songId.isEmpty) {
    return 0;
  }
  final List<SirenSong> pool = _songPool(state);
  // items 在资料库首屏是「专辑在前、曲目在后」，pool 只含曲目；
  // 直接用 pool 下标会把正在播放的歌高亮到错的物理行（少算专辑数）。
  for (var position = 0; position < items.length; position++) {
    final BasicListItem item = items[position];
    if (item.kind != 'song' || item.index >= pool.length) {
      continue;
    }
    if (pool[item.index].id == songId) {
      return position;
    }
  }
  return 0;
}

/// 一帧的扁平命令流 + 命中集合。绘制（HudStagePainter）与命中（HitLayer）
/// 消费同一份，禁止各自再推导坐标。
class BasicHudFrame {
  BasicHudFrame({required this.generation, required this.commands, required this.hits});

  final int generation;
  final List<List<Object?>> commands;
  final List<HudHit> hits;

  static int _generation = 0;

  static BasicHudFrame build({
    required BasicViewState state,
    required BasicGlyphPorts ports,
    required double width,
    required double height,
    required bool portrait,
    // Qt NativeHud.h:148 的默认值是 false（标题/ID 模式）；Tab 键切到曲目表。
    bool trackListMode = false,
  }) {
    final _HudSink sink = _HudSink();
    final bool dark = state.dark;
    HudChrome(sink, ports, dark: dark).chromeView(
      width: width,
      archiveMode: state.phase == BasicPhase.library && !portrait,
      // Qt NativeHud.cpp:272 只在「歌词态且当前播放项非空」时抑制遮罩。
      suppressMask: state.phase == BasicPhase.lyrics && state.song != null,
      libraryName: basicLibraryName,
      isLocal: false,
      isSiren: true,
      uid: '',
      provider: sirenProvider,
      archiveMaskStrength: HudChrome.defaultArchiveMaskStrength,
      updaterAvailable: false,
    );

    final bool songPage = state.song != null &&
        (state.phase == BasicPhase.detail || state.phase == BasicPhase.lyrics);
    if (songPage) {
      final detail.SongDetailDrawing drawing = detail.renderSongDetail(
        _detailState(state),
        width,
        glyphs: ports,
        images: const _NoImages(),
      );
      sink.addDrawing(drawing.commands, drawing.hits);
      if (drawing.delegatedTo == detail.songDetailDelegateLyricsPanel) {
        final double x = width * 0.56;
        final double usable = width - x - 59;
        final lyrics.LyricsPanelDrawing panel = lyrics.paintLyricsPanel(
          _lyricsModel(state, x, usable),
          ports,
        );
        sink.addDrawing(panel.commands, panel.hits);
      }
    } else {
      _paintLibrary(
        sink,
        ports,
        state,
        width,
        portrait: portrait,
        trackListMode: trackListMode,
      );
    }

    final player.PlayerBarDrawing bar = player.renderPlayerBar(
      _playerState(state),
      player.PlayerBarRect(0, height - player.playerBarRowHeight, width, player.playerBarRowHeight),
      dark,
      ports,
    );
    sink.addDrawing(bar.commands, bar.hits);

    // B 的 BasicAudioPort 没有播放模式契约，A 的 controller 也没有 mode 状态：
    // Qt 的 'player:mode' 键位在本版没有真实动作，移除命中而不是留死键。
    // 按钮外观仍由 renderPlayerBar 1:1 绘制。
    final List<HudHit> hits = <HudHit>[
      for (final HudHit hit in sink.hits)
        if (hit.action != 'player:mode') hit,
    ];

    _generation += 1;
    return BasicHudFrame(generation: _generation, commands: sink.commands, hits: hits);
  }

  static void _paintLibrary(
    _HudSink sink,
    BasicGlyphPorts ports,
    BasicViewState state,
    double width, {
    required bool portrait,
    required bool trackListMode,
  }) {
    final List<BasicListItem> items = basicLibraryItems(state);
    final int rawSelected = basicSelectedItemIndex(state, items);
    final int selected = items.isEmpty ? 0 : rawSelected.clamp(0, items.length - 1).toInt();
    final String currentId = items.isEmpty ? '' : _currentId(state, items[selected]);
    final String currentTitle = items.isEmpty ? '' : items[selected].title;
    final String currentArtist = state.song?.artist ?? state.album?.artist ?? '';
    final bool inAlbum = state.phase == BasicPhase.detail && state.album != null;
    // 列表模式必须声明 kind=song 才会走 Qt 的 archiveTrackList 分支；
    // 标题模式下回到条目真实 kind（专辑条目显示「打开专辑资料库 →」）。
    final String currentKind = trackListMode
        ? 'song'
        : (items.isEmpty ? 'song' : items[selected].kind);

    HudArchivePage(sink, ports, dark: state.dark).archive(
      width: width,
      s: HudArchiveState(
        libraryName: basicLibraryName,
        libraryIndex: selected,
        libraryTotal: items.length,
        selectedLane: 3,
        laneCount: 5,
        sourceOrderIndex: 2,
        provider: sirenProvider,
        isLocal: false,
        isSiren: true,
        // 专辑页走 Qt 的目录栈分支：archive() 自带「← 返回上一级」(music:parent)
        // 与「查看专辑详情 ↗」入口；返回键由 music:parent 映射到 controller.back()。
        directory: inAlbum,
        directoryKind: inAlbum ? 'album' : null,
        uid: '',
        restoringAccount: false,
        sourceLoading: state.loading,
        trackListMode: trackListMode,
        current: ArchiveItem(
          id: currentId,
          title: currentTitle.isEmpty ? sirenUnknownTitle : currentTitle,
          artist: currentArtist,
          kind: currentKind,
        ),
        libraryItemsEmpty: items.isEmpty,
        libraryItemsLength: items.length,
        selectedPhysicalRow: selected,
        sourceMessage: state.status,
      ),
      drawTrackList: (double _, HudArchiveState __) {},
      // Qt NativeHud.cpp:374-403 empty()：目录/来源/默认三分支 + 471/509/601/624/703 几何。
      // loading 时标题自动是「正在同步音乐资料…」，不是自造文案。
      drawEmpty: (double emptyWidth, HudArchiveState s) {
        HudDirectoryEmpty(sink, ports, dark: state.dark).empty(
          width: emptyWidth,
          s: HudDirectoryEmptyState(
            libraryName: basicLibraryName,
            selectedLane: s.selectedLane,
            isLocal: false,
            isSiren: true,
            uid: '',
            restoringAccount: false,
            sourceLoading: s.sourceLoading,
            providerName: basicLibraryName,
            directory: inAlbum,
            directoryStatus: state.status.isEmpty ? null : state.status,
            sourceMessage: state.status.isEmpty ? null : state.status,
          ),
        );
      },
      // 本版支持曲目表，Qt 因此画出 Tab Mode 键位（NativeHud.cpp:491-493）；
      // 切换由宿主在 BasicShell 上执行（archive:tab-mode），不改 controller。
      supportsTrackList: (HudArchiveState _) => true,
    );

    if (items.isEmpty) {
      // archive() 已在 current.id 为空时委派 drawEmpty 并返回；这里只结束本页。
      return;
    }

    final List<ruler.TrackListItem> values = <ruler.TrackListItem>[
      for (final BasicListItem item in items) ruler.TrackListItem(title: item.title, kind: item.kind),
    ];
    void drawList(_HudSink target) {
      ruler.HudTrackRuler(target, ports, dark: state.dark, glyphBounds: ports).archiveTrackList(
        x: basicNavigationLeft(width),
        width: width,
        values: values,
        selected: selected,
        selectedTitle: currentTitle,
        /// 本版没有逐帧时钟：用 reduced-motion 的静止位置（不是假动画）。
        position: selected.toDouble(),
      );
    }

    if (!trackListMode) {
      // Qt 标题模式：archive() 已画出标题/ID/打开按钮，不再叠曲目表。
      if (state.error.isNotEmpty) {
        hudText(sink, state.error, 59, 40, 16, dark: state.dark);
      }
      return;
    }

    if (portrait) {
      sink.shifted(0, basicPortraitListOffset, drawList);
    } else {
      drawList(sink);
    }

    if (state.error.isNotEmpty) {
      hudText(sink, state.error, 59, portrait ? 1120 : 40, 16, dark: state.dark);
    }
  }

  /// 专辑页的曲目池是 `album.songs`，资料库首屏是 `state.songs`。
  static List<SirenSong> _songPool(BasicViewState state) {
    final SirenAlbum? album = state.album;
    if (state.phase == BasicPhase.detail && album != null) {
      return album.songs;
    }
    return state.songs;
  }

  static String _currentId(BasicViewState state, BasicListItem item) {
    if (item.kind == 'album' && item.index < state.albums.length) {
      return state.albums[item.index].id;
    }
    final List<SirenSong> pool = _songPool(state);
    if (item.index < pool.length) {
      return pool[item.index].id;
    }
    return '';
  }

  static detail.SongDetailState _detailState(BasicViewState state) {
    final SirenSong? song = state.song;
    return detail.SongDetailState(
      provider: sirenProvider,
      officialPlayback: false,
      item: song == null
          ? null
          : detail.SongDetailItem(
              id: song.id,
              kind: 'song',
              title: song.title.isEmpty ? sirenUnknownTitle : song.title,
              artist: song.artist,
              artists: song.artist.isEmpty ? const <String>[] : <String>[song.artist],
              album: song.album,
              durationMs: song.durationMs,
              provider: sirenProvider,
            ),
      dark: state.dark,
      lyricsMode: state.phase == BasicPhase.lyrics,
      isSiren: true,
      providerName: basicLibraryName,
      uid: '',
      detailLoading: state.loading,
      player: detail.SongDetailPlayerState(
        currentIdentity: song == null ? null : 'siren:${song.id}',
        loading: state.buffering || state.loading,
        failed: state.playbackError.isNotEmpty,
      ),
      tracks: <detail.SongDetailTrack>[
        for (final SirenSong item in state.queue)
          detail.SongDetailTrack(
            id: item.id,
            title: item.title,
            artist: item.artist,
            durationMs: item.durationMs,
          ),
      ],
    );
  }

  static lyrics.LyricsPanelModel _lyricsModel(BasicViewState state, double x, double usable) {
    final SirenSong? song = state.song;
    final BasicLyricsDocument document = BasicLyricsDocument(
      lines: state.lyrics,
      offsetMs: 0,
      plainText: '',
      timed: state.lyrics.isNotEmpty,
    );
    return lyrics.LyricsPanelModel(
      x: x,
      width: usable,
      title: song?.title ?? '',
      artist: song?.artist ?? '',
      document: document.toLyricsDocument(),
      index: state.lyricIndex,
      status: state.lyricStatus,
      message: state.lyricMessage,
      seekable: state.durationMs > 0,
      provider: sirenProvider,
      isLocal: false,
      dark: state.dark,
    );
  }

  static player.PlayerBarState _playerState(BasicViewState state) {
    final SirenSong? song = state.song;
    return player.PlayerBarState(
      title: song?.title ?? '',
      artist: song?.artist ?? '',
      album: song?.album ?? '',
      status: state.playbackError.isNotEmpty ? state.playbackError : state.playerStatus,
      positionMs: state.positionMs,
      durationMs: state.durationMs,
      playing: state.playing,
      loading: state.buffering || state.loading,
      failed: state.playbackError.isNotEmpty,
      hasTrack: song != null,
      seekable: state.durationMs > 0,
      applicationVolume: false,
    );
  }
}

/// 命中/绘制共用外壳：CustomPaint 只重放本帧命令，手势层只解析命中。
class BasicHudSurface extends StatelessWidget {
  const BasicHudSurface({
    super.key,
    required this.state,
    required this.ports,
    required this.onAction,
    this.geometry,
    this.stage,
    this.trackListMode = false,
  });

  final BasicViewState state;
  final BasicGlyphPorts ports;
  final ValueChanged<String> onAction;

  /// 横屏由调用方按逻辑尺寸构造；竖屏用 PortraitStage 注入的 scope。
  final StageGeometry? geometry;
  final HudStage? stage;

  /// Qt 的 Tab Mode（NativeHud.cpp:500-514）：true=曲目表，false=标题/ID 模式。
  /// 默认 false 与 Qt NativeHud.h:148 一致。
  final bool trackListMode;

  @override
  Widget build(BuildContext context) {
    final bool portrait = this.geometry == null;
    final StageGeometry geometry = this.geometry ?? StageGeometryScope.of(context);
    final HudStage stage = this.stage ?? HudStageScope.of(context);
    final BasicHudFrame frame = BasicHudFrame.build(
      state: state,
      ports: ports,
      width: stage.width,
      height: stage.height,
      portrait: portrait,
      trackListMode: trackListMode,
    );
    final HudFrameEnvelope envelope = HudFrameEnvelope.decode(<String, Object?>{
      'generation': frame.generation,
      'frame': <String, Object?>{},
      'commands': frame.commands,
      'hits': <Object?>[for (final HudHit hit in frame.hits) hit.toJson()],
      'state': <String, Object?>{},
    });
    final Widget? scene = portrait ? null : _scene(state);
    return Stack(
      children: <Widget>[
        if (scene != null) scene,
        Positioned.fill(
          child: CustomPaint(
            painter: HudStagePainter(
              envelope: envelope,
              ports: HudPainterPorts(
                text: ports.draw,
                path: ports.pathFor,
                image: ports.imageFor,
              ),
              stage: stage,
            ),
          ),
        ),
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapUp: (TapUpDetails details) => _dispatch(
              _dispatchGeometry(portrait, geometry, stage),
              frame,
              details.localPosition,
            ),
          ),
        ),
      ],
    );
  }

  Widget? _scene(BasicViewState state) {
    if (state.phase == BasicPhase.lyrics) {
      return null;
    }
    final String songId = state.song?.id ?? '';
    final String albumId = state.album?.id ?? state.song?.albumId ?? '';
    /// Qt 的 3D 场景整窗铺底（Overlay.qml 的 Hud 叠在 Scene3D 之上），
    /// 主场景固定是 cassette（NativeScene.cpp:29 / RhiScene.cpp:703）；
    /// 资料库总览用空 id 表示，不伪造曲目。非 Android 由 C 的组件给出可见说明。
    // 用 Positioned.fill 铺满 HUD 的 Stack：横屏窗口不等于 1080 高时，
    // stage 单位（stage.width）与逻辑像素不同，不能用 stage 尺寸当 rect。
    //
    // 层序即 Qt 的 Overlay.qml 语义：普通 AndroidView 走纹理层合成
    // （TLHC；旧设备回退 VirtualDisplay，也是纹理），所以 Flutter 的
    // CustomPaint 作为上方 sibling 能叠在 3D 上；禁止改成
    // initExpensiveAndroidView/initHybridAndroidView——那是原生 View 压在
    // 整个 Flutter 视图之上，会丢掉 HUD 叠层。场景层也不得包进
    // Opacity/ShaderMask/ClipRRect+layer 等离屏合成祖先，否则纹理层错位。
    return Positioned.fill(
      child: ScenePreview(
        songId: songId,
        albumId: albumId,
        model: basicSceneCassetteModel,
      ),
    );
  }

  /// 命中坐标系必须与手势 localPosition 的空间一致：
  /// * 横屏：手势在逻辑窗口像素里，geometry 的 toStage(除以 stageScale) 正确；
  /// * 竖屏：手势在 PortraitStage 的缩放子树内，坐标已经是 1080 舞台单位，
  ///   再除一次 stageScale 会把点击推偏（411dp 屏上偏 2.6 倍）。
  ///   因此竖屏用单位缩放的舞台几何，originY=0（safe.top 已由 Transform 的
  ///   Padding 处理，手势坐标不含它）。
  static StageGeometry _dispatchGeometry(
    bool portrait,
    StageGeometry geometry,
    HudStage stage,
  ) {
    if (!portrait) {
      return geometry;
    }
    return StageGeometry.withScale(
      stageScale: 1.0,
      logicalWidth: stage.width,
      logicalHeight: stage.height,
    );
  }

  void _dispatch(StageGeometry geometry, BasicHudFrame frame, Offset local) {
    final HitLayer layer = HitLayer(
      geometry: geometry,
      android: defaultTargetPlatform == TargetPlatform.android,
    );
    final HudHit? hit = layer.hitAt(frame.hits, local);
    if (hit == null) {
      return;
    }
    final bool seek = hit.action.startsWith('player:seek-fraction:');
    final bool volume = hit.action.startsWith('player:volume-fraction:');
    if (seek || volume) {
      final Offset stagePoint = geometry.toStage(local);
      final String? action = HitLayer.playerFractionAction(
        control: seek ? 'seek' : 'volume',
        x: stagePoint.dx - hit.x,
        width: hit.width,
      );
      if (action != null) {
        onAction(action);
        return;
      }
    }
    onAction(hit.action);
  }
}

/// Qt 的封面走 scene-draw 通道（songDetailCoverChannel）；本版没有图片端口，
/// 返回 null 让 song_detail 走自己的缺图分支，不用静态图冒充。
class _NoImages implements detail.SongDetailImagePort {
  const _NoImages();

  @override
  detail.SongDetailImage? image(String key) => null;
}

class _HudSink implements HudSurfaceSink {
  final List<List<Object?>> commands = <List<Object?>>[];
  final List<HudHit> hits = <HudHit>[];

  @override
  void op(List<Object?> command) => commands.add(command);

  @override
  void hit(HudHit hit) => hits.add(hit);

  /// 把页面/播放条产出的命令与命中并入本帧；命中地图走协议解码。
  ///
  /// song_detail 的 [SongDetailDrawing.commands] 静态类型是 List<Object?>
  /// （song_detail.dart:289），播放条/歌词面板是 List<List<Object?>>；两者的
  /// 元素运行时都是单条命令 List<Object?>，这里统一按元素 cast 后追加。
  void addDrawing(List<Object?> drawn, List<Map<String, Object?>> rawHits) {
    commands.addAll(drawn.cast<List<Object?>>());
    hits.addAll(decodeHudHits(rawHits).hits);
  }

  /// 竖屏重排：同一套 1080 设计的命令整体下移，命中同步平移，
  /// 绘制与命中仍是同一份坐标（不各自推导）。
  void shifted(double dx, double dy, void Function(_HudSink sink) draw) {
    final _HudSink inner = _HudSink();
    draw(inner);
    if (inner.commands.isEmpty) {
      return;
    }
    op(<Object?>['save']);
    if (dx != 0 || dy != 0) {
      op(<Object?>['translate', dx, dy]);
    }
    commands.addAll(inner.commands);
    op(<Object?>['restore']);
    for (final HudHit hit in inner.hits) {
      hits.add(HudHit(
        x: hit.x + dx,
        y: hit.y + dy,
        width: hit.width,
        height: hit.height,
        action: hit.action,
        label: hit.label,
        fixed: hit.fixed,
      ));
    }
  }
}
