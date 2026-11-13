import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../hud/input/hit_layer.dart';
import '../hud/modals/lyrics_panel.dart' as lyrics;
import '../hud/pages/archive_page.dart';
import '../hud/pages/chrome.dart';
import '../hud/pages/collection_detail.dart' as collection;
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

/// 竖屏重排时，曲目列从 1080 设计高度之后开始（stage unit）。
const double basicPortraitListOffset = 1080.0;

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
  if (state.directory != null) {
    // Qt/src/MusicLibrary.cpp:212-214 `directory ? directory->orderedSongs() : …`：
    // 目录打开时列表只有目录曲目（不再有专辑行），行号就是目录位置。
    return <BasicListItem>[
      for (var index = 0; index < state.songs.length; index++)
        BasicListItem(
          title: state.songs[index].title.isEmpty ? sirenUnknownTitle : state.songs[index].title,
          kind: 'song',
          index: index,
        ),
    ];
  }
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

/// 当前高亮条目（Qt MusicLibrary::libraryIndex()，Qt/src/MusicLibrary.cpp:196-212）。
///
/// 目录内用 directory.index —— Qt MusicDirectory::index 是位置真值，selectDirectory
/// 先写它再 choose（Qt/src/MusicDirectory.cpp:302-319）。
///
/// 资料库/专辑页按**身份**在 items 里找自己的行：先用当前曲目 id 匹配 kind == 'song'
/// 行的源曲目，再用当前专辑 id 匹配 kind == 'album' 行的源专辑。items 同时含专辑与曲目时
/// 行序与 state.songs 的下标并不相同（专辑行占前段），所以不能拿 state.songs 的下标当行号，
/// 也没有固定偏移可加；标题可能重复，不能按标题匹配。
int basicSelectedItemIndex(BasicViewState state, List<BasicListItem> items) {
  if (items.isEmpty) {
    return 0;
  }
  final BasicDirectory? directory = state.directory;
  if (directory != null) {
    final int index = directory.index;
    return index < 0 || index >= items.length ? 0 : index;
  }
  final String songId = state.song?.id ?? '';
  if (songId.isNotEmpty) {
    for (var position = 0; position < items.length; position++) {
      final BasicListItem item = items[position];
      if (item.kind != 'song' || item.index < 0 || item.index >= state.songs.length) {
        continue;
      }
      if (state.songs[item.index].id == songId) {
        return position;
      }
    }
  }
  final String albumId = state.album?.id ?? '';
  if (albumId.isNotEmpty) {
    for (var position = 0; position < items.length; position++) {
      final BasicListItem item = items[position];
      if (item.kind != 'album' || item.index < 0 || item.index >= state.albums.length) {
        continue;
      }
      if (state.albums[item.index].id == albumId) {
        return position;
      }
    }
  }
  return 0;
}

/// 资料库标题（Qt MusicLibrary::libraryName()，Qt/src/MusicLibrary.cpp:189-194）：
/// 目录打开时是目录标题（'全部歌曲'），否则是 provider 名。
String basicLibraryTitle(BasicViewState state) {
  final String title = state.directory?.title ?? '';
  return title.isEmpty ? basicLibraryName : title;
}

/// 目录资料卡的 HUD 视图（Qt NativeHudDetail.cpp:340-511 `container()` 的收窄投影）。
///
/// 返回 null = 当前不是目录资料卡（没开目录，或已回到目录列表）；绘制与测试共用
/// 这一份映射，禁止各自推导。Qt 读取的字段全部来自真实的 [BasicViewState.directory]：
/// title/description/trackCount/ids/songs/index 原样搬运，不补造账号/订阅/日期。
collection.CollectionDetailState? basicCollectionDetailState(BasicViewState state) {
  final BasicDirectory? directory = state.directory;
  if (!state.directoryInfo || directory == null) {
    return null;
  }
  if (state.phase == BasicPhase.lyrics) {
    // Qt NativeHud.cpp:272-312：歌词态由歌词面板接管详情区；
    // 关闭歌词后回详情（这里回资料卡），不能反过来把歌词页顶掉。
    return null;
  }
  final SirenSong? playing = state.playingSong;
  return collection.CollectionDetailState(
    kind: directory.kind.isEmpty ? 'playlist' : directory.kind,
    provider: sirenProvider,
    providerName: basicLibraryName,
    title: directory.title.isEmpty ? sirenUnknownTitle : directory.title,
    artist: directory.artist,
    id: directory.id,
    // Qt :390-392 清空 coverKey 后 loadCover(directory->item)：本版没有图片管线，
    // 只带真实封面身份（URL），由页面缺图分支显示，不拿静态图冒充。
    coverKey: directory.cover,
    virtual: directory.virtual,
    special: false,
    local: false,
    localCollection: false,
    itemTrackCount: directory.trackCount,
    directoryIdCount: directory.ids.length,
    songs: <collection.CollectionDetailTrack>[
      for (final SirenSong song in directory.songs)
        collection.CollectionDetailTrack(
          id: song.id,
          provider: sirenProvider,
          title: song.title.isEmpty ? sirenUnknownTitle : song.title,
          artist: song.artist,
          durationMs: song.durationMs,
        ),
    ],
    // Qt :362-363：directory 的 sortField 就是 directory.sortField（默认 'none'），
    // order 恒等序；页面按 trackOrder==null 处理。
    sortField: 'none',
    directory: true,
    directoryIndex: directory.index,
    currentIdentity: playing == null ? null : '$sirenProvider:${playing.id}',
    date: '',
    description: directory.description,
    dark: state.dark,
    trackOffset: 0,
    directoryLoading: state.loading,
    detailLoading: state.loading,
  );
}

/// collection_detail 只需要 Glyphs 的 width/wrap 两个入口；BasicGlyphPorts 已实现
/// 同形状的方法（basic_hud_resources.dart:281/:298），但它没有声明该接口
/// （那个文件不在本 lane 的写域），所以这里做一层零逻辑适配。
class _CollectionGlyphs implements collection.CollectionDetailGlyphsPort {
  const _CollectionGlyphs(this._ports);

  final BasicGlyphPorts _ports;

  @override
  double width(String value, double size, String weight, [double tracking = 0]) =>
      _ports.width(value, size, weight, tracking);

  @override
  List<String> wrap(String value, double limit, double size, String weight) =>
      _ports.wrap(value, limit, size, weight);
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
  }) {
    final _HudSink sink = _HudSink();
    final bool dark = state.dark;
    HudChrome(sink, ports, dark: dark).chromeView(
      width: width,
      archiveMode: state.phase == BasicPhase.library && !portrait,
      // Qt 只在「歌词态且当前播放项非空」时抑制 archive 掩膜
      // （Qt/src/NativeHud.cpp:272-274：mode == archive && !(lyricsMode && !player.current.isEmpty())；
      // chrome.dart:230 的 guard 就是这条否定）。资料库/目录页从来不是歌词态，
      // 所以这里必须放行掩膜：Qt 用 300 舞台单位的渐变把 3D 区收到右缘
      // （NativeHud.cpp:313-327，色 [0.055,0.075,0.08]），原先传 true 直接删掉了这条渐变。
      suppressMask: false,
      libraryName: basicLibraryTitle(state),
      isLocal: false,
      isSiren: true,
      uid: '',
      provider: sirenProvider,
      archiveMaskStrength: HudChrome.defaultArchiveMaskStrength,
      updaterAvailable: false,
    );

    final collection.CollectionDetailState? directoryDetail =
        basicCollectionDetailState(state);
    final bool songPage = state.song != null &&
        (state.phase == BasicPhase.detail || state.phase == BasicPhase.lyrics);
    if (directoryDetail != null) {
      // Qt NativeHudDetail.cpp:45-55：detail 模式的 item.kind != 'song' 时走 container()
      // （集合资料卡），不是单曲详情。目录资料卡就是这条分支的真实来源。
      final collection.CollectionDetailDrawing drawing =
          collection.renderCollectionDetail(
        width: width,
        state: directoryDetail,
        glyphs: _CollectionGlyphs(ports),
      );
      sink.addDrawing(_commandRows(drawing.commands), drawing.hits);
    } else if (songPage) {
      final detail.SongDetailDrawing drawing = detail.renderSongDetail(
        _detailState(state),
        width,
        glyphs: ports,
        images: const _NoImages(),
      );
      sink.addDrawing(_commandRows(drawing.commands), drawing.hits);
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
      _paintLibrary(sink, ports, state, width, portrait: portrait);
    }

    final player.PlayerBarDrawing bar = player.renderPlayerBar(
      _playerState(state),
      player.PlayerBarRect(0, height - player.playerBarRowHeight, width, player.playerBarRowHeight),
      dark,
      ports,
    );
    sink.addDrawing(bar.commands, bar.hits);

    _generation += 1;
    return BasicHudFrame(generation: _generation, commands: sink.commands, hits: sink.hits);
  }

  static void _paintLibrary(
    _HudSink sink,
    BasicGlyphPorts ports,
    BasicViewState state,
    double width, {
    required bool portrait,
  }) {
    final List<BasicListItem> items = basicLibraryItems(state);
    final int rawSelected = basicSelectedItemIndex(state, items);
    final int selected = items.isEmpty ? 0 : rawSelected.clamp(0, items.length - 1).toInt();
    final String currentId = items.isEmpty ? '' : _currentId(state, items[selected]);
    final String currentTitle = items.isEmpty ? '' : items[selected].title;
    final String currentArtist =
        items.isEmpty ? '' : _currentArtist(state, items[selected]);

    if (state.phase == BasicPhase.detail && state.album != null) {
      hudControl(sink, ports, '← 返回曲库', 59, 211, 280, 'back', dark: state.dark);
    }

    HudArchivePage(sink, ports, dark: state.dark).archive(
      width: width,
      s: HudArchiveState(
        libraryName: basicLibraryTitle(state),
        libraryIndex: selected,
        libraryTotal: items.length,
        selectedLane: 3,
        laneCount: 5,
        sourceOrderIndex: 2,
        provider: sirenProvider,
        isLocal: false,
        isSiren: true,
        directory: state.directory != null,
        directoryKind: state.directory?.kind,
        uid: '',
        restoringAccount: false,
        sourceLoading: state.loading,
        trackListMode: true,
        current: ArchiveItem(
          id: currentId,
          title: currentTitle.isEmpty ? sirenUnknownTitle : currentTitle,
          artist: currentArtist,
          kind: 'song',
        ),
        libraryItemsEmpty: items.isEmpty,
        libraryItemsLength: items.length,
        selectedPhysicalRow: selected,
        sourceMessage: state.status,
      ),
      drawTrackList: (double _, HudArchiveState __) {},
      drawEmpty: (double _, HudArchiveState __) {},
      supportsTrackList: (HudArchiveState _) => false,
    );

    if (items.isEmpty) {
      hudText(
        sink,
        state.error.isNotEmpty
            ? state.error
            : (state.status.isEmpty ? '塞壬唱片曲库为空' : state.status),
        59,
        500,
        20,
        dark: state.dark,
      );
      if (state.error.isNotEmpty || !state.loading) {
        hudControl(sink, ports, '重试', 59, 540, 200, 'retry', dark: state.dark);
      }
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

    if (portrait) {
      sink.shifted(0, basicPortraitListOffset, drawList);
    } else {
      drawList(sink);
    }

    if (state.error.isNotEmpty) {
      hudText(sink, state.error, 59, portrait ? 1120 : 40, 16, dark: state.dark);
    }
  }

  /// 选中行的歌手（Qt NativeHud.cpp:439-442 的 item.artist）：跟随高亮行自己的源，
  /// 不再借用 state.song/state.album（混排时两者可能指向别的条目）。
  static String _currentArtist(BasicViewState state, BasicListItem item) {
    if (item.kind == 'album' && item.index >= 0 && item.index < state.albums.length) {
      return state.albums[item.index].artist;
    }
    if (item.kind == 'song' && item.index >= 0 && item.index < state.songs.length) {
      return state.songs[item.index].artist;
    }
    return '';
  }

  static String _currentId(BasicViewState state, BasicListItem item) {
    if (item.kind == 'album' && item.index < state.albums.length) {
      return state.albums[item.index].id;
    }
    if (item.index < state.songs.length) {
      return state.songs[item.index].id;
    }
    return '';
  }

  static detail.SongDetailState _detailState(BasicViewState state) {
    final SirenSong? song = state.song;
    final SirenSong? playing = state.playingSong;
    // 歌词态跟随播放曲（Qt NativeHudController.cpp:310-319 进歌词前先
    // music.followPlayback(player.current)）：song_detail.dart:687 只有在
    // item.identity == player.currentIdentity 时才委托歌词面板，而 currentIdentity
    // 已按播放曲判；因此这里必须让歌词态的 item 也取播放曲，否则选中≠播放时
    // 点“词”会静默退回详情卡。非歌词态的详情页 item 仍是选中项。
    final SirenSong? detailSong = state.phase == BasicPhase.lyrics ? (playing ?? song) : song;
    return detail.SongDetailState(
      provider: sirenProvider,
      officialPlayback: false,
      item: detailSong == null
          ? null
          : detail.SongDetailItem(
              id: detailSong.id,
              kind: 'song',
              title: detailSong.title.isEmpty ? sirenUnknownTitle : detailSong.title,
              artist: detailSong.artist,
              artists: detailSong.artist.isEmpty
                  ? const <String>[]
                  : <String>[detailSong.artist],
              album: detailSong.album,
              durationMs: detailSong.durationMs,
              provider: sirenProvider,
            ),
      dark: state.dark,
      lyricsMode: state.phase == BasicPhase.lyrics,
      isSiren: true,
      providerName: basicLibraryName,
      uid: '',
      detailLoading: state.loading,
      player: detail.SongDetailPlayerState(
        // 详情展示选中项，但“是否正在播放这一首”必须按真正的播放曲目判。
        currentIdentity: playing == null ? null : 'siren:${playing.id}',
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
    // 歌词跟随播放，不跟随选中（Qt LyricsController 绑定 MusicPlayer::current）。
    final SirenSong? song = state.playingSong;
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
    // 播放条展示正在播放的曲目；选中项只在尚未播放时作为回退。
    final SirenSong? song = state.playingSong;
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

/// 3D 场景身份（当前曲目 + 专辑）：ScenePreview 的平台视图 key。
///
/// 身份相等 => 同一个 key => 平台视图继续复用；身份变化 => 新 key => AndroidView
/// 以新的 creationParams 重建一次。空身份也保持稳定（不因空串抖动重建）。
ValueKey<String> basicSceneIdentityKey({
  required String songId,
  required String albumId,
}) =>
    ValueKey<String>('basic-scene:$songId|$albumId');

/// HUD 手势门的局部触摸矩形（每个命中一条，保持 wire 顺序）。
///
/// 只覆盖 frame.hits 的 effectiveRect（HitLayer：Android 外扩 16 舞台单位），
/// 不覆盖整面：3D 区里没有 HUD 命中的位置必须原样落到下层平台视图，
/// 否则 arena 里有成员时平台视图会主动 reject（rendering/platform_view.dart:646
/// rejectGesture；widgets/platform_view.dart:119-129 的文档描述同一机制）。
/// 横屏 Stack 是逻辑像素，舞台矩形经 geometry.rectToLogical 换算一次；
/// 竖屏 Stack 已在 PortraitStage 的 Transform.scale 内（stage 单位），不再二次缩放。
///
/// 注意两处与 HitLayer 判定的已知差异（都可保留）：
///  - RenderBox 命中是半开区间，HitLayer 是闭区间（hit_layer.dart:190-194），
///    右/下边缘 1 个逻辑像素会穿透到平台视图；
///  - 非 Android（pad=0）时零宽/高命中没有可点面积，这里直接跳过，不生成空 gate。
List<Rect> basicHudGestureRects({
  required List<HudHit> hits,
  required StageGeometry geometry,
  required bool portrait,
  required bool android,
}) {
  final HitLayer layer = HitLayer(geometry: geometry, android: android);
  final List<Rect> rects = <Rect>[];
  for (final HudHit hit in hits) {
    final Rect stage = layer.effectiveRect(hit);
    final Rect rect = portrait ? stage : geometry.rectToLogical(stage);
    if (rect.isEmpty) {
      continue;
    }
    rects.add(rect);
  }
  return rects;
}

/// 3D 场景在 stage 坐标里的占位矩形（绘制与命中共用同一套 stage 约定）：
///  - 横屏：左侧 0..navigationLeft(width)、高 984（Qt 舞台里 3D 容器占满播放条以上）；
///  - 竖屏：顶部 1080 设计高度（曲目列从 [basicPortraitListOffset] 开始，
///    所以这块区域本来就是空的，正好给 3D 场景）。
///
/// 只有尺寸退化（<320）时不挂载；是否选中曲目、是否已联网都不参与判断。
Rect? basicSceneStageRect({
  required bool portrait,
  required double width,
  required double height,
}) {
  final Rect rect = portrait
      ? Rect.fromLTWH(
          0,
          0,
          width,
          height < basicPortraitListOffset ? height : basicPortraitListOffset,
        )
      : Rect.fromLTWH(0, 0, basicNavigationLeft(width), 984);
  if (rect.width < 320 || rect.height < 320) {
    return null;
  }
  return rect;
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
  });

  final BasicViewState state;
  final BasicGlyphPorts ports;
  final ValueChanged<String> onAction;

  /// 横屏由调用方按逻辑尺寸构造；竖屏用 PortraitStage 注入的 scope。
  final StageGeometry? geometry;
  final HudStage? stage;

  @override
  Widget build(BuildContext context) {
    final StageGeometry geometry = this.geometry ?? StageGeometryScope.of(context);
    final HudStage stage = this.stage ?? HudStageScope.of(context);
    final BasicHudFrame frame = BasicHudFrame.build(
      state: state,
      ports: ports,
      width: stage.width,
      height: stage.height,
      portrait: this.geometry == null,
    );
    final HudFrameEnvelope envelope = HudFrameEnvelope.decode(<String, Object?>{
      'generation': frame.generation,
      'frame': <String, Object?>{},
      'commands': frame.commands,
      'hits': <Object?>[for (final HudHit hit in frame.hits) hit.toJson()],
      'state': <String, Object?>{},
    });
    final bool portrait = this.geometry == null;
    final Rect? sceneRect = basicSceneStageRect(
      portrait: portrait,
      width: stage.width,
      height: stage.height,
    );
    final Widget? scene = sceneRect == null ? null : _scene(state, geometry, sceneRect, portrait: portrait);
    return Stack(
      children: <Widget>[
        if (scene != null) scene,
        Positioned.fill(
          // 绘制层绝不参与命中：HudStagePainter 没有 override hitTest，RenderCustomPaint
          // 默认 hitTestSelf=true，会让 Stack 在这里停下、下层平台视图连 down 都收不到
          // （rendering/custom_paint.dart:568-570；scene_preview.dart:433 同款
          // IgnorePointer 写法）。命中只由下面的 frame.hits 手势门认领。
          child: IgnorePointer(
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
        ),
        // 手势门只铺在 HUD 命中矩形上，不再整面覆盖平台视图。
        // 顺序 = wire 顺序：Stack 后声明的在上层，命中测试反向遍历，
        // 于是「最后一条命中胜出」与 HitLayer.hitAt 的 sweep 语义保持一致。
        for (final Rect gate in basicHudGestureRects(
          hits: frame.hits,
          geometry: geometry,
          portrait: portrait,
          android: defaultTargetPlatform == TargetPlatform.android,
        ))
          Positioned.fromRect(
            rect: gate,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // localPosition 相对**本手势门**（RenderBox 原点 = gate 左上角），不是 Stack
              // 坐标；先加回 gate 原点。横屏 Stack 是逻辑像素原样传入；竖屏 Stack 是 stage
              // 单位、而 HitLayer 的入口约定是窗口逻辑坐标（唯一换算收在 geometry.toStage
              // 里），所以竖屏先 toLogical。
              onTapUp: (TapUpDetails details) {
                final Offset local = Offset(gate.left, gate.top) + details.localPosition;
                _dispatch(geometry, frame, portrait ? geometry.toLogical(local) : local);
              },
            ),
          ),
      ],
    );
  }

  /// Qt 左侧是 3D 容器区；这里如实挂载真实的 ScenePreview（本地 GLB），
  /// 非 Android 平台由它自己给出可见说明。挂载不以网络、选中 id 或歌词页为前提：
  /// 92 在这里用 songId/albumId 空值 return null，首页（刚启动的空曲库）永远没有 3D。
  Widget _scene(
    BasicViewState state,
    StageGeometry geometry,
    Rect stageRect, {
    required bool portrait,
  }) {
    // 竖屏的 Stack 已在 stage 单位内（PortraitStage 的 Transform.scale）；
    // 横屏的 Stack 是逻辑像素：同一条 stage 矩形只换算一次，绝不双 scale。
    final Rect rect = portrait ? stageRect : geometry.rectToLogical(stageRect);
    // 3D 场景跟随正在播放的曲目（Qt 场景绑定 MusicPlayer::current），不是选中项：
    // 播放中重新选歌会改变详情页，但模型必须还是正在响的那一首。
    final SirenSong? sceneSong = state.playingSong;
    final String sceneAlbumId = sceneSong != null && sceneSong.albumId.isNotEmpty
        ? sceneSong.albumId
        : (state.album?.id ?? '');
    return Positioned.fromRect(
      rect: rect,
      child: ScenePreview(
        // Qt 场景属于「当前曲目」：换曲后必须让平台视图重新拿到创建参数。
        // Flutter 的 AndroidView creationParams 只在 _createNewAndroidView 时下发
        // （flutter/packages/flutter/lib/src/widgets/platform_view.dart:759-776、:791+），
        // 元素类型不变就永远复用旧参数；而 BasicSceneView 只在字段初始化时读 model/yaw/theme
        // （BasicSceneView.kt:61-67）。所以这里给 ScenePreview 绑定当前身份 key：
        // 同一身份稳定复用，换曲目/换专辑时重建。97 的 setScene 通道负责不重建的增量传输，
        // 与本 key 互补，二者都不改 ScenePreview 的内部实现。
        key: basicSceneIdentityKey(
          songId: sceneSong?.id ?? '',
          albumId: sceneAlbumId,
        ),
        songId: sceneSong?.id ?? '',
        albumId: sceneAlbumId,
        model: basicSceneDefaultModel,
      ),
    );
  }

  void _dispatch(StageGeometry geometry, BasicHudFrame frame, Offset logical) {
    final HitLayer layer = HitLayer(
      geometry: geometry,
      android: defaultTargetPlatform == TargetPlatform.android,
    );
    final HudHit? hit = layer.hitAt(frame.hits, logical);
    if (hit == null) {
      return;
    }
    final bool seek = hit.action.startsWith('player:seek-fraction:');
    final bool volume = hit.action.startsWith('player:volume-fraction:');
    if (seek || volume) {
      final Offset stagePoint = geometry.toStage(logical);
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

/// song_detail 的累加器按 Qt op 顺序把每条命令（本身是 List<Object?>）
/// 追加进 List<Object?>，静态类型比 [_HudSink] 的命令表宽一层。
/// 这里按原序逐条还原成命令表：不改顺序、不去重、不丢项；
/// 元素不是命令数组说明上游破坏契约，抛错而不是静默跳过。
List<List<Object?>> _commandRows(List<Object?> commands) {
  final List<List<Object?>> rows = <List<Object?>>[];
  for (var index = 0; index < commands.length; index++) {
    final Object? command = commands[index];
    if (command is List<Object?>) {
      rows.add(command);
    } else {
      throw StateError('song_detail command #$index is not a command array: $command');
    }
  }
  return rows;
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
  void addDrawing(List<List<Object?>> drawn, List<Map<String, Object?>> rawHits) {
    commands.addAll(drawn);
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
