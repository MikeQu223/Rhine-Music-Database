import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
// HudPointerGate 要重写 RenderBox.hitTest / handleEvent：这几类只在
// package:flutter/rendering.dart 里公开（material 的 show 清单没有带上）。
import 'package:flutter/rendering.dart' show BoxHitTestEntry, BoxHitTestResult, HitTestEntry, RenderBox;

import '../hud/input/hit_layer.dart';
import '../hud/modals/lyrics_panel.dart' as lyrics;
import '../hud/pages/archive_page.dart';
import '../hud/pages/chrome.dart';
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

/// 侧栏起点：Qt/src/NativeHud.cpp:342-344 `navigationLeft(width) = width - 789`
/// （:408 是 archive() 里的调用点，不是定义）。
double basicNavigationLeft(double width) => width - 789;

/// 场景矩形的下限（舞台单位）。尺寸不足时宁可不画场景：1920x1080 的取景
/// 被压进一条窄缝只会变形，Qt 侧也没有这种窄条场景。
const double basicSceneMinExtent = 320.0;

/// 3D 场景占的矩形；null = 这份舞台尺寸下不挂场景。
///
/// 矩形取「整块舞台」——横屏 (0,0,stageWidth,1080)，竖屏 (0,0,1080,stageHeight)，
/// 而不是 Qt 播放条上沿 984 的内容区。三个理由：
/// 1. Qt 的场景就是窗口背景，HUD 是画在它上面的一层透明线稿：场景底色/雾色是
///    整帧清屏色（Qt/src/NativeSceneFrame.cpp:110-113）；NativeHud.cpp:309-310 的
///    playerBar(0, 984, width) 是 HUD 绘制，:324-325 的 clip(0, 0, width, 984) 只属于
///    archiveMask，都不是场景裁剪；
/// 2. chrome/archive/song_detail/player_bar 里没有任何整屏填充（只有线、规则、小
///    色块），所以场景铺满整窗不会盖住 HUD 文字；反过来裁到 984 会在播放条下方
///    露出 Scaffold 的黑底（lib/basic/basic_app.dart:195），非 Qt 观感；
/// 3. web/basic_preview/renderer.js:128-143 的取景公式直接读 canvas 尺寸
///    （aspect / portrait / compact / viewSpan），canvas 必须等于整窗，否则模型被
///    按裁过的比例二次取景（1131x984 的容器会把模型缩到整窗取景的约 0.65 倍）。
///
/// 坐标系与 Stack 的布局空间严格一致，且只换算一次：
/// - 竖屏：场景挂在 PortraitStage 的 Transform.scale 子树内部
///   （lib/ui/layout/portrait_stage.dart:117-119），Stack 已按舞台单位布局，
///   因此返回舞台单位，缩放由那一层 Transform 唯一完成（这里再乘/除就是第二次）；
/// - 横屏：BasicHudSurface 没有 widget 级变换——HudStagePainter 只 scale 自己的
///   canvas（lib/hud/render/hud_painter.dart:233-237）——Stack 按窗口逻辑像素布局，
///   所以用 [StageGeometry.rectToLogical]（lib/hud/input/hit_layer.dart:144-149）
///   显式换算唯一一次；横屏 originY 恒为 0，该换算即纯乘 stageScale。
Rect? basicSceneRect({
  required bool portrait,
  required StageGeometry geometry,
  required HudStage stage,
}) {
  final Rect stageRect = Rect.fromLTWH(0, 0, stage.width, stage.height);
  if (!stageRect.width.isFinite || !stageRect.height.isFinite) {
    return null;
  }
  if (stageRect.width < basicSceneMinExtent || stageRect.height < basicSceneMinExtent) {
    return null;
  }
  return portrait ? stageRect : geometry.rectToLogical(stageRect);
}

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
  final int found = state.songs.indexWhere((SirenSong song) => song.id == songId);
  if (found < 0 || found >= items.length) {
    return 0;
  }
  return found;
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
      suppressMask: true,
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
    final String currentArtist = state.song?.artist ?? state.album?.artist ?? '';

    if (state.phase == BasicPhase.detail && state.album != null) {
      hudControl(sink, ports, '← 返回曲库', 59, 211, 280, 'back', dark: state.dark);
    }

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
        directory: false,
        directoryKind: null,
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
  });

  final BasicViewState state;
  final BasicGlyphPorts ports;
  final ValueChanged<String> onAction;

  /// 横屏由调用方按逻辑尺寸构造；竖屏用 PortraitStage 注入的 scope。
  final StageGeometry? geometry;
  final HudStage? stage;

  @override
  Widget build(BuildContext context) {
    final bool portrait = this.geometry == null;
    final StageGeometry geometry = this.geometry ?? StageGeometryScope.of(context);
    final HudStage stage = this.stage ?? HudStageScope.of(context);
    // 指针空间：横屏的 local 是窗口逻辑像素；竖屏的 local 已经在 PortraitStage 的
    // Transform.scale 里，是舞台单位（lib/ui/layout/portrait_stage.dart:117-119）。
    // HitLayer.hitAt 的入参约定是逻辑像素、自己再除以 stageScale
    // （lib/hud/input/hit_layer.dart:224-233 的 geometry.toStage），所以竖屏必须
    // 喂一个恒等几何体，否则同一份 stageScale 会被除两次（曾把 seek/volume 的
    // 相对位置按 stageScale² 缩小）。
    // withScale 对非正/非有限尺寸抛 ArgumentError（lib/hud/input/hit_layer.dart:98-108）。
    // stage 由 PortraitStage 注入，正常布局必然合法；但一次 0/NaN 布局不该让整帧
    // build 抛异常——夹到 1 保命，恒等几何体的语义不变（此时 basicSceneRect 的
    // 有限性判断已经把场景隐藏，只剩 HUD 命中）。
    final double pointerWidth =
        stage.width.isFinite && stage.width > 0 ? stage.width : 1.0;
    final double pointerHeight =
        stage.height.isFinite && stage.height > 0 ? stage.height : 1.0;
    final StageGeometry pointerSpace = portrait
        ? StageGeometry.withScale(
            stageScale: 1,
            logicalWidth: pointerWidth,
            logicalHeight: pointerHeight,
          )
        : geometry;
    final HitLayer hitLayer = HitLayer(
      geometry: pointerSpace,
      android: defaultTargetPlatform == TargetPlatform.android,
    );
    final BasicHudFrame frame = BasicHudFrame.build(
      state: state,
      ports: ports,
      width: stage.width,
      height: stage.height,
      portrait: portrait,
    );
    final HudFrameEnvelope envelope = HudFrameEnvelope.decode(<String, Object?>{
      'generation': frame.generation,
      'frame': <String, Object?>{},
      'commands': frame.commands,
      'hits': <Object?>[for (final HudHit hit in frame.hits) hit.toJson()],
      'state': <String, Object?>{},
    });
    final Widget? scene = _scene(state, geometry, stage, portrait: portrait);
    return Stack(
      children: <Widget>[
        if (scene != null) scene,
        // 绘制层不参与命中：RenderCustomPaint 在不覆写 hitTest 时 hitTestSelf 为
        // false，这里再套一层 IgnorePointer 明确表态——HUD 的指针只有一个入口
        // （下面的 HudPointerGate），绘制层永远不能挡住 PlatformView。
        Positioned.fill(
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
        Positioned.fill(
          child: HudPointerGate(
            resolve: (Offset local) => hitLayer.hitAt(frame.hits, local),
            onTapUp: (Offset local) => _dispatch(hitLayer, frame, local),
          ),
        ),
      ],
    );
  }

  /// Qt 左侧是 3D 容器区；这里属实挂载 scene_preview 的 ScenePreview
  /// （非 Android 平台由它自己给出可见说明，绝不拿静态图冒充 3D）。
  ///
  /// 首屏（还没选歌/没选专辑）同样挂：ScenePreview 的默认 model 就是
  /// Assets/models/archive-assembly.glb（lib/basic/scene_preview.dart:31-32），
  /// 场景是否存在不再取决于选择状态。
  ///
  /// 只有两种情况隐藏：
  /// 1. [basicSceneRect] 给出 null：矩形放不下（舞台单位 < 320），压成窄条只会变形；
  /// 2. 歌词态：内容区整块让给歌曲详情列与歌词面板（本文件 :163-171 的歌词面板从
  ///    width*0.56 起铺满右侧），场景只剩零散背景碎片可见，却仍会在空白处吞掉
  ///    指针（慢速拖动变成 WebView 的旋转）并让 WebView 持续出帧；阅读态不需要
  ///    旋转模型。
  Widget? _scene(
    BasicViewState state,
    StageGeometry geometry,
    HudStage stage, {
    required bool portrait,
  }) {
    if (state.phase == BasicPhase.lyrics) {
      return null;
    }
    final Rect? rect = basicSceneRect(portrait: portrait, geometry: geometry, stage: stage);
    if (rect == null) {
      return null;
    }
    return Positioned.fromRect(
      rect: rect,
      child: ScenePreview(
        songId: state.song?.id ?? '',
        albumId: state.album?.id ?? state.song?.albumId ?? '',
      ),
    );
  }

  /// HUD 命中的唯一出口：绘制、命中、命令三处共用 [BasicHudFrame] 这一份
  /// （顶部 chrome/详情/列表 + 底部播放条都在 BasicHudFrame.build 里单点产出，
  /// 见 :140-195：hits 与 commands 同一次构建、最后一起落盘），这里只消费、
  /// 不另推坐标。
  ///
  /// 只有「本帧命中表真的命中」的点才会被 [HudPointerGate] 送到这里；没命中的
  /// 点被放行给下层 PlatformView（旋转/选中部件）。
  void _dispatch(HitLayer layer, BasicHudFrame frame, Offset local) {
    final HudHit? hit = layer.hitAt(frame.hits, local);
    if (hit == null) {
      return;
    }
    final bool seek = hit.action.startsWith('player:seek-fraction:');
    final bool volume = hit.action.startsWith('player:volume-fraction:');
    if (seek || volume) {
      // 与 hitAt 同一个 geometry：横屏把逻辑像素换成舞台单位一次，竖屏是恒等。
      final Offset stagePoint = layer.geometry.toStage(local);
      final String? action = HitLayer.playerFractionAction(
        control: seek ? 'seek' : 'volume',
        x: stagePoint.dx - hit.x,
        width: hit.width,
      );
      if (action == null) {
        // 比例算不出来（播放条 width <= 0 等退化布局）时宁可什么都不派发：
        // 命中表里的 'player:seek-fraction:0' 只是「进度条区域」的占位标签，
        // 回落成它会伪造一次「跳到曲首」——用户听到的是跳开头，不是没响应。
        return;
      }
      onAction(action);
      return;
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

/// HUD 指针门控层（S2）。
///
/// 这一层是 HUD 唯一消费指针的地方，而且**只在“本帧命中表真的命中”时**才把
/// 自己登记进命中路径：没命中的点 `hitTest` 返回 false，指针继续落到同一 Stack
/// 里更下面的 PlatformView（web/basic_preview 的 WebView：旋转模型 / 选中部件），
/// 即“HUD 优先、空白处直通”。
///
/// 之前这里是一个无条件 `HitTestBehavior.translucent` 的 GestureDetector：它永远
/// 命中并吞掉整串 pointer，PlatformView 一次都收不到触摸——现场“点击无响应”的
/// 一半原因就在这里。
class HudPointerGate extends LeafRenderObjectWidget {
  const HudPointerGate({super.key, required this.resolve, required this.onTapUp});

  /// 本帧命中查询：入参是本层坐标（横屏=窗口逻辑像素，竖屏=舞台单位，见
  /// [BasicHudSurface.build] 的 pointerSpace），与 [onTapUp] 收到的点同源。
  final HudHit? Function(Offset local) resolve;

  /// 按下与抬起命中同一个 action 时，把抬起点交给上层分发；没命中
  /// （或按下点与抬起点的 action 不同）时不会被调用。
  final void Function(Offset local) onTapUp;

  @override
  _RenderHudPointerGate createRenderObject(BuildContext context) =>
      _RenderHudPointerGate(resolve: resolve, onTapUp: onTapUp);

  @override
  void updateRenderObject(BuildContext context, covariant _RenderHudPointerGate renderObject) {
    renderObject
      ..resolve = resolve
      ..onTapUp = onTapUp;
  }
}

/// 尺寸 = 被给予的空间（只用在 `Positioned.fill` 的紧约束里）；
/// 命中与否完全由 [resolve] 决定，绘制为零。
class _RenderHudPointerGate extends RenderBox {
  _RenderHudPointerGate({required this.resolve, required this.onTapUp});

  HudHit? Function(Offset local) resolve;
  void Function(Offset local) onTapUp;

  /// 按下时命中的 action；Qt 侧 3D 交互是 QML MouseArea（按下/抬起同一 item
  /// 才算 clicked），这里用同一把尺子，避免 A 拖到 B 松手触发 B。
  String? _pressedAction;

  @override
  void performLayout() {
    assert(
      constraints.hasBoundedWidth && constraints.hasBoundedHeight,
      'HudPointerGate must be laid out with bounded constraints (Positioned.fill)',
    );
    size = constraints.biggest;
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) {
      return false;
    }
    // 没有 HUD 命中 → 本层不参与命中，Stack 会继续问下面的场景层。
    if (resolve(position) == null) {
      return false;
    }
    result.add(BoxHitTestEntry(this, position));
    return true;
  }

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    // 只有「按下和抬起命中同一个 action」才分发（QML MouseArea 语义：
    // Qt/src/NativeHud.cpp 的 3D 交互全部由 MouseArea 承载，离开原 item 松手
    // 不算点击）。仅看抬起点的话，A 拖到 B 上松手会误触发 B。
    if (event is PointerDownEvent) {
      _pressedAction = resolve(event.localPosition)?.action;
      return;
    }
    if (event is PointerCancelEvent) {
      _pressedAction = null;
      return;
    }
    if (event is PointerUpEvent) {
      final String? pressed = _pressedAction;
      _pressedAction = null;
      if (pressed == null) return;
      if (resolve(event.localPosition)?.action != pressed) return;
      onTapUp(event.localPosition);
    }
  }
}
