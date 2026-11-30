import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';

import '../data/storage/preference_store.dart' show PreferencePort;
import '../domain/collection/local_collection_store.dart';
import '../domain/mv/mv_controller.dart';
import '../app/consent_gate.dart';
import '../app/orientation_state.dart';
import '../hud/input/hit_layer.dart';
import '../hud/input/key_router.dart'
    show
        EngineKeyOutcome,
        EngineKeyPorts,
        EngineKeyRouter,
        HudAction,
        HudKeyEvent,
        HudKeyOutcome,
        HudKeyPorts,
        HudKeyRouter,
        HudKeySnapshot,
        KeySymbol;
import '../hud/input/text_input_overlay.dart';
import '../hud/input/wheel_router.dart'
    show HudScrollOffsets, HudWheelConstants;
import '../hud/modals/disc_warning_modal.dart';
import '../hud/modals/playlist_form.dart'
    show
        PlaylistFormCommit,
        PlaylistFormKind,
        PlaylistFormLayer,
        PlaylistFormPort,
        PlaylistFormResult,
        PlaylistFormRow,
        PlaylistFormSpec,
        PlaylistFormView;
import '../hud/modals/settings_modal.dart'
    show
        PlatformCapabilities,
        SettingsOperatingSystem,
        SettingsPreferenceContext,
        SettingsPreferenceSnapshot;
import '../hud/modals/queue_modal.dart' show queueModalMaximumOffset;
import '../hud/player/player_bar.dart'
    show playerBarHeaderHeight, playerBarRowHeight;
import '../hud/portrait/portrait_playlist_picker.dart'
    show portraitPlaylistPickPrefix;
import '../hud/portrait/portrait_saved_overview.dart'
    show PortraitSavedOverviewRow;
import '../hud/portrait/portrait_pages_queue.dart' show portraitQueueModes;
import '../hud/portrait/portrait_pages_song.dart'
    show portraitSongHintComments, portraitSongHintLyrics;
import '../hud/portrait/portrait_pages_search_kinds.dart'
    show
        portraitSearchExpandActionPrefix,
        portraitSearchGroupActionPrefix,
        portraitSearchGroupBackAction,
        portraitSearchGroupKeys,
        portraitSearchKindActionOrder,
        portraitSearchKindKeys;
import '../hud/pages/viewer_hud.dart';
import '../hud/scale/hud_scale.dart';
import '../hud/protocol/hud_frame.dart';
import '../scene/viewer_state.dart';
import '../ui/layout/portrait_stage.dart';
import '../platform/media_session.dart';
import 'basic_art_cache.dart';
import 'basic_cover_images.dart';
import 'basic_cover_viewer.dart';
import '../hud/portrait/portrait_discover_page.dart';
import 'basic_discover_mapper.dart';
import 'basic_hud.dart';
import 'basic_plugins_portrait.dart';
import 'basic_hud_resources.dart';
import 'basic_models.dart';
import 'basic_mv_mapper.dart';
import 'basic_mv_player.dart';
import 'basic_index_worker.dart';
import 'basic_player_preferences.dart';
import 'basic_projection_cache.dart';
import 'basic_render_guard.dart';
import 'basic_settings.dart';
import 'basic_settings_runtime.dart';
import 'basic_settings_store.dart';
import 'basic_settings_view.dart';
import 'basic_settings_portrait.dart';
import 'basic_settings_window.dart';
import 'basic_startup_view.dart';
import '../plugin/plugin_models.dart';
import '../plugin/plugin_manager.dart';
import '../provider/provider_assets.dart';
import '../domain/account/login_controller.dart';
import '../domain/comments/comment_controller.dart';
import '../provider/provider_gateway.dart'
    show
        ProviderAccount,
        ProviderCommentSort,
        ProviderGateway,
        ProviderLoginMethod,
        UnavailableProviderGateway;
import '../provider/platform_switcher.dart' show PlatformSwitcher;
import '../provider/plugin_bridge.dart';
import '../provider/plugin_gateway.dart';
import '../provider/provider_service.dart';
import '../provider/qt_plugin_descriptors.dart';
import '../hud/portrait/portrait_pages_collection_likes.dart'
    show PortraitLikesRow;
import '../hud/portrait/portrait_pages_collection_playlists.dart'
    show PortraitPlaylistRow;
import '../hud/portrait/portrait_pages_gallery.dart'
    show PortraitGalleryTile;
import '../hud/portrait/portrait_pages_comments.dart'
    show PortraitCommentsModel;
import '../hud/portrait/portrait_pages_login.dart'
    show
        kPortraitLoginMethodPrefix,
        kPortraitLoginSendCodeAction,
        kPortraitLoginSubmitAction;
import '../domain/comments/comment_actions.dart' show commentSortActionPrefix;
import 'basic_comment_mapper.dart';
import 'basic_aux_pages.dart';
import '../hud/portrait/portrait_pages_artist.dart'
    show PortraitArtistRow, portraitArtistTabSongs;
import '../hud/portrait/portrait_pages_album_info.dart'
    show PortraitAlbumInfoRow;
import '../provider/provider_descriptor.dart';
import '../provider/provider_registry.dart';
import 'platform_playback.dart';
import 'qt_scene_view.dart';
import 'siren_controller.dart';

/// 启动失败页的可见前缀。外壳与测试共用这一份字面量，避免两处文案漂移。
const String basicBootFailurePrefix = '曲库启动失败：';

/// 字形资源还在装载时的可见占位（不是“空曲库”，也不渲染半张 HUD）。
const String basicResourceLoadingText = '正在装载字形资源…';

/// 字形资源装载抛错时的可见前缀（[BasicHudResources.load] 自己从不抛错，这条是兜底）。
const String basicResourceFailurePrefix = '字形资源装载失败：';

/// 字形表缺失（[BasicHudResources.load] 把缺项记进 failures）时的可见前缀。
const String basicGlyphMissingPrefix = '字形资源缺失：';

/// 未接入动作的统一可见前缀。出现它 = 预览里点得到、但功能确实还没接，
/// 绝不静默 no-op，也不假装有设置/账号/歌单。
const String basicUnimplementedPrefix = '预览中尚未实现：';

/// 检索动作前缀：`search:<查询词>` → [BasicController.setQuery]。
///
/// 真实的文本输入控件是 lib/hud/input/text_input_overlay.dart:994 的 `TextInputOverlay`
/// （端口 :361 `TextInputPorts`）。裸 `search` 打开它（Qt/src/NativeHudController.cpp:684
/// 把 `search` 交给 openModal("search")），框里输入的字走 `TextInputPorts.query` →
/// [BasicController.setQuery]；`search:<词>` 这条动作载荷是 HUD 命中层的既有契约，两条都真实。
const String basicSearchActionPrefix = 'search:';

/// 列表为空时点“open”的可见反馈（不打开不存在的行）。
const String basicEmptyLibraryNotice = '列表为空：当前没有可打开的条目';

/// 进度跳转载荷前缀：`player:seek-fraction:<0..1>`（player_bar.dart 的 seek 命中）。
const String basicSeekFractionActionPrefix = 'player:seek-fraction:';

/// 列表行载荷前缀：`music:index:<i>`（track_ruler.dart:331 的非选中行）。
const String basicMusicIndexActionPrefix = 'music:index:';

/// 分类检索结果行的动作前缀（`basic_hud.dart` 的 `_portraitSearchRows` 发出）。
const String basicSearchAlbumActionPrefix = 'music:search-album:';
const String basicSearchPlaylistActionPrefix = 'music:search-playlist:';
const String basicSearchArtistActionPrefix = 'music:search-artist:';

/// 详情页「歌手作品」的动作串前缀（`music:artist:<artists 下标>`，
/// `Qt/src/NativeHudDetail.cpp:175`）。
const String basicArtistActionPrefix = 'music:artist:';

/// 竖屏顶部来源 tab 的命中前缀：`mobile:lane:<lane>`。
const String basicPortraitLaneActionPrefix = 'mobile:lane:';

/// 竖屏检索页四列 tab 的命中前缀：`mobile:search-tab:<0..3>`。
const String basicPortraitSearchTabActionPrefix = 'mobile:search-tab:';

/// Qt 原生检索分类动作串（`music:kind:<n>`，`Qt/src/NativeHudSearch.cpp:76`）。
const String basicSearchKindActionPrefix = 'music:kind:';

/// Qt 检索分类的**原生下标序**（`kinds` 数组：0=曲目、1=专辑、2=歌单、3=歌手）。
///
/// 与页面上那四列的显示序（歌曲/歌手/专辑/歌单）不是同一张表：页面拼动作串时
/// 已经用 `portraitSearchKindActionOrder` 折算过，宿主只按下标查这张表。
const List<String> basicSearchKindQtOrder = <String>[
  'song',
  'album',
  'playlist',
  'artist',
];

/// 竖屏队列页模式区展开/收起（Qt `mobile:queue-modes`，ResponsiveHudLayout.cpp:430-490）。
const String basicQueueModesAction = 'mobile:queue-modes';

/// 队列行载荷前缀：`player:queue:<i>`（选中并播放该行，Qt NativeHudController.cpp 的 "queue"）。
const String basicQueueRowActionPrefix = 'player:queue:';

/// 队列移除载荷前缀：`player:remove:<i>`（Qt NativeHudController.cpp 的 "remove"）。
const String basicQueueRemoveActionPrefix = 'player:remove:';

/// 播放模式载荷前缀：`player:mode:<off|all|one|shuffle>`（Qt NativeHudController.cpp 的 "mode"）。
const String basicQueueModeActionPrefix = 'player:mode:';

/// 清空待播（Qt NativeHudController.cpp 的 "clear" → player.clearUpcoming()）。
const String basicQueueClearAction = 'player:clear';

/// 音量载荷前缀：`player:volume-fraction:<0..1>`（player_bar.dart:529）。
/// 本版没有音量 API，命中必须给可见反馈，不能静默吃掉。
const String basicVolumeFractionActionPrefix = 'player:volume-fraction:';

/// 歌词行载荷前缀：`player:lyric-line:<i>`（94 已上线的歌词跳转热区）。
const String basicLyricLineActionPrefix = 'player:lyric-line:';

/// 选曲槽载荷前缀：`music:slot:<i>`（archive_page.dart:311，与 music:index: 同一份下标）。
const String basicMusicSlotActionPrefix = 'music:slot:';

/// 收藏列/歌单列的行点击：`music:result:<lane>:<index>`（Qt
/// `NativeHud.cpp:537` 的行动作，`NativeHudMusic.cpp:157-163` 的 `result` 分派）。
///
/// 与 `music:index:<i>` 的区别是**带 lane 且会打开**：Qt 的 `result` 分支是
/// `selectResult(index, lane)`（默认 `open = true`）+ `closeModal()`，而
/// `index` 分支是 `selectResult(raw, selectedLane, false)`（纯选中）。
const String basicMusicResultActionPrefix = 'music:result:';

/// 音乐平台行载荷前缀：`provider:<id>`（`lib/hud/portrait/portrait_pages_provider.dart`
/// 的平台行命中，切到该平台；找不到 id 时给可见反馈，不猜）。
const String basicProviderSwitchPrefix = 'provider:';

/// 收藏列切换前缀（Qt `music:collection:<lane>`，lane 1..4）。
const String basicCollectionActionPrefix = 'music:collection:';

/// 收藏列卡片的「▶ 全部」（Qt `collectionPlayRoute` 的 `mobile:play-collection:`，
/// 竖屏网格把载荷压成 `<lane>:<index>` 两段）。
const String basicPlayCollectionPrefix = 'mobile:play-collection:';

/// 远端（插件平台）检索结果的行点击前缀（见 `BasicController.openRemoteSong`）。
const String basicSearchOpenPrefix = 'music:search-open:';

/// 组合根：唯一 [BasicController] + 字形资源 → HUD 业务外壳。
///
/// 生产依赖只在这里装配，两者都可注入；注入方持有所有权，本 widget 只 dispose 自己创建的。
/// 启动只有一条路：initState → boot 恰一次，所以旋转不会二次 boot。
/// 曲库与字形资源并行装载，谁先完成谁先 setState。
/// 真实错误不吞成空：controller 把 error/status 放进 [BasicViewState]，外壳只负责显示。
/// 命中动作只有两条出路：落到 controller 的真实方法，或给可见的「尚未接入」反馈。
class BasicApp extends StatefulWidget {
  const BasicApp({
    super.key,
    this.controller,
    this.audio,
    this.gate,
    this.bundle,
    this.mediaSessionPort,
    this.settingsPort,
    this.indexPool,
  }) : assert(
         indexPool == null || controller == null,
         'BasicApp.indexPool 只在自建 controller 时可用：'
         '注入 controller 时那份池属于注入方，本 widget 不新建、不使用、不关闭。',
       );

  /// 外部注入的 controller；注入方持有所有权（本 widget 不 dispose）。
  final BasicController? controller;

  /// 外部注入的音频端口；注入方持有所有权（本 widget 不 dispose）。
  final BasicAudioPort? audio;

  /// 仅为源码兼容保留的参数：[BasicApp] 的预览**不再**用 [ConsentGate] 拦截首屏，
  /// 也不会调用 [ConsentGate.start]/[ConsentGate.approve]。传进来的 gate
  /// 不参与任何分支（不读 snapshot、不读 phase、不注册回调），传 null 亦无影响。
  ///
  /// 保留它是因为其它 lane 的调用点仍按旧签名构造；删参数会把这些调用点
  /// 一起拖进本次修复。隐私模块本身没有删除，需要授权的入口继续自行使用。
  final ConsentGate? gate;

  /// 字形资源包；只有测试/离线预览需要注入，生产用 rootBundle。
  final AssetBundle? bundle;

  /// 系统媒体控件端口（通知/锁屏/蓝牙）。只有自己创建 controller 时才使用；
  /// 不注入就没有这层（桌面预览、widget 测试一律不碰平台通道）。
  final MediaSessionPort? mediaSessionPort;

  /// 面板偏好的真实端口（SharedPreferences）。生产留空 = 走平台通道
  /// [SharedPreferencesBasicSettingsPort]；widget 测试注入 [MemoryBasicSettingsPort]。
  final BasicSettingsPort? settingsPort;

  /// 资料库列索引池（`BasicLibraryIndexPool`）。**只在自建 controller 时可用**：
  /// 池的所有权随 controller 移交（`BasicController.dispose` 会关掉它的 worker），
  /// 本 widget 不再持有第二份所有权。
  ///
  /// 注入 controller 时传它是编程错误（构造器 `assert` 直接炸）：那份池属于注入方，
  /// 本 widget 既不新建、也不使用、更不关闭。
  ///
  /// 留空时只有「controller 与 audio 都自建」的完整生产装配才默认建一份真池
  /// （同 [mediaSessionPort] 的取向：测试/桌面预览注入任一端就退回同步兼容路径，
  /// 不在 widget 测试里起 worker isolate）。测试要验装配就显式注入确定性池。
  final BasicLibraryIndexPool? indexPool;

  @override
  State<BasicApp> createState() => _BasicAppState();
}

class _BasicAppState extends State<BasicApp> {
  /// 唯一音频端口：initState 装配一次，跨旋转/重建不再新建。
  late final BasicAudioPort _audio;

  /// 唯一 controller：initState 装配一次，跨旋转/重建不再新建。
  late final BasicController _controller;

  /// 面板偏好存储：与设置页是同一份（`panel/<key>` 命名空间），跨旋转不重建。
  late final BasicSettingsStore _settingsStore;

  /// 播放器窄偏好（play-history / play-mode）：同步镜像 + 异步落盘。
  /// 必须在造 [BasicController] 之前就有实例（MusicPlayer 构造时同步读回模式）。
  late final BasicPlayerPreferences _playerPreferences = BasicPlayerPreferences(
    _settingsStore.port,
  );

  /// 本机收藏（喜欢 / 自建歌单）的持久化实现。
  ///
  /// 端口是设置页那套 `BasicSettingsPort` 的适配：`LocalCollectionStore` 要的是
  /// 异步 `PreferencePort`（read/write/remove），而设置端口只按 `panel/` 前缀
  /// 直接落盘，所以要包一层把键拼成 `panel/collections/<provider>.json`。
  late final LocalCollectionStore _collections = LocalCollectionStore(
    port: _BasicSettingsPreferencePort(_settingsStore),
  );

  BasicHudResources? _resources;
  Object? _resourceError;
  Object? _bootError;

  /// 所有权在 initState 一次定死：只有自己创建的依赖才由自己 dispose。
  /// 不读 widget.*（那是可变的）：否则父级把注入改成 null 时会把注入方的实例
  /// 一起 dispose（双重释放），或反过来漏掉自持实例（泄漏）。
  late final bool _ownsAudio;
  late final bool _ownsController;

  /// 回执接收面的稳定句柄：方法掏出来的 tear-off 每次都是新闭包，

  @override
  void initState() {
    super.initState();
    _settingsStore = BasicSettingsStore(
      port: widget.settingsPort ?? SharedPreferencesBasicSettingsPort(),
    );
    _ownsAudio = widget.audio == null;
    _ownsController = widget.controller == null;
    _audio = widget.audio ?? MethodChannelBasicAudio();
    // 默认只在完整生产装配（controller 与 audio 都自建）里建真池：测试/桌面预览
    // 注入任一端就退回同步兼容路径，不在 widget 测试里起 worker isolate。
    final BasicLibraryIndexPool? indexPool =
        widget.indexPool ??
        (_ownsController && _ownsAudio ? BasicLibraryIndexPool() : null);
    // 系统媒体控件端口：显式注入优先；否则只在"自己造 controller + 自己造 audio"
    // 的生产装配里接平台通道（widget 测试一律注入依赖，因此不会碰通道）。
    final MediaSessionPort? mediaPort =
        widget.mediaSessionPort ??
        (widget.controller == null && widget.audio == null
            ? (kIsWeb ? null : MethodChannelMediaSession())
            : null);
    _controller =
        widget.controller ??
        BasicController(
          audio: _audio,
          mediaSessionPort: mediaPort,
          indexPool: indexPool,
          // 播放器的窄偏好（play-history / play-mode）与设置页共用 `panel/` 键空间：
          // 这里的端口在 [_attachPlayerPreferences] 里灌入已存值，之后同步内存镜像
          // + 异步落盘（MusicPlayer 的 PreferencePort 是同步契约）。
          preferences: _playerPreferences,
          // 收藏写入口（Qt LocalCollections 的写入面）。只读端口 `collections`
          // 也一并给上：BasicController._refreshLocalCollections 需要它。
          collectionStore: _collections,
          collections: _collections,
        );
    // 封面像素：控制器那份"URL → 私有目录里的真实图片文件"缓存同时供 HUD 使用，
    // 不新开第二条下载链路；解码完成的回调让宿主重绘一次（这一帧先画空槽）。
    final BasicArtCache? artCache = _controller.artCache;
    if (artCache != null) {
      _covers = BasicCoverImages(cache: artCache, onChanged: _onCoverDecoded);
    }
    // 3D 场景的连续滚动回执（拖动/惯性/滚轮）落到同一个 controller 窗口真值上：
    // 方向 B（3D → 列表/ruler）因此不依赖 HUD 是否接了 onScroll 参数。
    // 路由器的安装权归外壳（[_BasicShellState.initState]）：它要按弹层状态分流，
    // 只有无弹层时才回到这里的资料库滚动。
    // 两路互不依赖：曲库走网络，字形走 asset。并行启动，任一失败都不会互相取消。
    unawaited(_boot());
    unawaited(_loadResources());
  }

  /// Qt 把连续条目增量报回来：拖动/惯性中途即越过即进入（窗口保小数），松手才 commit 落行。
  void _onSceneScroll(QtSceneScrollEvent event) {
    if (!mounted) {
      return;
    }
    _controller.applyNativeArchiveScroll(
      event.deltaRows,
      committed: event.committed,
      started: event.started,
    );
  }

  /// 启动恰一次：`boot()` 内部幂等，但真正的“一次”由 initState 保证。
  Future<void> _boot() async {
    try {
      await _controller.boot();
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _bootError = error);
    }
  }

  Future<void> _loadResources() async {
    try {
      final BasicHudResources resources = await BasicHudResources.load(
        bundle: widget.bundle,
        covers: _covers,
        // 竖屏详情/歌词/沉浸条的心读这份真值（`BasicController.isLiked`）。
        songLiked: (String songId) => _controller.isLiked(songId),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _resources = resources;
        _resourceError = null;
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _resourceError = error);
    }
  }

  /// 封面像素缓存（真值来自控制器那份落盘缓存）；没有媒体端口时为 null。
  BasicCoverImages? _covers;

  void _onCoverDecoded() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant BasicApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 依赖在 initState 装配，重建只换 description：所有权形态若变了，
    // 上面的 late final 已经和 widget 不一致（会双 dispose 或泄漏），必须当场炸。
    assert(
      (oldWidget.audio == null) == (widget.audio == null),
      'BasicApp.audio 的所有权形态不能在重建时改变（注入 ↔ 自建）。',
    );
    assert(
      (oldWidget.controller == null) == (widget.controller == null),
      'BasicApp.controller 的所有权形态不能在重建时改变（注入 ↔ 自建）。',
    );
    assert(
      (oldWidget.indexPool == null) == (widget.indexPool == null),
      'BasicApp.indexPool 的所有权形态不能在重建时改变（注入 ↔ 自建）。',
    );
  }

  /// boot 失败后的重试入口：boot 不能再跑（`_booted` 已置位），走 controller.retry()。
  Future<void> _retryBoot() async {
    if (!mounted) {
      return;
    }
    setState(() => _bootError = null);
    try {
      await _controller.retry();
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _bootError = error);
    }
  }

  void _retryResources() {
    if (!mounted) {
      return;
    }
    setState(() => _resourceError = null);
    unawaited(_loadResources());
  }

  @override
  void dispose() {
    // 解码后的封面像素是本 State 持有的 native 资源，必须自己放掉。
    _covers?.dispose();
    _covers = null;

    if (_ownsController) {
      _controller.dispose();
    }
    if (_ownsAudio) {
      unawaited(_audio.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 生产入口（lib/main.dart，commit 89493eb）目前仍是 flutter create 的计数器 demo：
    // BasicApp 还没有被任何生产调用点挂载（lib/ 里零引用，只有测试引用）。
    // 挂载由生产入口负责，本文件只交付这个组合根；
    // MaterialApp 由本 widget 提供，所以挂上去即可直接 runApp(const BasicApp())。
    // 主题跟着真实配色走（出厂默认亮色）：Flutter 控件层与 HUD 命令流不能一暗一亮。
    // MaterialApp 必须自己听 controller：设置页改配色时 BasicApp 不会因为
    // 子树的 ListenableBuilder 重建而重跑 build，否则 theme 会一直停在上一次的值。
    return ListenableBuilder(
      listenable: _controller,
      builder: (BuildContext context, Widget? _) {
        final bool dark = _controller.state.dark;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            brightness: dark ? Brightness.dark : Brightness.light,
            scaffoldBackgroundColor: dark
                ? Colors.black
                : const Color(0xFFEFEDE4),
          ),
          home: _home(),
        );
      },
    );
  }

  Widget _home() {
    final Object? bootError = _bootError;
    if (bootError != null) {
      return _BasicMessage(
        text: '$basicBootFailurePrefix$bootError',
        actionLabel: '重试',
        onAction: () => unawaited(_retryBoot()),
      );
    }
    final Object? resourceError = _resourceError;
    if (resourceError != null) {
      return _BasicMessage(
        text: '$basicResourceFailurePrefix$resourceError',
        actionLabel: '重试',
        onAction: _retryResources,
      );
    }
    final BasicHudResources? resources = _resources;
    if (resources == null) {
      return const _BasicMessage(text: basicResourceLoadingText);
    }
    if (resources.glyphs.weights.isEmpty) {
      // 字形表没有一条字重 = 没有可绘制的轮廓（Qt 这里是 fail hard，
      // 见 glyph_font.dart GlyphFontSet.empty 的说明 / Glyphs.cpp:28-33）。
      // failures 逐条留在这里，不做静默 fallback（basic_hud_resources.dart:35-36 的契约）。
      final List<String> failures = resources.failures;
      return _BasicMessage(
        text:
            basicGlyphMissingPrefix +
            (failures.isEmpty ? '字形表为空，且没有记录到失败项' : failures.join('\n')),
        actionLabel: '重试',
        onAction: _retryResources,
      );
    }
    return _BasicShell(
      controller: _controller,
      resources: resources,
      settingsStore: _settingsStore,
      playerPreferences: _playerPreferences,
      collections: _collections,
      onLibrarySceneScroll: _onSceneScroll,
      bundle: widget.bundle,
    );
  }
}

/// 业务外壳：唯一 controller 的状态 → HUD 命令流。
///
/// 只做三件事：订阅 controller、按方向选舞台（横屏全窗口 / 竖屏 PortraitStage）、
/// 把命中动作转成 controller 调用。曲目选择、滚动、歌词等仍由 controller 与
/// 各 HUD 页面自己决定，本类不复制它们的状态。
class _BasicShell extends StatefulWidget {
  const _BasicShell({
    required this.controller,
    required this.resources,
    required this.settingsStore,
    required this.playerPreferences,
    required this.collections,
    this.onLibrarySceneScroll,
    this.bundle,
  });

  final BasicController controller;
  final BasicHudResources resources;

  /// 面板偏好的唯一存储（`panel/<key>`）。设置页写、启动读、效果读的都是它。
  final BasicSettingsStore settingsStore;

  /// 播放器的窄偏好（play-history / play-mode）同步镜像：偏好加载完成后由
  /// [_BasicShellState._loadSettings] 灌入，再回填播放模式。
  final BasicPlayerPreferences playerPreferences;

  /// 本机收藏（喜欢 / 自建歌单）的持久化实现，与 controller 共用同一实例。
  final LocalCollectionStore collections;

  /// 无弹层时的原生滚动手势去向（[BasicApp] 的资料库滚动，唯一持有 controller）。
  /// 弹层打开时由外壳自己吃掉，不再往这里转。
  final ValueChanged<QtSceneScrollEvent>? onLibrarySceneScroll;

  /// 平台 descriptor 的 asset 源（测试注入；生产 null = rootBundle）。
  final AssetBundle? bundle;

  @override
  State<_BasicShell> createState() => _BasicShellState();
}

class _BasicShellState extends State<_BasicShell>
        // 两条 ticker：初始化动画（AnimationController）与封面查看器的场景时钟
        // （ViewerState.update 需要逐帧推进 transition/spring，见 lib/scene/viewer_state.dart:579）。
        // Qt 侧这两条时钟也是各自独立的（NativeScene 的 m_clock + NativeViewer 的 update）。
        with
        TickerProviderStateMixin
    implements TextInputPorts {
  /// 未接入动作的可见反馈（null = 无）。这里绝不静默吞点击，也不假装有设置/
  /// 账号功能：真实缺口写进可见反馈，并在报告里点名缺少的 controller 契约。
  ///
  /// 动作反馈与资源失败分两个槽：资源失败是**状态**（一直算数），动作反馈是
  /// **一次性提示**。同槽会让一次点击把“字体没装上”永久抹掉，那就又变成静默了。
  String? _actionNotice;

  /// 部分资源失败：[BasicHudResources.load] 从不抛错，字体/lettering 失败只进
  /// failures，字重表仍然非空——那种情况必须一直可见，不能被当成装载成功
  /// （basic_hud_resources.dart:35-36 的契约），也不能被动作反馈挤掉。
  String? _resourceNotice;

  /// 一次性动作反馈的自动消失计时器（Qt 的 cacheMessage 也是限时挂在 HUD 上，
  /// 不是永久状态）。每次写新提示就重置；`_notice` / `_actionNotice = ...` 之后
  /// 2.6 秒自动清空，避免「切界面之前提示一直挂着」。
  Timer? _noticeTimer;

  static const Duration _noticeResidence = Duration(milliseconds: 2600);

  /// 竖屏「歌曲操作」面板是否展开（Qt `m_songOptionsExpanded`，
  /// `mobile:song-options` 翻转；任何 `music:`/`tab:` 动作都会收起）。
  bool _songOptionsExpanded = false;

  /// 当前来源是否支持歌曲评论（Qt `commentsAvailable`）。siren 的 descriptor 里
  /// `operations.comments` 为 false ⇒ 面板里不会出现「查看评论」。
  bool get _commentsAvailable {
    // Qt `commentsAvailable = !isLocal() && !CommentsController::commentsProvider(provider).isEmpty()`
    // （Qt/src/MusicMutation.cpp:23）：判断的是 descriptor 的 `operations.comments`。
    // siren 的 descriptor 没有该键 ⇒ false（面板里不会出现「查看评论」）；插件平台
    // 声明了 `operations.comments` 时这里自动为真。
    if (_providerId == 'local') {
      return false;
    }
    return _currentDescriptor?.operation('comments', fallback: false) ?? false;
  }

  /// 已装载的平台表（`display.order` 升序，见 [ProviderRegistry.ids]）。
  /// 装载完成前是空表：音乐平台页画空态，不伪造平台行。
  List<ProviderDescriptor> _providers = const <ProviderDescriptor>[];

  /// 当前平台 id（Qt `music.provider`）。缺省 siren，装载成功后换成
  /// 注册表的 `defaultId`（Qt `ProviderRegistry::defaultId`）。
  String _providerId = 'siren';

  /// 上一次真正装进 `_installProviderService` 的平台 id：用来判断「换平台」，
  /// 冷启动（空串）不能当成切换。
  String _installedProviderId = '';

  /// 平台 id → 已恢复的账号（Qt `providerCardsState()` 的 authenticated 面）。
  /// 冷启动能恢复的账号由插件侧 cookie 落盘决定，这里没有独立的恢复通道，
  /// 真实来源是 [LoginController] 的 `account()`；[_providerAccountsView] 负责折算。
  final Map<String, ProviderAccount?> _providerAccounts =
      const <String, ProviderAccount?>{};

  /// 已登录账号的展示面：把 [LoginController] 的账号折进平台 id 表。
  /// 不做这一步，平台页显示「未登录」而设置页显示已登录。
  Map<String, ProviderAccount?> get _providerAccountsView {
    final LoginState? login = _loginController?.state;
    if (login == null || login.accountId.isEmpty) {
      return _providerAccounts;
    }
    return <String, ProviderAccount?>{
      ..._providerAccounts,
      _providerId: ProviderAccount(
        id: login.accountId,
        nickname: login.nickname,
      ),
    };
  }

  /// 当前平台昵称（Qt `music.nickname`）。
  String get _providerUserName =>
      _providerAccountsView[_providerId]?.nickname ?? '';

  /// `PlatformFeatures::LocalMusic` 关掉时 `local` 不进平台页（过滤由调用方做）。
  /// 本分支对齐 Qt 移动端：恒 false，平台页/弹层/切换器都不列 local。
  final bool _localMusicEnabled = false;

  /// 平台服务（Qt `MusicAccount` 的数据面）：按 id 给网关，缺省退回
  /// `UnavailableProviderGateway`（本预览没有 Node 运行时，页面照样可画）。
  ProviderService? _providerService;

  /// 插件通道客户端（首次请求时才把内嵌 Node 拉起来）。
  final PluginBridgeClient _pluginBridge = PluginBridgeClient();

  /// 评论控制器（Qt `CommentsController`）；网关不支持评论时它只给状态串。
  CommentController? _commentController;
  MvController? _mvController;

  /// 关联 MV 有可解码地址时，用 Flutter 原生视频面盖住整屏（Android 上 Qt 的 MV
  /// 路径恒关，见 `Qt/src/PlatformFeatures.h:23-27`）。没有地址时仍由 HUD 画
  /// 状态/版本页（`paintPortraitMvPage`），两者不并存。
  bool get _mvOpen =>
      _modal == 'mv' && (_mvController?.state.track?.url.isNotEmpty ?? false);

  /// 打开 MV 前音乐是否在播：视频面会抢音频焦点，关闭时要补回播放（见 `MvAction.close`）。
  bool _mvResumeAfterClose = false;

  /// 登录控制器（Qt `MusicAccount` 的登录状态机）。
  LoginController? _loginController;

  /// 已经为哪个账号 id 做「登录成功 → 关登录页」的收尾。
  ///
  /// 登录状态机在整个会话里只发一次 `loggedIn` 变真，但 listener 会被后续
  /// 每次状态更新反复触发；没有这个哨兵，每次 setState 都会再进一次关页、
  /// 再拉一遍服务端收藏。退出登录把 accountId 清空，下次登录自然再次触发。
  String _loginSettledAccountId = '';

  /// 原生滚动手势的分流：弹层打开时归弹层，否则给资料库。
  /// 3D 场景铺满整窗、Z 序在弹层之下，不拦会让「在队列上滑动」去滑资料库。
  void _onShellSceneScroll(QtSceneScrollEvent event) {
    if (!mounted) {
      return;
    }
    if (_modal.isNotEmpty) {
      if (_modal == 'queue') {
        final int delta = event.deltaRows.round();
        if (delta != 0 || event.committed) {
          setState(() {
            final int count = controller.state.queue.length;
            _queueOffset = (_queueOffset - delta).clamp(
              0,
              queueModalMaximumOffset(count),
            );
          });
        }
      }
      return;
    }
    // 无弹层：交回 [BasicApp] 的资料库滚动（它是唯一持有 controller 的滚动入口）。
    widget.onLibrarySceneScroll?.call(event);
  }

  /// 评论页滚动位置（Qt `commentsScroll`，`music:comments` 打开时归零）。
  double _commentsScroll = 0;

  /// 竖屏「专辑信息」页同专辑曲目列表的滚动量（网格单位）。
  double _albumInfoScroll = 0;

  /// 竖屏「歌曲百科」正文的滚动量（网格单位）。
  double _wikiScroll = 0;

  /// 竖屏「歌手页」列表的滚动量（网格单位）。
  double _artistScroll = 0;

  /// 竖屏分类检索结果列表的滚动量（网格单位）。
  double _resultScroll = 0;

  /// 竖屏「音乐平台」页的滚动量（网格单位）。切平台/关弹层时归零，避免下次
  /// 打开停在半截（Qt 每次 `openModal` 后 `m_scroll` 由 arrange 夹回上界）。
  double _providerScroll = 0;

  /// 竖屏 MV 页「视频版本」列表的滚动窗口（条目单位）。与 `_mvController` 的
  /// 播放进度无关：那个是毫秒，这个是列表位置。
  double _mvScroll = 0;

  /// 竖屏「加入歌单」选择器的滚动量（网格单位）。每次打开都归零：歌单数少于
  /// 一屏时上界为 0，残留的旧位置会把首行推出视口。
  double _pickerScroll = 0;

  /// 当前弹层（'' = 无，'search' = 检索）。Qt 的 modal 由 NativeHud 自己持有
  /// （Qt/src/NativeHudController.cpp:64-130 openModal / :132-143 closeModal /
  /// :145-163 setQuery），BasicViewState 没有这个字段，也不在本文件的改动范围
  /// （basic_models.dart 不可改），所以它落在外壳里。
  ///
  /// 只有 '' 与 'search'：登录表单 / 歌单表单 / 设置编辑在本预览里没有入口
  /// （账号三平台暂停、设置页未接入），不伪造第三态。
  String _modal = '';

  /// 资料库列表形式（Qt `NativeHud::trackListMode`）：Tab Mode 按钮与 Tab 键
  /// 共用这一份真值。surface 内部翻转后经 `onTrackListModeChanged` 回写；
  /// 键盘路径不经过 surface 的命中分发，所以由宿主在这里翻。
  bool _trackListMode = true;

  /// 上一帧 HUD 画出来的输入框矩形（舞台单位）。
  Map<String, Rect> _frameFields = const <String, Rect>{};

  /// 输入层的状态句柄：HUD 点中输入框时用它把焦点交给对应文本域。
  /// 横屏「歌词偏移」浮层是否打开（Qt `modal == "lyrics-offset"`）。
  /// 竖屏没有这一层：竖屏把提前/延后/重置放进「歌曲操作」面板。
  bool _lyricsOffsetOpen = false;

  final GlobalKey<TextInputOverlayState> _textInputKey =
      GlobalKey<TextInputOverlayState>();

  /// HUD 画出来的输入框被点中（`field(name, rect)` 的 name），据此弹键盘。
  void _onFieldTap(String name) {
    final TextFieldKind? kind = switch (name) {
      'search' || 'input' => TextFieldKind.search,
      'account' || 'phone' => TextFieldKind.account,
      'captcha' || 'code' => TextFieldKind.captcha,
      'settingEdit' || 'setting-edit' => TextFieldKind.settingEdit,
      _ => null,
    };
    if (kind == null) {
      return;
    }
    _textInputKey.currentState?.focusKind(kind);
  }

  /// 竖屏播放队列页的模式 chip 是否展开（Qt `m_queueModesExpanded`，由
  /// `mobile:queue-modes` 翻转；点任一 `player:mode:<x>` 后收起）。
  bool _queueModesExpanded = false;

  /// 横屏队列面板的首行下标（Qt `queueOffset`）。每次打开队列时重置为
  /// 「当前曲目置顶」（NativeHudController 的 openModal("player") 语义）。
  int _queueOffset = 0;

  /// 竖屏播放队列页的滚动量（画布网格，Qt compact 的 `m_scroll`）。
  /// null = 页面按 Qt `newScope` 规则「当前行置顶」自算；用户拖动后才有真值。
  double? _queueScroll;

  /// 插件管理器（市场索引 / 安装 / 卸载 / 启用状态）。它是唯一真值来源：
  /// 页面只读 [PluginManager.snapshot]，动作回灌它的方法，不在外壳里存第二份。
  ///
  /// 目录来自 `pluginDir()`（`<pkg>/file/plugin`），与 Qt 的私有 `files/plugins`
  /// 不同——用户要求插件文件放在外部目录里能直接看到。
  late final PluginManager _plugins = PluginManager();

  /// 平台表重读中：插件回调里连续触发（装→启→扫）时只跑一轮。
  bool _providersLoading = false;

  /// 详情页正在看哪个插件（'' = 不在详情页）。列表页/详情页共用弹层栈：
  /// `_modal == 'plugins'` 是列表，`'plugin-detail'` 是详情。
  String _pluginDetailId = '';

  /// 面板偏好的唯一运行时（读/写/展开态/重启口径）。外壳持有一份，跨旋转不重建。
  late final BasicSettingsRuntime _settings;

  /// 图形后端 / 抗锯齿的启动护栏：启动时读跨进程标记，首帧落 clean。
  late final BasicRenderGuard _renderGuard = BasicRenderGuard(store: widget.settingsStore);

  /// 场景层已报过「建好了」：只清一次标记，平台视图重建不再重复写盘。
  bool _renderGuardCleared = false;

  /// 初始化动画（Qt 的启动动效）。只在“初始化动画”偏好为 on 时跑，
  /// 或由“手动显示初始化动画”动作行显式重放（NativeHud 的 'replay'）。
  late final AnimationController _startup = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
    // 1.0 = 已播完：默认不盖黑幕，只有“初始化动画”开启或手动重放时才从 0 跑。
    value: 1,
  );

  /// 初始化页面是否正在显示（真实 boot 门槛页 + glyph 层，见 basic_startup_view.dart）。
  ///
  /// 与 [_startup] 分工：[_startup] 只是那一小段 1200ms 的交接淡出/舞台上移；
  /// 本开关代表"整页初始化界面在场"，由 boot 页自己的 35s 闸门或 ENTER SYSTEM 收起。
  bool _startupPageOpen = false;

  bool _startupEnabled = false;

  /// 封面查看器（Qt `NativeViewer`）在 Flutter 侧的镜像状态。
  ///
  /// 唯一真值仍是 Qt 的 NativeViewer（网格、相机、清晰度都在那边，Qt 侧不保存
  /// 第二份）；这里只镜像 HUD 需要的部分（transition/surface/clarity 弹簧），
  /// 用的就是 lib/scene/viewer_state.dart 这份逐字移植。null = 查看器没开。
  ViewerState? _coverViewer;

  /// 查看器场景时钟（秒），喂给 [ViewerState.update]；只在查看器期间推进。
  double _viewerTime = 0;
  Ticker? _viewerTicker;
  Duration? _viewerTickBase;

  /// 查看器命令的单调序号与当前命令（见 [BasicSceneSettings.viewerSeq]）。
  ///
  /// Flutter→Qt 只有 state/pointer/wheel 三条通道，命令只能贴快照下发；seq 递增
  /// 才能让 QtSceneView 判定"settings 变了"而真的推一份出去。
  int _viewerCommandSeq = 0;
  String _viewerCommand = '';

  /// 设置项“右侧画面遮罩”的强度真值（0..100）。出厂默认 0（关闭），
  /// 装载后取偏好值——偏好缺键时也是 0，不再是 Qt 的 50/55。
  double _archiveMaskStrength = 0;

  /// 竖屏唯一 [StageGeometry] 的引用（横屏不用）。
  ///
  /// 实例由 PortraitStage 在 Transform.scale 内部造（lib/ui/layout/portrait_stage.dart:34-150），
  /// 这里只【接管】同一实例，绝不自己调 computePortraitBands / withScale 再推一份
  /// （scale 只允许一个来源）。接管发生在首帧后，所以竖屏首帧不铺输入层。
  StageGeometry? _portraitGeometry;

  /// 场景层（Qt platform view）的身份键。放在 App 状态里而不是 surface 里：
  /// 横竖屏会换掉 surface 的父链，key 在更上层才能把同一个 PlatformView 移过去，
  /// 而不是销毁重建 QQuickView（重建 = 场景 / Node / 播放全断）。
  final GlobalKey _sceneKey = GlobalKey(debugLabel: 'basic-qt-scene');

  /// HUD 输入层的焦点节点。
  ///
  /// Qt 的隐藏输入框把焦点交回 QML 的 inputLayer（Overlay.qml:546
  /// inputLayer.forceActiveFocus()）；本外壳对应为 HUD 子树的这个节点，
  /// 关框后由 [focusInputLayer] 收回，避免「没有任何节点持焦点」导致
  /// 硬件键盘/遥控器导航断掉。
  final FocusNode _hudFocusNode = FocusNode(
    debugLabel: 'basic-hud-input-layer',
  );

  /// NativeHud::key 的两个成员：Qt 里 settingsScroll / desktopLyricsScroll 是
  /// NativeHud 的成员变量（Qt/src/NativeHudController.cpp:891-904 就地修改），这里同形。
  ///
  /// settingsScroll 不另存一份真值：每次分派前从 [_settingsScroll]（真实
  /// ScrollController 的存储）拷进来、分派后写回去，避免「键改的是死变量」。
  final HudScrollOffsets _keyScrollOffsets = HudScrollOffsets();

  /// 设置卡片当前的真实可滚动距离（由 BasicSettingsWindow 排完版后公布）。
  ///
  /// NativeHudController.cpp:891-897 的 clamp 上界是 contentBottom - settingsViewportTop；
  /// 这里用真实 maxScrollExtent 反推，而不是写死 1600。
  final ValueNotifier<double> _settingsScrollMaximum = ValueNotifier<double>(0);

  /// Engine.cpp:952-1012 的 keyEvent 层：媒体键 → 翻译键 → event.text → key(value)。
  late final EngineKeyRouter _engineKeyRouter = EngineKeyRouter(
    ports: _BasicEngineKeyPorts(this),
  );

  /// 键盘入口：键 → [HudKeyRouter] → 既有 [_onAction]，对应 Qt `NativeHud::key` 的路由。
  late final HudKeyRouter _keyRouter = HudKeyRouter(
    ports: _BasicHudKeyPorts(this),
  );

  BasicController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _resourceNotice = _resourceFailuresNotice(widget.resources);
    _settings = BasicSettingsRuntime(store: widget.settingsStore);
    _startup.addStatusListener(_onStartupStatus);
    // 插件：解析目录 + 扫已装插件（不读市场，市场要用户点「刷新市场」才拉——
    // 与 Qt 相同：openModal 之后才 refreshPluginMarketplace）。
    _plugins.addListener(_onPluginsChanged);
    unawaited(_plugins.initialize());
    unawaited(_loadSettings());
    // 收藏落盘读取与曲库并行：控制器要的是「已装载的 liked 集合」，所以先读
    // 盘再 refresh（后者在曲库装载后还会再跑一次，见 _refreshLocalCollections）。
    unawaited(_loadCollections());
    // 平台表（音乐平台页的数据真值）：与曲库并行装载，失败只进动作槽。
    unawaited(_loadProviders());
    // 原生滚动手势的分流器属于外壳：弹层打开时要在这里拦下来
    //（横屏 3D 铺满整窗、弹层在其上，不拦就会「滑弹层却滑到资料库」）。
    QtSceneScrollRouter.instance.handler = _onShellSceneScroll;
    // Overlay.qml:541-548：输入框隐藏时 inputLayer.forceActiveFocus()。Qt 在启动
    // 完成时就把焦点交给 HUD 输入层；这里晚一帧做同一件事，否则硬件键盘没有任何
    // 节点接收——设备上「ENTER 查看 / 方向键」会全部静默（161 补的键盘入口要靠它）。
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted && _modal.isEmpty) {
        focusInputLayer();
      }
    });
  }

  /// 读取本机收藏（喜欢 / 自建歌单）。失败不阻断启动：没有收藏存储时
  /// 控制器会说「本地收藏尚未接入」，列表退回空态而不是整页报错。
  Future<void> _loadCollections() async {
    try {
      await widget.collections.load();
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      _setNotice('本机收藏读取失败：$error');
      return;
    }
    if (!mounted) {
      return;
    }
    controller.refreshLocalCollections();
  }

  /// 读取内置平台 descriptor 并装成注册表（音乐平台页的数据真值）。
  ///
  /// 顺序与 `ProviderAssetLoader.load` 一致：读 assets → `ProviderRegistry.load`。
  /// 失败不阻断启动：平台页退回空表（画空态），原因进动作槽。
  /// 读回持久化的插件会话 cookie（JSON 对象 `{name: value}`；坏数据当空）。
  static Map<String, String> _decodePluginCookies(String raw) {
    if (raw.isEmpty) {
      return const <String, String>{};
    }
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, String>{
          for (final MapEntry<Object?, Object?> entry in decoded.entries)
            '${entry.key}': '${entry.value}',
        };
      }
      if (decoded is List) {
        // 兼容早期版本写下的 `Set-Cookie` 行数组：解析成 `name -> value`。
        final Map<String, String> jar = <String, String>{};
        for (final Object? line in decoded) {
          final RegExpMatch? match = RegExp(r'^\s*([^=;]+)=([^;]*)')
              .firstMatch('$line');
          if (match == null) {
            continue;
          }
          final String name = match.group(1)!.trim();
          if ('$line'.toLowerCase().contains('max-age=0')) {
            jar.remove(name);
          } else {
            jar[name] = match.group(2) ?? '';
          }
        }
        return jar;
      }
    } on FormatException {
      return const <String, String>{};
    }
    return const <String, String>{};
  }

  Future<void> _loadProviders() async {
    try {
      // 平台来源有两类：内置 descriptor（assets 里的 siren.json）与插件
      // （`manifest.json` 本身就是 descriptor 的超集，见
      // `Qt/src/ProviderRegistry.cpp` 的 `loadManifestFallback`）。插件那批由
      // `PluginManager` 扫目录得到，禁用的不进表（= Qt 的 `disabled` 集合）。
      final PluginSnapshot plugins = _plugins.snapshot();
      // 把插件 manifest 同步进 Qt 的扫描目录：Qt 用自己扫到的 descriptor 拼封面
      // 域名白名单，不认识这些插件就会静默拒掉插件曲目的封面（3D 唱片灰盘）。
      unawaited(_syncQtPluginDescriptors(plugins));
      final List<Map<String, Object?>> userManifests = <Map<String, Object?>>[
        for (final InstalledPlugin plugin in plugins.installed)
          if (plugin.enabled) plugin.manifest.raw,
      ];
      final ProviderRegistry registry =
          await ProviderAssetLoader(bundle: widget.bundle).load(
            userManifests: userManifests,
            disabled: <String>{
              for (final InstalledPlugin plugin in plugins.installed)
                if (!plugin.enabled) plugin.id,
            },
          );
      if (!mounted) {
        return;
      }
      // 插件被禁用/卸载后，落盘偏好里那个平台已经不在注册表里（Qt 的 `choose()`
      // 会对失效 id 走 `fallbackId`）。这种情况必须显式回落到内置塞壬，并把落盘
      // 偏好改回 `siren`——否则下次启动还会去找一个不存在的平台，界面上又会残留
      // 上一个平台的信息（页头平台名、列名、检索数据面都还是它的）。
      final String previousProvider = _providerId;
      // 只有「注册表读成功、但里面没有上次那个平台」才算插件失效。注册表为空
      // （assets 缺 descriptor、测试替身没给 bundle）时不能当成平台消失——那会在
      // 冷启动把列切到「全部专辑」并选到专辑行，3D 场景于是没有 current 曲目。
      final bool providerFellBack =
          registry.ids.isNotEmpty &&
          previousProvider.isNotEmpty &&
          !registry.contains(previousProvider);
      setState(() {
        _providers = <ProviderDescriptor>[
          for (final String id in registry.ids)
            if (registry.descriptor(id) != null) registry.descriptor(id)!,
        ];
        // 优先级照 `Qt/src/MusicAccount.cpp:200-260` 的 `choose()`：先认
        // 落盘的 `provider` 偏好（用户上次选的那个，平台可能已经卸载 → 校验
        // `contains`），再认注册表 `defaultId`，最后才是表首项。
        final String saved = widget.playerPreferences
            .read(PlatformSwitcher.providerPreferenceKey)
            .trim();
        final String? registryDefault = registry.defaultId;
        final String candidate = saved.isNotEmpty && registry.contains(saved)
            ? saved
            : registryDefault != null && registryDefault.isNotEmpty
            ? registryDefault
            : (_providers.isEmpty ? 'siren' : _providers.first.id);
        _providerId = registry.contains(candidate)
            ? candidate
            : registry.fallbackId(exclude: <String>{}) ?? candidate;
      });
      if (!mounted) {
        return;
      }
      if (providerFellBack) {
        widget.playerPreferences.write(
          PlatformSwitcher.providerPreferenceKey,
          _providerId,
        );
        // 用户要求：插件平台不可用时回到塞壬的「全部专辑」列（不是搜索列）。
        // `_installProviderService` 里的 `resetForProviderSwitch` 会把列归零到搜索，
        // 所以这里再显式选一次；列名里找不到「全部专辑」时不动（保持 0 列）。
        final int albumLane = controller.laneColumns.indexOf('全部专辑');
        if (albumLane > 0) {
          unawaited(controller.selectLane(albumLane));
        }
        _notice('插件平台已不可用，已切回 ${_currentDescriptor?.name ?? '塞壬唱片'}');
      }
      _installProviderService(registry);
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      _setNotice('读取平台列表失败：$error');
    }
  }

  /// 让 Qt 也认识已启用的插件平台（只写 descriptor，见
  /// `lib/provider/qt_plugin_descriptors.dart`）。
  Future<void> _syncQtPluginDescriptors(PluginSnapshot snapshot) async {
    final String filesRoot = await _pluginBridge.filesDir();
    if (filesRoot.isEmpty) {
      return;
    }
    // Qt 的 registry root 是 `<files>/resources`（RHINE_RESOURCES），不是 files 本身。
    await syncQtPluginDescriptors(
      resourcesRoot: '$filesRoot/resources',
      pluginRoot: snapshot.rootPath,
      installed: snapshot.installed,
    );
  }

  /// 装平台服务与两条会话控制器（评论 / 登录）。
  /// 插件平台走 [PluginGateway] → Kotlin PluginBridge → 内嵌 Node；内置平台与没有运行时的
  /// 构建退回 [UnavailableProviderGateway]，绝不伪造数据。
  void _installProviderService(ProviderRegistry registry) {
    final ProviderService service = ProviderService(
      registry: registry,
      initialProvider: _providerId,
      gatewayFactory: (ProviderDescriptor descriptor) {
        if (descriptor.userInstalled) {
          // 插件平台：真实数据面在插件的 Node worker 里（`/native/<id>/<op>`）。
          final String cookieKey = 'plugin-cookies-${descriptor.id}';
          return PluginGateway(
            descriptor: descriptor,
            bridge: _pluginBridge,
            cookies: _decodePluginCookies(
              widget.playerPreferences.read(cookieKey),
            ),
            // 会话 cookie 落偏好：重启后 `account()` 仍能认出已登录（Qt 用钥匙串）。
            onCookies: (Map<String, String> cookies) =>
                widget.playerPreferences.write(cookieKey, jsonEncode(cookies)),
            onDiagnostic: (String message) => debugPrint('[plugin] $message'),
          );
        }
        return UnavailableProviderGateway(descriptor, reason: '当前来源不支持该功能');
      },
    );
    _providerService = service;
    _commentController = CommentController(
      gateway: service.gateway,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    final LoginController login = LoginController(
      preferences: widget.playerPreferences,
    );
    login.addListener(() {
      if (!mounted) {
        return;
      }
      setState(() {});
      _settleLogin(login);
    });
    _loginController = login;
    final MvController mv = MvController(
      preferences: widget.playerPreferences,
      onChanged: (MvState state) {
        if (mounted) setState(() {});
      },
    );
    _mvController = mv;
    // 检索是否走插件数据面：内置平台（siren/local）留在本地索引，用户安装的插件
    // 平台把检索交给插件（Qt `MusicLibrary::search` → `api.call("search")`）。
    final ProviderDescriptor? current = _currentDescriptor;
    controller.attachRemoteSearch(
      current != null && current.userInstalled ? service.gateway : null,
      providerId: current?.id ?? '',
      quality: current?.qualityDefault ?? '',
      // 列名随平台走（Qt `registry.columns(provider)`）：插件 manifest 的
      // `library.columns` 与塞壬五列不同名（「收藏歌单」「收藏专辑」等）。
      columns: current?.columns ?? basicSirenColumns,
    );

    // 只有**真的换了平台**才归零视图状态。冷启动时 `_installedProviderId` 还是空，
    // 无条件 reset 会把刚装载完的曲库选中清掉（3D 场景收不到 current → 封面不加载），
    // 那是 Qt `choose()` 里没有的一步。
    final String previousProviderId = _installedProviderId;
    _installedProviderId = _providerId;
    if (previousProviderId.isNotEmpty && previousProviderId != _providerId) {
      controller.resetForProviderSwitch(current?.columns ?? basicSirenColumns);
    }
    // 归零后停在「搜索结果」列（Qt `choose()` 的 selectedLane = 0）：塞壬列 0 就是
    // 搜索列，关键词为空时列表是空的，横屏下既没有行可点、ENTER 也只会报
    // 「列表为空：当前没有可打开的条目」。Qt 桌面端有独立的 archive 概览页兜底，
    // 本仓库没有，所以这里补一条：没有关键词时落到默认内容列（塞壬=全部歌曲）。
    if (controller.state.query.trim().isEmpty &&
        controller.state.selectedLane == basicSearchLane) {
      // 塞壬有整库「全部歌曲」；插件平台没有整库（数据面只有收藏/歌单/搜索），
      // 落到「喜欢的歌曲」列才有内容可看。
      final int songsLane = controller.laneColumns.indexOf('全部歌曲');
      final int target = songsLane > 0
          ? songsLane
          : (controller.laneColumns.length > 1 ? 1 : -1);
      if (target > 0) {
        unawaited(controller.selectLane(target));
      }
    }
    // Qt `MusicAccount::restoreCachedAccount()`：启动就把落盘会话读回来，
    // 否则设置页 ACCESS 卡在用户手动打开登录页之前一直显示「未登录」。
    unawaited(_restoreAccount());
  }

  /// 会话恢复是否还在路上：插件平台首次恢复要等 Node 运行时冷启（约 90s），
  /// 这期间 ACCESS 卡不该显示「未登录」，Qt 显示的是「正在恢复登录…」。
  bool _accountRestoring = false;

  /// ACCESS 卡 / 我的音乐页显示的账号名。
  String get _accountName {
    final String nickname = _loginController?.state.nickname ?? '';
    if (nickname.isNotEmpty) {
      return nickname;
    }
    return _accountRestoring ? '正在恢复登录…' : '';
  }

  /// 用落盘会话恢复账号昵称（Qt `MusicAccount::restoreCachedAccount`）。
  ///
  /// 只对声明了 `login` 能力的平台做：`siren`/`local` 没有账号体系，调用会白白
  /// 起一次 Node 运行时。插件平台首次恢复要等运行时冷启（约 90s），所以放后台。
  Future<void> _restoreAccount() async {
    final LoginController? login = _loginController;
    final ProviderService? service = _providerService;
    final ProviderDescriptor? descriptor = _currentDescriptor;
    if (login == null || service == null || descriptor == null) {
      return;
    }
    if (!descriptor.capability('login', fallback: false)) {
      return;
    }
    if (login.state.accountId.isNotEmpty) {
      return;
    }
    if (mounted) {
      setState(() => _accountRestoring = true);
    }
    try {
      await login.open(descriptor, service.gatewayFor(descriptor.id));
    } on Object catch (error) {
      debugPrint('[plugin] restore account failed: $error');
    } finally {
      if (mounted) {
        setState(() => _accountRestoring = false);
      }
    }
    // 会话恢复成功后把服务端收藏拉一遍（Qt `MusicAccount::confirmLogin` 末尾
    // 也会 `refreshAccountFeatures()` + `loadMoreSource`，喜欢列随之可用）。
    if (!mounted) {
      return;
    }
    debugPrint(
      '[plugin] account restored: ${login.state.accountId} / ${login.state.nickname}',
    );
    await _refreshServerLiked();
  }

  /// 拉一次服务端「喜欢的歌曲」（插件平台 + 已登录才有效）。
  Future<void> _refreshServerLiked() async {
    final ProviderDescriptor? descriptor = _currentDescriptor;
    final LoginController? login = _loginController;
    if (descriptor == null || login == null || !login.state.loggedIn) {
      return;
    }
    try {
      await controller.refreshServerLiked(uid: login.state.accountId);
      debugPrint(
        '[plugin] liked refreshed: ${controller.serverLikedIds.length} ids',
      );
      await controller.refreshServerPlaylists(uid: login.state.accountId);
      debugPrint(
        '[plugin] playlists refreshed: ${controller.serverPlaylists.length}',
      );
      // 收藏专辑（lane 4）是另一条上游操作（`likedAlbums`），Qt 的 `loadPersonal`
      // 一次把 lane 1..4 拉齐；这里显式补一跳，否则收藏专辑列永远是空列。
      await controller.refreshServerAlbums(uid: login.state.accountId);
      debugPrint(
        '[plugin] albums refreshed: ${controller.serverAlbums.length}',
      );
    } on Object catch (error) {
      debugPrint('[plugin] liked refresh failed: $error');
    }
  }

  /// 登录成功后的收尾：关掉登录页、收键盘、把服务端收藏拉一遍。
  ///
  /// Qt 侧没有「登录成功自动关弹层」的实现（`grep -rn loginPhase Qt/` 只命中
  /// `MusicAccount.cpp` 自己；短信成功分支 `captcha == true` 连 complete 都不写），
  /// 关面板在 Qt 一直是用户动作。竖屏不能照抄：短信登录成功后手机号还留在输入层里、
  /// 光标停在验证码框、键盘一直弹着。Qt `confirmLogin` 末尾的
  /// `refreshAccountFeatures()` + `loadMoreSource(2)` 对应下面这次 [_refreshServerLiked]。
  ///
  /// 判定用 `loggedIn`（= accountId 非空），不能用 `phase == complete`：短信路径在
  /// Qt 里不写 complete（`MusicAccount.cpp:549` 只在 `!captcha` 分支），Flutter 的
  /// `_confirmLogin` 两条路径都写，两边不一致，靠 phase 会在 QR/SMS 之间来回摇摆。
  ///
  /// 关页走 [_setModal]：`modal != 'search'` 会 `unfocusAll()` 收键盘；`_modal` 已空
  /// 时它首行就 return，不会与「表单变隐藏不清焦点」的 QML 语义打架，也不会重入。
  void _settleLogin(LoginController login) {
    final String accountId = login.state.accountId;
    if (!login.state.loggedIn || accountId.isEmpty) {
      // 退出登录：把哨兵清空，下次登录同一个账号也要再收一次尾。
      _loginSettledAccountId = '';
      return;
    }
    if (accountId == _loginSettledAccountId) {
      return;
    }
    _loginSettledAccountId = accountId;
    // 会话恢复（[_restoreAccount]）也会让 accountId 变真，但那条路径末尾自己拉过收藏，
    // 而且当时没有登录页要关；只有登录弹层还开着才是本函数要处理的场景。
    if (_modal != 'login') {
      return;
    }
    _setModal('');
    unawaited(_refreshServerLiked());
  }

  /// 评论页的竖屏视图模型（没有控制器时 null ⇒ HUD 不画评论页）。
  /// 绑定 MW 网关：平台切换或播放曲目变化后由 [_syncMv] 调起。
  Future<void> _syncMv() async {
    final MvController? mv = _mvController;
    final ProviderService? service = _providerService;
    final ProviderDescriptor? descriptor = _currentDescriptor;
    if (mv == null || service == null || descriptor == null) {
      return;
    }
    await mv.attach(
      service.gateway,
      providerSupportsMv: descriptor.capability('mv', fallback: false),
      providerSupportsMvVersions: descriptor.operation(
        'mvVersions',
        fallback: false,
      ),
    );
  }

  /// 收藏列（`modal == 'saved'`）当前列：1 = 喜欢、2 = 我的歌单；0 = 总览。
  /// 歌单表单（Qt `playlist-form`）的当前形态；null = 表单没开。
  PlaylistFormKind? _playlistFormKind;

  /// 正在重命名的歌单 id（create 时为空）。
  String _playlistFormId = '';

  /// 表单同帧错误文案（承接 PlaylistFormLayer 的 rejected 结果）。
  String _playlistFormStatus = '';

  int _savedLane = 1;

  /// 活跃页投影缓存（计划 Task 4 Step 4）。
  ///
  /// 滚动一次就是一次 `setState`，而「我的音乐」的行/格模型是从 controller 的大
  /// 列表逐条投影出来的。这里按**源列表对象 identity** 缓存，滚动帧直接复用上次
  /// 的不可变列表，不重跑投影循环。喜欢/歌单/gallery 各一份；gallery 的 lane 3
  /// （收藏歌单）与 lane 4（收藏专辑）动作串编码了不同 lane，**必须各一个实例**，
  /// 即使两边源列表都是同一个空常量。
  final IdentityProjectionCache<List<SirenSong>, List<PortraitLikesRow>>
      _likedRowCache =
      IdentityProjectionCache<List<SirenSong>, List<PortraitLikesRow>>();
  final IdentityProjectionCache<List<BasicLocalPlaylist>, List<PortraitPlaylistRow>>
      _playlistRowCache = IdentityProjectionCache<List<BasicLocalPlaylist>,
          List<PortraitPlaylistRow>>();
  final IdentityProjectionCache<List<BasicLocalPlaylist>,
      List<PortraitGalleryTile>> _collectedPlaylistTileCache =
      IdentityProjectionCache<List<BasicLocalPlaylist>, List<PortraitGalleryTile>>();
  final IdentityProjectionCache<List<SirenAlbum>, List<PortraitGalleryTile>>
      _albumTileCache =
      IdentityProjectionCache<List<SirenAlbum>, List<PortraitGalleryTile>>();

  /// 收藏列是否停在「我的音乐」总览（Qt `m_savedOverview`）。
  ///
  /// 初值与 Qt 一致：`saved` 动作打开的就是总览（`ResponsiveHudLayout.cpp:461-463`
  /// 只置 `m_savedOverview = true`），只有 `music:collection:<lane>` 才进具体列。
  bool _savedOverview = true;

  /// 「加入歌单」选择器的状态行（Qt 用按钮/状态行回话，见 `NativeHudMusic.cpp:490-520`）。
  String _playlistPickerNotice = '';

  /// 「我的音乐」总览页的滚动偏移（Qt `m_scroll`）。
  double _savedScroll = 0;

  /// 收藏列封面网格页（lane≥3 的「收藏歌单 / 收藏专辑」）的滚动量（网格单位）。
  ///
  /// 与 [_savedScroll] 分开记账：两者是两套几何（行窗口 68 一行 vs 卡片网格
  /// 169+55 一格），共用一份会在切换列时互相污染。
  double _galleryScroll = 0;

  /// 竖屏歌词页的滚动偏移（Qt `m_scroll` / `m_lyricScroll`）。
  ///
  /// **null = 跟随播放行**（Qt `m_followLyrics == true`）；用户拖动一次后才写成
  /// 具体值并停止跟随。进入歌词页时复位为 null（Qt 在 `newScope` 里复位）。
  double? _lyricsScroll;

  /// 发现页的当前 tab（Qt `m_discover->tab`；空串 = 还没选中过，首次打开取默认）。
  String _discoverTab = '';

  /// 发现页的滚动偏移（Qt `m_scroll`）。
  double _discoverScroll = 0;

  /// 发现页已载入的原始条目（与 [_discoverEntries] 同序，点行时按它开）。
  List<Map<String, Object?>> _discoverItems = const <Map<String, Object?>>[];
  List<PortraitDiscoverEntry> _discoverEntries =
      const <PortraitDiscoverEntry>[];
  String _discoverStatus = '';
  bool _discoverMore = false;
  bool _discoverLoading = false;
  int _discoverRawCount = 0;
  String _discoverCategory = '全部';
  String _discoverArea = '5';
  String _discoverLoadedTab = '';

  /// 分类页的分类名（Qt `MusicDiscover` 的 `categories`，来自 `discover` 返回的
  /// `category`）与新歌页的地区（`areas`）。都是插件给的真值，不在这里编造。
  List<String> _discoverCategories = const <String>[];
  List<String> _discoverAreas = const <String>[];

  /// 发现页快照：tab 表来自 descriptor 的 `discover.tabs`，`history` tab 用本地
  /// 播放历史（Qt 的 `mobile:history` 也走 `discover:tab:history`），其余 tab 在
  /// 没有网关数据时诚实给状态行。
  BasicDiscoverSnapshot _discoverSnapshot() {
    final ProviderDescriptor? descriptor = _currentDescriptor;
    final String tab = _discoverTab.isEmpty
        ? basicDiscoverInitialTab(descriptor)
        : _discoverTab;
    final bool history = tab == basicDiscoverHistoryTab;
    final List<PortraitDiscoverEntry> entries = history
        ? basicDiscoverHistoryEntries(controller.playHistory)
        : _discoverEntries;
    final String fallback = basicDiscoverStatus(
      descriptor: descriptor,
      tab: tab,
      entryCount: entries.length,
    );
    return BasicDiscoverSnapshot(
      tabs: basicDiscoverTabs(descriptor, selectedTab: tab),
      tab: tab,
      // 分类页给分类 chip、新歌页给地区 chip：Qt 的 `categoryPicker` 就是这两种
      // 过滤轴（`MusicDiscover.cpp` 的 `category` / `newSongArea`），选中项压琥珀。
      categoryPicker: tab == 'categories' && _discoverCategories.isNotEmpty,
      categories: <PortraitDiscoverChip>[
        for (final String name in _discoverCategories)
          PortraitDiscoverChip(
            label: name,
            action: '$basicDiscoverCategoryPrefix${Uri.encodeComponent(name)}',
            selected: name == _discoverCategory,
          ),
      ],
      tools: <PortraitDiscoverChip>[
        if (tab == 'new-songs')
          for (final String area in _discoverAreas)
            PortraitDiscoverChip(
              label: '地区 $area',
              action: '$basicDiscoverAreaPrefix$area',
              selected: area == _discoverArea,
            ),
      ],
      entries: entries,
      // 载入中的状态行优先（Qt `MusicDiscover::accept` 只在结束时写 status）。
      status: _discoverLoading
          ? '正在读取…'
          : (_discoverStatus.isNotEmpty ? _discoverStatus : fallback),
      more: !history && _discoverMore,
      loadingMore: _discoverLoading && entries.isNotEmpty,
      scroll: _discoverScroll,
    );
  }

  /// 拉一页发现页数据（Qt `MusicDiscover.cpp:52-88`）。
  ///
  /// `history` tab 走本地播放历史（Qt 同样如此），`daily`/`guess`/`artists`
  /// 在未登录时给登录提示（Qt `MusicDiscover.cpp:33-42` 的三条早退串）。
  Future<void> _loadDiscover({bool append = false}) async {
    final ProviderDescriptor? descriptor = _currentDescriptor;
    final ProviderGateway? gateway = _providerService?.gateway;
    final String tab = _discoverTab.isEmpty
        ? basicDiscoverInitialTab(descriptor)
        : _discoverTab;
    if (descriptor == null ||
        gateway == null ||
        tab.isEmpty ||
        tab == basicDiscoverHistoryTab) {
      return;
    }
    if (!descriptor.discoverEnabled) {
      setState(() => _discoverStatus = '${descriptor.name}不提供发现页');
      return;
    }
    final bool needsAccount =
        tab == 'daily' || tab == 'guess' || tab == 'artists';
    if (needsAccount && !(_loginController?.state.loggedIn ?? false)) {
      setState(() {
        _discoverEntries = const <PortraitDiscoverEntry>[];
        _discoverItems = const <Map<String, Object?>>[];
        _discoverMore = false;
        _discoverStatus = tab == 'artists' ? '登录后查看收藏歌手' : '登录后查看每日推荐';
      });
      return;
    }
    // 分类页的分类表是另一条操作（Qt `MusicDiscover::loadCategories` → api
    // `categories`）：`discover` 只回当前分类名。拿不到不算失败，chip 行空着即可。
    if (tab == 'categories' && _discoverCategories.isEmpty) {
      try {
        final List<String> names = await gateway.discoverCategories();
        if (names.isNotEmpty && mounted) {
          // 插件只列具体分类（netease 的 `/playlist/catlist` 没有「全部」），
          // 但当前分类默认就是「全部」，所以这里补一项让用户能退回全量。
          setState(() => _discoverCategories = <String>['全部', ...names]);
        }
      } on Object {
        // 分类表失败不影响列表本身。
      }
    }
    setState(() {
      _discoverLoading = true;
      if (!append) {
        _discoverStatus = '';
        _discoverMore = false;
        _discoverRawCount = 0;
      }
    });
    try {
      final Map<String, Object?> page = await gateway.discover(
        tab: tab,
        start: append ? _discoverRawCount : 0,
        category: _discoverCategory,
        area: _discoverArea,
      );
      if (!mounted) return;
      final List<Map<String, Object?>> rows = <Map<String, Object?>>[
        for (final Object? item
            in (page['items'] as List<Object?>? ?? const <Object?>[]))
          if (item is Map) item.cast<String, Object?>(),
      ];
      setState(() {
        _discoverItems = append
            ? <Map<String, Object?>>[..._discoverItems, ...rows]
            : rows;
        _discoverEntries = <PortraitDiscoverEntry>[
          for (int index = 0; index < _discoverItems.length; index += 1)
            PortraitDiscoverEntry(
              index: index,
              title: '${_discoverItems[index]['title'] ?? ''}',
              artist: '${_discoverItems[index]['artist'] ?? ''}',
              kind: '${_discoverItems[index]['kind'] ?? 'song'}',
              image: '${_discoverItems[index]['cover'] ?? ''}',
            ),
        ];
        _discoverRawCount = append
            ? _discoverRawCount + _intOf(page['rawCount'])
            : _intOf(page['rawCount']);
        _discoverMore = page['more'] == true;
        _discoverLoading = false;
        _discoverLoadedTab = tab;
        // 分类/地区是插件随页返回的（Qt `accept()` 里的 `page["category"]` /
        // `page["areas"]`），空页时保留上一次的列表，避免 chip 行闪没。
        final List<Object?>? categoryRows = page['category'] as List<Object?>?;
        if (categoryRows != null) {
          _discoverCategories = <String>[
            for (final Object? name in categoryRows)
              if ('$name'.isNotEmpty) '$name',
          ];
        }
        final List<Object?>? areaRows = page['areas'] as List<Object?>?;
        if (areaRows != null) {
          _discoverAreas = <String>[
            for (final Object? area in areaRows)
              if ('$area'.isNotEmpty) '$area',
          ];
        }
        _discoverStatus = _discoverItems.isEmpty
            ? '暂无内容'
            : '已载入 ${_discoverItems.length} 条';
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _discoverLoading = false;
        _discoverStatus = '$error'.replaceFirst('ProviderRequestError: ', '');
      });
    }
  }

  static int _intOf(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  /// 总览页的索引行（Qt `library()` 的 `for (lane = 1; lane < columns.size(); ++lane)`）。
  List<PortraitSavedOverviewRow> _savedOverviewRows() {
    final List<String> columns =
        _currentDescriptor?.columns ?? basicSirenColumns;
    return <PortraitSavedOverviewRow>[
      for (int lane = 1; lane < columns.length; lane += 1)
        PortraitSavedOverviewRow(
          title: columns[lane],
          subtitle: lane == 1 ? 'PERSONAL TRACKS' : 'COLLECTION ARCHIVE',
          action: '$basicCollectionActionPrefix$lane',
          icon: lane == 1 ? 'heart' : 'folder',
        ),
    ];
  }

  /// 喜欢列的行（真数据：控制器里 likedIDs 解析出的曲目，空 = 还没读到）。
  ///
  /// 源列表按对象 identity 走 [_likedRowCache]：滚动 setState 时源列表没换对象
  /// 就复用上次的不可变投影，不重跑逐曲映射。
  List<PortraitLikesRow> _likedRows() {
    // 插件平台读服务端收藏（`refreshServerLiked` 拉回来的行），本地平台读本机集合。
    final List<SirenSong> songs = controller.remoteSearchActive
        ? controller.serverLikedSongs
        : controller.likedSongs;
    return _likedRowCache.project(
      songs,
      (List<SirenSong> rows) => List<PortraitLikesRow>.unmodifiable(<PortraitLikesRow>[
        for (final SirenSong song in rows)
          (
            song.title,
            song.artist,
            song.durationMs > 0 ? _mmss(song.durationMs.round()) : '',
          ),
      ]),
    );
  }

  /// 我的歌单列的行（真数据：本机集合存储里的歌单）。
  ///
  /// 源列表按对象 identity 走 [_playlistRowCache]，理由同 [_likedRows]。
  List<PortraitPlaylistRow> _playlistRows() {
    // 插件平台的歌单来自服务端 `userPlaylists(uid)`（Qt lane 2 的 lists[2]），
    // 塞壬/本地平台才读本机集合。
    final List<BasicLocalPlaylist> playlists = controller.remoteSearchActive
        ? controller.serverPlaylists
        : controller.localPlaylists;
    return _playlistRowCache.project(
      playlists,
      (List<BasicLocalPlaylist> rows) =>
          List<PortraitPlaylistRow>.unmodifiable(<PortraitPlaylistRow>[
        for (final BasicLocalPlaylist playlist in rows)
          PortraitPlaylistRow(
            id: playlist.id,
            title: playlist.title,
            trackCount: playlist.trackCount,
          ),
      ]),
    );
  }

  /// 收藏列（lane≥3）的封面网格卡片。
  ///
  /// Qt `library()` 的 gallery 分支按 `entries[0].value.kind != "song"` 走网格：
  /// lane 3 是「收藏歌单」（服务端 `userPlaylists` 里不是自己的那些，`kind ==
  /// "playlist"`），lane 4 是「收藏专辑」（`likedAlbums`，`kind == "album"`）。
  /// 卡片动作写成 `music:result:<lane>:<index>`，与 Qt `MusicData::item` 的
  /// `entry["action"]` 同形，`_openResult` 按 lane 分派。
  ///
  /// lane 3/4 各用一份 identity 缓存（动作串编码了 lane，不能共用一次投影）。
  List<PortraitGalleryTile> _savedGalleryTiles() {
    final BasicViewState state = controller.state;
    if (_savedLane == 3) {
      final List<BasicLocalPlaylist> rows = controller.remoteSearchActive
          ? controller.serverCollectedPlaylists
          : controller.localPlaylists;
      return _collectedPlaylistTileCache.project(
        rows,
        (List<BasicLocalPlaylist> source) =>
            List<PortraitGalleryTile>.unmodifiable(<PortraitGalleryTile>[
          for (int index = 0; index < source.length; index += 1)
            PortraitGalleryTile(
              title: source[index].title.isEmpty ? '未命名歌单' : source[index].title,
              subtitle: source[index].trackCount > 0
                  ? '${source[index].trackCount} 首'
                  : '歌单',
              cover: source[index].cover,
              action: 'music:result:3:$index',
              isPlaylist: true,
              playAction: 'mobile:play-collection:3:$index',
            ),
        ]),
      );
    }
    if (_savedLane == 4) {
      final List<SirenAlbum> rows = controller.remoteSearchActive
          ? controller.serverAlbums
          : state.albums;
      return _albumTileCache.project(
        rows,
        (List<SirenAlbum> source) =>
            List<PortraitGalleryTile>.unmodifiable(<PortraitGalleryTile>[
          for (int index = 0; index < source.length; index += 1)
            PortraitGalleryTile(
              title: source[index].name.isEmpty ? '未命名专辑' : source[index].name,
              subtitle: source[index].artist,
              cover: source[index].cover,
              action: 'music:result:4:$index',
            ),
        ]),
      );
    }
    return const <PortraitGalleryTile>[];
  }

  /// 收藏列的状态/空态文案（Qt `library()` 空分支的 `s["status"]`）。
  String _savedNotice() {
    if (controller.state.loading) {
      return '正在读取…';
    }
    // 空态文案按列走（Qt `library()` 的 `s["status"]`）：服务端两列（收藏歌单 /
    // 收藏专辑）与本地两列（我的歌单 / 全部歌曲 / 全部专辑）不是同一句话。
    if (_savedLane == 2) {
      final bool empty = controller.remoteSearchActive
          ? controller.serverPlaylists.isEmpty
          : controller.localPlaylists.isEmpty;
      return empty
          ? (controller.remoteSearchActive ? '暂无歌单' : '暂无本地歌单')
          : '';
    }
    if (_savedLane == 3) {
      final bool empty = controller.remoteSearchActive
          ? controller.serverCollectedPlaylists.isEmpty
          : controller.localPlaylists.isEmpty;
      return empty
          ? basicLaneEmptyNotice(3, remote: controller.remoteSearchActive)
          : '';
    }
    if (_savedLane == 4) {
      final bool empty = controller.remoteSearchActive
          ? controller.serverAlbums.isEmpty
          : controller.state.albums.isEmpty;
      return empty
          ? basicLaneEmptyNotice(4, remote: controller.remoteSearchActive)
          : '';
    }
    final List<SirenSong> likes = controller.remoteSearchActive
        ? controller.serverLikedSongs
        : controller.likedSongs;
    return likes.isEmpty ? '暂无喜欢的歌曲' : '';
  }

  /// 选择器里可选的歌单（Qt `music.lists[2]`，与「我的歌单」列同一份真值）。
  ///
  /// 插件平台的 `lists[2]` 来自服务端 `userPlaylists(uid)`（`MusicLibrary.cpp:1030-1070`
  /// 把 owned 合并进 `lists[2]`），塞壬/本地才读本机集合。旧实现恒读
  /// `localPlaylists`，netease 下永远显示「还没有本地歌单」。
  List<(String, String, int)> _pickerPlaylists() => <(String, String, int)>[
    for (final BasicLocalPlaylist playlist
        in controller.remoteSearchActive
            ? controller.serverPlaylists
            : controller.localPlaylists)
      (playlist.id, playlist.title, playlist.trackCount),
  ];

  String _mmss(int ms) {
    final int seconds = ms ~/ 1000;
    return '${(seconds ~/ 60).toString().padLeft(2, '0')}:'
        '${(seconds % 60).toString().padLeft(2, '0')}';
  }

  /// 歌手页 / 歌曲百科 / 专辑信息的数据包：三者的真值都在 controller 里，
  /// `BasicViewState` 不承载它们，所以在这里装箱一次交给 HUD（见 [BasicAuxPages]）。
  BasicAuxPages _auxPages() {
    BasicArtistPageModel? artist;
    if (controller.artistPageActive) {
      final List<SirenSong> songs = controller.artistSongs;
      final String currentId = controller.state.song?.id ?? '';
      artist = BasicArtistPageModel(
        name: controller.artistName,
        cover: controller.artistCover,
        tab: controller.artistTab,
        tracks: <PortraitArtistRow>[
          for (int index = 0; index < songs.length; index++)
            (
              title: songs[index].title,
              artist: songs[index].artist,
              stamp: _mmss(songs[index].durationMs.round()),
              action: 'music:index:$index',
            ),
        ],
        albums: <PortraitArtistRow>[
          for (int index = 0; index < controller.artistAlbums.length; index++)
            (
              title: controller.artistAlbums[index].name,
              artist: controller.artistAlbums[index].artist,
              stamp: '${controller.artistAlbums[index].songCount} 首',
              action: 'music:artist-album:$index',
            ),
        ],
        status: controller.state.status,
        loading: controller.state.loading,
        selectedIndex: currentId.isEmpty
            ? -1
            : songs.indexWhere((SirenSong song) => song.id == currentId),
      );
    }
    BasicWikiPageModel? wiki;
    if (controller.wikiActive) {
      final SirenSong? song = controller.state.song;
      wiki = BasicWikiPageModel(
        title: song?.title ?? '',
        artist: song?.artist ?? '',
        cover: song?.cover ?? '',
        lines: controller.wikiLines,
        status: controller.wikiStatus,
        loading: controller.wikiLoading,
      );
    }
    BasicAlbumInfoPageModel? albumInfo;
    if (controller.albumInfoActive) {
      final List<SirenSong> songs = controller.albumInfoSongs;
      final String currentId = controller.state.song?.id ?? '';
      albumInfo = BasicAlbumInfoPageModel(
        title: controller.albumInfoTitle,
        artist: controller.albumInfoArtist,
        cover: controller.albumInfoCover,
        date: controller.albumInfoDate,
        description: controller.albumInfoDescription,
        trackCount: controller.albumInfoTrackCount,
        songs: <PortraitAlbumInfoRow>[
          for (int index = 0; index < songs.length; index++)
            (
              title: songs[index].title,
              artist: songs[index].artist,
              stamp: _mmss(songs[index].durationMs.round()),
              action: 'music:album-track:$index',
            ),
        ],
        status: controller.albumInfoStatus,
        loading: controller.albumInfoLoading,
        selectedIndex: currentId.isEmpty
            ? -1
            : songs.indexWhere((SirenSong song) => song.id == currentId),
      );
    }
    return BasicAuxPages(artist: artist, wiki: wiki, albumInfo: albumInfo);
  }

  PortraitCommentsModel? _commentsModel() {
    final CommentController? controller = _commentController;
    if (controller == null) {
      return null;
    }
    return portraitCommentsModelOf(
      controller.state,
      sourceName: _currentDescriptor?.name ?? '',
      providerId: _providerId,
      providerName: _currentDescriptor?.name ?? '',
    );
  }

  /// 当前平台的 descriptor（平台页/登录页共读）。
  ProviderDescriptor? get _currentDescriptor {
    for (final ProviderDescriptor descriptor in _providers) {
      if (descriptor.id == _providerId) {
        return descriptor;
      }
    }
    return null;
  }

  /// 打开登录页：先 [LoginController.open] 装载 descriptor + 网关，
  /// 再按 Qt `NativeHudMusic.cpp:405-437` 的顺序在扫码方式上自动 [LoginController.start]。
  Future<void> _openLogin() async {
    final ProviderDescriptor? descriptor = _currentDescriptor;
    final ProviderService? service = _providerService;
    if (descriptor == null || service == null) {
      _setNotice('尚未装载音乐平台，无法登录');
      return;
    }
    // Qt `Qt/src/MusicMutation.cpp` 对 siren/local 早退禁止登入（`capabilities.login`
    // 为 false 的平台压根没有登录流程）：不能靠「面板画出来但没有方式」蒙混。
    if (!descriptor.capability('login', fallback: false)) {
      _setNotice('${descriptor.name}不支持账号登录');
      return;
    }
    final LoginController? login = _loginController;
    if (login == null) {
      _setNotice('登录功能尚未接入');
      return;
    }
    _setModal('login');
    // 打开面板这一刻已经有的账号不算「刚登录成功」：已登录时登录页展示的是已登录
    // 卡片（`portrait_pages_login.dart` 的 `_paintLoggedIn`），不该被立刻关掉。
    _loginSettledAccountId = login.state.accountId;
    await login.open(descriptor, service.gateway);
    if (!mounted) {
      return;
    }
    // Qt：默认方式若是扫码，打开面板后立即 start()（先生成二维码）。
    if (login.state.methodId.isNotEmpty && !login.state.loggedIn) {
      await login.start();
    }
  }

  /// 退出登录（Qt `MusicAccount::logout`，Qt/src/MusicAccount.cpp:670-717）。
  ///
  /// 三层都要断，缺一层就会出现「设置页说已退出、下个页面还是登录态」：
  /// 1. 会话层：`LoginController.logout()` 清账号串 + status「已退出登录」；
  /// 2. 凭据层：插件网关把 cookie 罐清空并回调宿主落盘（否则冷启又认得出已登录）；
  /// 3. 数据层：曲库的收藏列/历史/目录/详情全部归零（Qt 的 `clearLanes`/`clearMusic`）。
  /// 播放不在这里停：Qt 的 `stopPlayback` 是 UI 侧动作，退出账号不打断正在听的歌。
  Future<void> _logoutAccount() async {
    final LoginController? login = _loginController;
    if (login == null) {
      _setNotice('当前平台没有登录会话');
      return;
    }
    if (!login.state.loggedIn && login.state.accountId.isEmpty) {
      _setNotice('当前平台尚未登录');
      return;
    }
    _setModal('');
    // 本地凭据先断：插件网关自己会清内存罐并通过 onCookies 回写偏好，
    // 这里再显式写一次空串，保证偏好文件里不会留上一轮的会话。
    widget.playerPreferences.write('plugin-cookies-$_providerId', '');
    await login.logout();
    if (!mounted) {
      return;
    }
    controller.logoutAccount();
    setState(() {
      // 收藏列回总览第一列（Qt `clearLanes` 后 `musicCollection` 退回 1）。
      _savedLane = 1;
      _savedOverview = true;
      _savedScroll = 0;
      _galleryScroll = 0;
      _commentsScroll = 0;
      _resultScroll = 0;
      _discoverScroll = 0;
      _mvScroll = 0;
      _playlistPickerNotice = '';
    });
    _setNotice('已退出登录');
  }

  void _onStartupStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      if (mounted) {
        setState(() {});
      }
    }
  }

  /// 装载真值：读完偏好后把**真实生效**的效果接到 controller / 场景上。
  ///
  /// 这条链是"持久化 -> 效果"的唯一入口，因此重启 App 后配色、自动播放、
  /// 单曲播放语义、画面遮罩都从这里恢复，不是只记住开关样子。
  Future<void> _loadSettings() async {
    // 启动护栏先于偏好加载：上一次带着某套抗锯齿 / 图形后端没走完的话，这里已经
    // 把它们静默改回默认，[_settings.load] 读到的就是改过的值（不改任何用户可见文案）。
    try {
      await _renderGuard.resolveFallbackOnStartup();
    } on Object {
      // 护栏失败只意味着没有回退，不阻断偏好链。
    }
    try {
      await _settings.load();
    } on Object {
      // 读偏好失败不阻断启动：运行时自己退到默认值，面板照常可打开。
    }
    // 播放器的窄偏好与设置页共用 `panel/` 键空间：先把已存值灌进同步镜像，
    // 再让播放器按白名单回填模式（play-history 的 JSON 历史同理）。
    widget.playerPreferences.seed(_settings.raw);
    controller.resyncPreferences();
    if (!mounted) {
      return;
    }
    _applySettingsEffects(replayStartup: true);
    // 首启把空偏好补成 "off"（Qt/src/NativeApplication.cpp:69-71）：本次已经播了 boot，
    // 之后开屏不再强制显示，直到用户自己在设置里打开。
    unawaited(_settings.settleFirstLaunchStartupPreference());
    setState(() {});
  }

  /// 场景平台视图建成（Qt 的 `main()` 已跑完、首个快照已下发）：这一轮带着当前
  /// 后端 / 抗锯齿跑起来了 ⇒ 落 clean 并清掉启动标记。失败只吞掉，不阻断渲染链。
  void _onSceneCreated(int viewId) {
    if (_renderGuardCleared) {
      return;
    }
    _renderGuardCleared = true;
    unawaited(_renderGuard.commitLaunchClean());
  }

  void _applySettingsEffects({bool replayStartup = false}) {
    controller.setDark(_settings.dark);
    controller.setDetailAutoplay(_settings.detailAutoplay);
    controller.setSinglePlayAppend(_settings.singlePlayAppend);
    _archiveMaskStrength = _settings.archiveMaskStrength.toDouble();
    // Qt/src/NativeApplication.cpp:62-71：首启（偏好为空）也会播一次 boot，之后
    // 才把空偏好补成 "off"；用户显式关掉之后不再强制开屏。
    _startupEnabled =
        _settings.startupAnimation || _settings.startupAnimationNeverConfigured;
    if (replayStartup && _startupEnabled) {
      _replayStartup();
    }
  }

  /// 重新进入 boot：显示真实初始化页面（Qt 的 `hud.action("replay")`，
  /// NativeHudController.cpp:698 → `m_scene.mode("boot")`）。
  void _replayStartup() {
    if (!mounted) {
      return;
    }
    _startup.value = 0;
    _startupPageOpen = true;
    setState(() {});
  }

  /// 初始化页面交割（35s 到点，或用户点 ENTER SYSTEM / 跳过）：收起整页，
  /// 然后播那一小段舞台上升淡出（保留原有 1200ms 手感，作为 boot 页退出后的落位）。
  void _finishStartupPage() {
    if (!_startupPageOpen) {
      return;
    }
    setState(() => _startupPageOpen = false);
    if (_startupEnabled) {
      _startup.forward(from: 0);
    } else {
      // 手动重放（偏好本来是关的）也要把幕布收干净：_startup.value 停在 0 且没有
      // 动画在跑时，[_startupCurtain] 会按 t=0 画一整块黑幕，界面就再也回不来了。
      _startup.value = 1;
    }
  }

  // ── 封面查看器（req3：详情页「查看封面 ↗」的真实归属）──────────────────────────

  /// 打开查看器：真实选中条目的封面/展厅由 Qt 的 NativeViewer 渲染
  /// （NativeSceneInput.cpp:241-243 openViewer），Flutter 只负责命令与 HUD。
  ///
  /// `resumeMode` 记的是打开时的场景模式：关掉后回到先前那个相位（详情/资料库），
  /// 选中、滚动、队列一概不动（本方法不碰 controller）。
  void _openCoverViewer() {
    if (_coverViewer != null) {
      return;
    }
    final ViewerState viewer = ViewerState(
      resumeMode: qtSceneModeOf(controller.state),
    );
    // ready 在 Flutter 侧只能是"HUD 按 Qt 版式画全"的意思：Qt 的 m_ready 取决于
    // archive-assembly.json 网格是否装载成功（NativeViewer::open 里 m_ready = !m_meshes.isEmpty()），
    // 而 Flutter→Qt 只有 state/pointer/wheel 三条单向通道，拿不到这个布尔值。
    // 真正的门禁仍在 Qt：viewerAction 在 !m_ready 时直接返回（NativeViewer.cpp:108-120），
    // 所以网格缺失时按 clear/frosted/reset 只是这里高亮、Qt 不动，不会画出假状态。
    viewer.open(_viewerTime, ready: true);
    _coverViewer = viewer;
    _sendCoverViewerCommand('open');
    _viewerTicker ??= createTicker(_onViewerTick);
    _viewerTickBase = null;
    if (!_viewerTicker!.isActive) {
      _viewerTicker!.start();
    }
    setState(() {});
  }

  /// 关闭查看器：先走 NativeViewer 的 close 语义（transition=closing，0.22s 后
  /// 真正落地），动画结束由 [_onViewerTick] 收尾。Qt 侧同一份状态自己也在跑。
  void _requestCloseCoverViewer() {
    final ViewerState? viewer = _coverViewer;
    if (viewer == null || viewer.isClosing) {
      return;
    }
    viewer.act(ViewerAction.close, _viewerTime);
    _sendCoverViewerCommand('close');
    setState(() {});
  }

  void _finishCoverViewer() {
    _viewerTicker?.stop();
    _viewerTickBase = null;
    if (!mounted) {
      return;
    }
    setState(() => _coverViewer = null);
  }

  /// 逐帧推进查看器时钟（Qt NativeViewer::update 的对应物）。
  void _onViewerTick(Duration elapsed) {
    final ViewerState? viewer = _coverViewer;
    if (viewer == null) {
      return;
    }
    final Duration? base = _viewerTickBase;
    _viewerTickBase = elapsed;
    if (base != null) {
      final double delta =
          (elapsed - base).inMicroseconds / Duration.microsecondsPerSecond;
      if (delta > 0) {
        _viewerTime += delta;
      }
    }
    final ViewerCloseOutcome? outcome = viewer.update(_viewerTime);
    if (outcome != null) {
      _finishCoverViewer();
      return;
    }
    // 只有还在过渡/弹簧未收敛时才重建：查看器完全打开后 HUD 是静止的，
    // 每帧 setState 会把整个外壳（含 PlatformView 的父链）都刷一遍，白耗。
    final bool animating =
        viewer.isClosing ||
        viewer.transition != ViewerTransition.open ||
        viewer.resetting ||
        (viewer.clarity - viewer.targetClarity).abs() > 0.001 ||
        (viewer.spread - viewer.targetSpread).abs() > 0.001;
    if (animating) {
      setState(() {});
    }
  }

  /// 下一条查看器命令（seq 单调，Qt 侧按 seq 去重后执行一次）。
  void _sendCoverViewerCommand(String action) {
    _viewerCommandSeq += 1;
    _viewerCommand = action;
    if (mounted) {
      setState(() {});
    }
  }

  /// 查看器 HUD 的命中断言：Qt 的 viewer 页只有 6 个按钮，动作语义逐条对应
  /// NativeHudController.cpp 的路由（'music:cover-front' 走 coverFront，其余走
  /// NativeViewer::action）。HUD 的命中串本身就是动作串，这里不再造第二套。
  void _onCoverViewerAction(String action) {
    final ViewerState? viewer = _coverViewer;
    if (viewer == null) {
      return;
    }
    if (action == 'viewer:close') {
      _requestCloseCoverViewer();
      return;
    }
    if (action == 'music:cover-front') {
      // NativeViewer::coverFront 没有 m_open / m_ready 门禁（NativeViewer.cpp:99-107）。
      _sendCoverViewerCommand('cover-front');
      return;
    }
    final ViewerAction? parsed = ViewerAction.fromWire(
      action.replaceFirst('viewer:', ''),
    );
    if (parsed == null) {
      return;
    }
    // 本地镜像与 Qt 走同一份仲裁：ready/closing 时 Qt 也会忽略，两边不会各说各话。
    viewer.act(parsed, _viewerTime);
    _sendCoverViewerCommand(parsed.wire);
    setState(() {});
  }

  /// 查看器 HUD 状态：条目取**当前选中曲目**（其次专辑）——与 Qt 读 m_music->current
  /// 同一份真值；没有选中就传 null，viewer 页按 NativeHudDetail.cpp:514-516 早退。
  ViewerHudState _viewerHudState(BasicViewState state, ViewerState viewer) {
    final SirenSong? song = state.song;
    if (song != null) {
      return basicViewerHudState(
        viewer: viewer,
        dark: state.dark,
        id: song.id,
        title: song.title,
      );
    }
    final SirenAlbum? album = state.album;
    return basicViewerHudState(
      viewer: viewer,
      dark: state.dark,
      id: album?.id,
      title: album?.name,
    );
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    _viewerTicker?.dispose();
    _startup.dispose();
    _hudFocusNode.dispose();
    // 面板滚动偏移是本次运行内跨开关复用的 notifier；State 自己持有，自己负责关掉。
    _settingsScroll.dispose();
    _settingsScrollMaximum.dispose();
    _plugins.removeListener(_onPluginsChanged);
    _plugins.dispose();
    // 方法 tearoff 每次取值都是新对象，`identical` 恒为 false；用 `==`
    // （Dart 对同一实例同一方法的 tearoff 定义了相等语义）才能正确摘掉回执。
    if (QtSceneScrollRouter.instance.handler == _onShellSceneScroll) {
      QtSceneScrollRouter.instance.handler = null;
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _BasicShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 重试装载会换一份 resources：失败项跟着换，不能让旧横幅留在屏幕上。
    if (!identical(oldWidget.resources, widget.resources)) {
      _resourceNotice = _resourceFailuresNotice(widget.resources);
    }
  }

  /// 部分失败 → 可见文案；零失败 → null（正常不出横幅）。
  ///
  /// 前 [maxShown] 项逐条列出，其余只报总数：横幅是提示，不是日志页，
  /// 但也不许把失败数藏起来（总数照报）。
  static String? _resourceFailuresNotice(BasicHudResources resources) {
    const int maxShown = 4;
    final List<String> failures = resources.failures;
    if (failures.isEmpty) {
      return null;
    }
    final String head = failures.take(maxShown).join('；');
    final String more = failures.length > maxShown
        ? '；…共 ${failures.length} 项'
        : '';
    return basicResourceFailurePrefix + head + more;
  }

  @override
  Widget build(BuildContext context) {
    final String? actionNotice = _actionNotice;
    final String? resourceNotice = _resourceNotice;
    return Scaffold(
      // 系统栏区域铺应用自己的纸色，不是黑边或灰 scrim。
      // 这里只是首帧底色，真正的纸色由下面第一个子层按明暗实时铺满整窗。
      backgroundColor: const Color(0xFF131C18),
      // 输入法不避让（真人要求 m01988）：弹出键盘不许把舞台/3D 视图顶上去，
      // 也不许缩窗。Manifest 的 windowSoftInputMode 同步是 adjustNothing，
      // 两侧一致才不会出现"Flutter 留白 + 原生窗口被压缩"的混搭。
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 系统栏图标明暗跟随主题：透明系统栏上，浅色纸面要深色图标，深色纸面要浅色图标。
          // 放在 body 最外层（整窗覆盖），任何页面/弹层都不需要再各自声明。
          AnnotatedRegion<SystemUiOverlayStyle>(
            value: controller.state.dark
                ? SystemUiOverlayStyle.light.copyWith(
                    statusBarColor: const Color(0x00000000),
                    systemNavigationBarColor: const Color(0x00000000),
                    systemNavigationBarDividerColor: const Color(0x00000000),
                    systemNavigationBarContrastEnforced: false,
                  )
                : SystemUiOverlayStyle.dark.copyWith(
                    statusBarColor: const Color(0x00000000),
                    systemNavigationBarColor: const Color(0x00000000),
                    systemNavigationBarDividerColor: const Color(0x00000000),
                    systemNavigationBarContrastEnforced: false,
                  ),
            child: const SizedBox.expand(),
          ),
          // 整窗纸色：系统栏（状态栏 / 手势条）是透明的，透过来看见的就是这一层。
          // 必须是 ListeneableBuilder 而不是 Scaffold 的 backgroundColor——后者只在
          // 外壳重建时求值一次，明暗主题切换后系统栏区域会停在旧色上。
          ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? child) => ColoredBox(
              color: controller.state.dark
                  ? const Color(0xFF131C18)
                  : const Color(0xFFEEECE4),
            ),
          ),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double width = constraints.maxWidth;
              final double height = constraints.maxHeight;
              if (!(width > 0) || !(height > 0)) {
                return ColoredBox(
                  color: controller.state.dark
                      ? const Color(0xFF131C18)
                      : const Color(0xFFEEECE4),
                );
              }
              final bool portrait =
                  classifyOrientation(
                    logicalWidth: width,
                    logicalHeight: height,
                  ) ==
                  OrientationKind.portrait;
              return ListenableBuilder(
                listenable: controller,
                builder: (BuildContext context, Widget? child) {
                  final BasicViewState state = controller.state;
                  // 横屏：几何体每帧现造一份，绘制 / 命中 / 输入层共用这一个实例。
                  final StageGeometry? landscape = portrait
                      ? null
                      : StageGeometry.landscape(
                          logicalWidth: width,
                          logicalHeight: height,
                        );
                  // 横屏的系统栏「显示但透明」，手势条占掉窗口底部一条；
                  // 舞台保持 Qt 的 1080 高，整棵 HUD 按这个量上移（竖屏不用）。
                  final EdgeInsets systemSafe = MediaQuery.paddingOf(context);
                  final Widget surface;
                  if (portrait) {
                    // 竖屏由 PortraitStage 注入唯一的 StageGeometry/HudStage 作用域；
                    // 输入层必须挂在窗口级（见 _textInput），所以这里只接管那份引用。
                    surface = _popScope(
                      state,
                      PortraitStage(
                        child: Builder(
                          builder: (BuildContext inner) {
                            _adoptPortraitGeometry(
                              StageGeometryScope.of(inner),
                            );
                            return _surface(state);
                          },
                        ),
                      ),
                    );
                  } else {
                    // 横屏沿用 Qt 的全窗口高（Main.qml），舞台高必须是 1080。
                    // 收成 `(height - safe.bottom) / scale` 会把播放条顶线从 984 上移到 973.2，
                    // 页脚被切成半截；正确做法是保持 1080、整棵 HUD 按安全区上移。
                    final double stageScale = height / 1080.0;
                    surface = _popScope(
                      state,
                      _surface(
                        state,
                        geometry: landscape,
                        stage: HudStage(
                          scale: stageScale,
                          width: width / stageScale,
                          height: 1080,
                        ),
                      ),
                    );
                  }
                  final Widget? input = _textInput(
                    state,
                    geometry: portrait ? _portraitGeometry : landscape,
                    portrait: portrait,
                  );
                  final Widget hudStack = Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      // HUD 子树持一个焦点节点：输入层收起时焦点回到这里
                      // （Overlay.qml:546 inputLayer.forceActiveFocus 的对应物）。
                      // 语义仍由 HUD 自己的 a11y 层产出（lib/hud/a11y），这里不加语义节点，
                      // 免得给 HUD 根多插一层 focusable 打断既有语义树。
                      Focus(
                        focusNode: _hudFocusNode,
                        includeSemantics: false,
                        onKeyEvent: _onHudKeyEvent,
                        child: surface,
                      ),
                      if (input != null) Positioned.fill(child: input),
                    ],
                  );
                  if (portrait) {
                    return hudStack;
                  }
                  // 横屏舞台保持 1080 高，整棵 HUD 连输入层一起上移底部安全区；
                  // 绘制与命中共用这一层 Transform（命中按逆矩阵换算）。
                  return Transform.translate(
                    offset: Offset(0, -systemSafe.bottom),
                    child: hudStack,
                  );
                },
              );
            },
          ),
          if (actionNotice != null || resourceNotice != null)
            Positioned(
              left: 0,
              right: 0,
              // 贴在播放条（品牌头 + 播放行）之上，不盖住播放控件。
              // 横屏 HUD 整体上移了底部安全区（见 LayoutBuilder 里的 Transform），
              // 反馈条跟着上移同一量，否则会压住播放条的品牌头。
              bottom: playerBarHeaderHeight +
                  playerBarRowHeight +
                  8 +
                  (classifyOrientation(
                                logicalWidth: MediaQuery.sizeOf(context).width,
                                logicalHeight: MediaQuery.sizeOf(context).height,
                              ) ==
                          OrientationKind.portrait
                      ? 0.0
                      : MediaQuery.paddingOf(context).bottom),
              // 反馈条不吃命中：HUD 的热区照旧按原坐标工作。
              child: IgnorePointer(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (actionNotice != null) _BasicNotice(text: actionNotice),
                    if (resourceNotice != null)
                      _BasicNotice(text: resourceNotice),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _surface(
    BasicViewState state, {
    StageGeometry? geometry,
    HudStage? stage,
  }) {
    // 竖屏窗口底部安全区（状态栏/手势条/三键栏）。画布高度已经扣过它，HUD 的
    // 播放条与底栏不能再按设计稿 34 网格留一遍，否则整块被顶高一个导航栏
    final double safeBottomLogical = MediaQuery.paddingOf(context).bottom;
    // 列的显示名沉着在「当前平台 manifest 的 library.columns」上（Qt
    // `registry.columns(provider)`）：收藏列页头与封面网格 chip 都读它。
    final List<String> columns =
        _currentDescriptor?.columns ?? basicSirenColumns;
    // 封面查看器开着：Qt 侧只画 viewer 页（NativeHud.cpp:267-268），详情页的 HUD
    // 不能再画一份，所以整屏换成查看器那一支。3D 场景层仍是同一个 PlatformView
    // （_sceneKey 不变 → element 被移动而非重建，QQuickView 不重启）。
    final ViewerState? coverViewer = _coverViewer;
    if (coverViewer != null) {
      return _coverViewerSurface(
        state,
        coverViewer,
        geometry: geometry,
        stage: stage,
      );
    }
    // 「我的音乐」只投影**当前真正上屏的那一列**（计划 Task 4 Step 4）。
    //
    // 拖动一次就是一次 setState；若三列都无条件投影，每帧都会把整份大列表映射
    // 一遍（identity 缓存只能救「源列表没换对象」这一种情形，救不了没上屏的列）。
    // 总览与别的弹层一律给空表：宿主仍按原字段名接收，形状与动作串格式不变。
    final bool savedActive = _modal == 'saved';
    final bool likesActive =
        savedActive && !_savedOverview && _savedLane == 1;
    final bool playlistsActive =
        savedActive && !_savedOverview && _savedLane == 2;
    final bool galleryActive =
        savedActive && !_savedOverview && _savedLane >= 3;
    final List<PortraitLikesRow> likedRows =
        likesActive ? _likedRows() : const <PortraitLikesRow>[];
    final List<PortraitPlaylistRow> playlistRows =
        playlistsActive ? _playlistRows() : const <PortraitPlaylistRow>[];
    final List<PortraitGalleryTile> savedGalleryTiles =
        galleryActive ? _savedGalleryTiles() : const <PortraitGalleryTile>[];
    final Widget hud = BasicHudSurface(
      state: state,
      ports: widget.resources.ports,
      onAction: _onAction,
      onFieldTap: _onFieldTap,
      onFields: (Map<String, Rect> fields) => _frameFields = fields,
      trackListMode: _trackListMode,
      onTrackListModeChanged: (bool value) {
        if (!mounted) return;
        setState(() => _trackListMode = value);
      },
      // 场景层的身份键在 App 状态里（不在 surface 里）：横竖屏会换掉 surface 的
      // 父链（PortraitStage ↔ 直挂 Stack），只有把 key 抬到上层，PlatformView 的
      // element 才能被移动而非重建。
      sceneKey: _sceneKey,
      // 渲染参数投影：disc/mask 逐帧生效；渲染分辨率、AA 模式/倍率、MSAA、超采样
      // 在 Android 上是"写进 Qt 的 panel/* 偏好 + 当场 qputenv"，渲染器每帧读环境变量、
      // 下一帧就重建目标（Qt/src/EmbeddedSceneHost.cpp 设置块）；只有图形后端与
      // 垂直同步仍要下次进程启动（main.cpp 里在 main() 决定）。
      sceneSettings: _sceneSettings(portrait: geometry == null),
      onSceneCreated: _onSceneCreated,
      // 曲目列手指拖动的落点（条目单位）：只**选中**落到的那一项，
      // 不播放、不换队列（Qt/src/MusicLibrary.cpp:616-643 open=false 的选中语义）。
      // 拖动过程的插值在 surface 内部完成，这里只接结束时的那一次提交。
      onLibraryScroll: (double position) =>
          unawaited(controller.commitLibraryScroll(position)),
      // 用户 P0 #1 的列表→3D 那半：拖动**中途**每次位置变化都推进同一个窗口真值，
      // snapshot 的 pos 因此每帧变化，Qt 侧 projectArchiveScroll 让原 3D 窗口跟着滚，
      // 不必等松手（松手仍由 onLibraryScroll 落行选中）。
      onLibraryScrollUpdate: controller.updateLibraryScroll,
      // 弹层面板的拖动：横屏队列按整行改 `_queueOffset`，竖屏队列按画布网格改
      // `_queueScroll`（Qt compact 的 `m_scroll`），评论按像素改 `_commentsScroll`。
      onQueueOffsetChanged: (int value) {
        if (!mounted) {
          return;
        }
        setState(() => _queueOffset = value);
      },
      onQueueScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _queueScroll = value);
      },
      onCommentsScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _commentsScroll = value);
      },
      geometry: geometry,
      stage: stage,
      archiveMaskStrength: _archiveMaskStrength,
      // 竖屏排版按弹层选页（检索页/设置/插件/播放队列）；横屏只有 'queue'
      // 会在同一帧里叠一层队列面板。
      modal: _modal,
      // 队列面板的首行下标与竖屏滚动量：只有打开队列时才看这两项，
      // 其它弹层下 HUD 不会读它们，所以不必逐帧清空。
      queueOffset: _queueOffset,
      queueScroll: _queueScroll,
      queueModesExpanded: _queueModesExpanded,
      // 插件页的数据快照与详情（HUD 只画 chrome，内容在 widget 层）。
      plugins: _plugins.snapshot(),
      pluginDetail: _pluginDetailManifest(),
      pluginDetailEnabled: _pluginDetailEnabled,
      pluginDetailUserInstalled: _pluginDetailUserInstalled,
      pluginDetailCanRollback: _pluginDetailCanRollback,
      pluginMessage: _plugins.snapshot().message,
      // 竖屏详情/歌词页的「歌曲操作」面板（Qt `m_songOptionsExpanded`）。
      songOptionsExpanded: _songOptionsExpanded,
      // Qt `commentsAvailable = !isLocal() && !CommentsController::commentsProvider(provider).isEmpty()`；
      // siren 的 descriptor 里 `operations.comments` 为 false，所以失败时这里恒 false，
      // 面板不会画出一个点了没反应的「查看评论」。
      commentsAvailable: _commentsAvailable,
      songOptionsDetail: _songOptionsDetail(state),
      songOptionsDetailBody: _songOptionsDetailBody(state),
      // 音乐平台页（modal == 'provider'）的数据真值。
      providers: _providers,
      providerId: _providerId,
      providerAccounts: _providerAccountsView,
      providerUserName: _providerUserName,
      localMusicEnabled: _localMusicEnabled,
      // 当前平台的显示名与「是否内置塞壬」（Qt `isSiren()`）：页头/详情页的
      // `provider` 与 `providerName` 都从这里走，切到插件平台后不再残留塞壬字样。
      providerName: _currentDescriptor?.name ?? '',
      isSirenProvider: _providerId == 'siren',
      // 页脚会话串的真值（Qt `uid` / `isLocal()`）：登录后不再恒显 GUEST SESSION。
      accountUid: _loginController?.state.accountId ?? '',
      localPlatform: _providerId == 'local',
      // 评论页（modal == 'comments'）：领域层 CommentState 经映射层转成竖屏
      // 只读视图模型（lib/basic/basic_comment_mapper.dart）。
      comments: _commentsModel(),
      mvAvailable:
          _currentDescriptor?.capability('mv', fallback: false) ?? false,
      commentsScroll: _commentsScroll,
      albumInfoScroll: _albumInfoScroll,
      onAlbumInfoScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _albumInfoScroll = value);
      },
      wikiScroll: _wikiScroll,
      onWikiScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _wikiScroll = value);
      },
      artistScroll: _artistScroll,
      onArtistScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _artistScroll = value);
      },
      discoverScroll: _discoverScroll,
      onDiscoverScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _discoverScroll = value);
      },
      onSavedScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _savedScroll = value);
      },
      lyricsScroll: _lyricsScroll,
      onLyricsScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        // 一旦用户拖动，就退出「跟随播放行」（Qt 置 m_followLyrics = false：
        // ResponsiveHudLayout.cpp:436-441），之后由 m_scroll 驱动。
        setState(() => _lyricsScroll = value);
      },
      resultScroll: _resultScroll,
      onResultScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _resultScroll = value);
      },
      providerScroll: _providerScroll,
      onProviderScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _providerScroll = value);
      },
      // 登录页（modal == 'login'）。
      loginState: _loginController?.state,
      loginMethods: _loginController?.methods ?? const <ProviderLoginMethod>[],
      loginProviderName: _currentDescriptor?.name ?? '',
      loginScanHint: _currentDescriptor?.text('scanHint') ?? '',
      loginDeviceNotice: _currentDescriptor?.text('deviceNotice') ?? '',
      loginCooldownLabel: _loginController?.cooldownLabel ?? '',
      loginSmsRetrySeconds: _loginController?.smsRetrySeconds ?? 0,
      mv: _mvController == null
          ? null
          : basicMvPanelModelOf(_mvController!.state),
      mvPositionMs: _mvController?.videoPositionMs ?? 0,
      mvScroll: _mvScroll,
      onMvScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _mvScroll = value);
      },
      // 横屏歌词面板上的「歌词偏移 ⌃」浮层（Qt `modal == "lyrics-offset"`）。
      lyricsOffsetOpen: _lyricsOffsetOpen,
      safeBottomLogical: safeBottomLogical,
      savedLane: _savedLane,
      aux: _auxPages(),
      savedOverview: _savedOverview,
      likedRows: likedRows,
      playlistRows: playlistRows,
      pickerPlaylists: _pickerPlaylists(),
      pickerNotice: _playlistPickerNotice,
      pickerScroll: _pickerScroll,
      onPickerScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _pickerScroll = value);
      },
      // Qt `NativeHud.cpp:489`：`mobile["canCreatePlaylist"] = m_music->editable()`，
      // 也就是看 `capabilities.playlistManagement` 里是否有任一子键为真。
      canCreatePlaylist: _currentDescriptor?.playlistEditable ?? false,
      savedProviderName: _currentDescriptor?.name ?? '塞壬唱片',
      savedUserName: _accountName,
      savedOverviewRows: _savedOverviewRows(),
      savedShowArtists: false,
      savedScroll: _savedScroll,
      // 收藏列（lane≥3）走封面网格：页头标题 = 当前列名（Qt `NativeHud.cpp:487`
      // 的 `collectionTitle`），卡片从服务端收藏歌单/收藏专辑投影。
      savedTitle: _savedLane >= 0 && _savedLane < columns.length
          ? columns[_savedLane]
          : '我的音乐',
      savedGalleryTiles: savedGalleryTiles,
      galleryScroll: _galleryScroll,
      onGalleryScrollChanged: (double value) {
        if (!mounted) {
          return;
        }
        setState(() => _galleryScroll = value);
      },
      discover: _discoverSnapshot(),
      savedNotice: _savedNotice(),
    );
    final bool settingsOpen =
        _modal == 'settings' || _modal == DiscWarningModal.kind;
    // 插件列表页/详情页与设置页同构：chrome 由 HUD 画，内容是真 widget 层，
    // 所以这里要把它们一起纳入「需要叠 widget 层」的判断（否则只有 HUD 页头）。
    //
    // 但**歌曲页/歌词页在 HUD 里优先级高于弹层**（basic_hud.dart 的 `songPage`
    // 分支先于 `modal == 'plugins'`）：在插件页点底部播放条会把 phase 切成 lyrics，
    // HUD 立刻画歌词页，而 widget 层若还按 modal 判断就会继续画插件页 ⇒ 两页重叠。
    // 所以 widget 层必须跟 HUD 用同一个前提：只有 HUD 真的在画插件页时才叠。
    final bool hudPaintsSongPage =
        state.song != null &&
        (state.phase == BasicPhase.detail || state.phase == BasicPhase.lyrics);
    final bool pluginsOpen =
        !hudPaintsSongPage &&
        (_modal == 'plugins' || _modal == 'plugin-detail');
    final bool startupOpen = _startupPageOpen;
    // 初始化页面在场时不再叠黑幕：那时整页 boot HUD 自己就是画面
    // （NativeHudBoot::boot 的 gradient/flash 门槛层），底下留真实场景当背景。
    final bool animating = !startupOpen && _startup.isAnimating;
    // MV 视频面与歌单表单同样是「叠在 HUD 上的 widget 层」：只开它们时不能走
    // 这条早退，否则 Stack 根本不建，`_mvOpen` 永远是 false ⇒ MV 面板画出来却没有视频。
    if (!settingsOpen &&
        !pluginsOpen &&
        !startupOpen &&
        !animating &&
        !_mvOpen &&
        _playlistFormKind == null) {
      return hud;
    }
    final double scale = stage?.scale ?? 1.0;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (startupOpen)
          Builder(
            builder: (BuildContext inner) => _sceneOnly(
              state,
              geometry: geometry,
              stage: stage ?? HudStageScope.of(inner),
            ),
          )
        else
          _startupCurtain(hud, scale: scale),
        if (startupOpen)
          Positioned.fill(
            child: Builder(
              builder: (BuildContext inner) {
                final HudStage resolved = stage ?? HudStageScope.of(inner);
                final double pageScale = resolved.scale > 0
                    ? resolved.scale
                    : 1.0;
                // 初始化页整套坐标是 Qt 舞台坐标（1920 设计宽 / 1080 高，见
                // boot_page.dart:1119 的约定）：门槛层命令与 ENTER SYSTEM 按钮都是
                // stage 单位。logical→stage 的这一次缩放由宿主给，页内不再二次换算。
                //
                // 但 Positioned.fill 给的是 logical 紧约束：直接套 Transform 时
                // RenderConstrainedBox 会用 `additionalConstraints.enforce(parent)`
                // 把 SizedBox 声明的 stage 尺寸压回 logical（2880x1800 / dpr≈2.3625 →
                // 1219x762），子树按 logical 布局后再被 Transform.scale(0.70556) 缩一次，
                // 画面只剩左上 1219*0.70556 ≈ 860 logical（= 2032 物理，70.5%）。
                // OverflowBox 放开紧约束，让 stage 子树真实按 stage 尺寸（1728x1080）
                // 布局，缩放只发生这一次（同 basic_settings_window.dart:176-199）。
                // stage.scale == 1 时（竖屏 PortraitStage 的 stageHeight 舞台 / 1080 高窗口）
                // min/max 与父级紧约束完全一致，是零差异的 no-op。
                return ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: resolved.width,
                    maxWidth: resolved.width,
                    minHeight: resolved.height,
                    maxHeight: resolved.height,
                    child: Transform.scale(
                      scale: pageScale,
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        width: resolved.width,
                        height: resolved.height,
                        child: BasicStartupView(
                          ports: widget.resources.ports,
                          dark: state.dark,
                          onHandoff: _finishStartupPage,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        if (settingsOpen)
          Builder(
            builder: (BuildContext inner) {
              final HudStage resolved = stage ?? HudStageScope.of(inner);
              return Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // m03428：设置窗口是真实 Flutter widget 层（文本/控件/滚动/
                  // 焦点/语义都是 widget），不再走 HUD 命令 + 命中画布。
                  //
                  // 竖屏用 BasicPortraitSettingsPage：那套几何是 393 设计网格的
                  // compact 版式（Qt ResponsiveHudLayout::settings()）。横屏面板的
                  // 绝对坐标（viewportTop=176/height=660、controlWidth=300）是为
                  // 1080 舞台 + 1260 面板设计的，竖屏整体放大后控件会压住标题。
                  if (geometry == null)
                    Align(
                      alignment: Alignment.topLeft,
                      child: BasicPortraitSettingsPage(
                        stage: resolved,
                        // 与竖屏画布同一口径：PortraitBands 的 stageScale = 逻辑宽/1080。
                        stageScale:
                            MediaQuery.sizeOf(inner).width /
                            HudScale.designStageHeight,
                        model: _settingsPanelModel(),
                        dark: state.dark,
                        scrollStorage: _settingsScroll,
                        scrollMaximumStorage: _settingsScrollMaximum,
                        // 设置页第一屏的「ACCESS / 音乐平台」卡：Qt compact
                        // `ResponsiveHudPages.cpp:527-544` 把它画在 y=130 起，
                        // 竖屏这里作为设置内容的第一个 widget（与行网格同一单位）。
                        providerName: _currentDescriptor?.name ?? '',
                        providerLoggedIn:
                            (_loginController?.state.accountId ?? '')
                                .isNotEmpty,
                        providerUserName: _accountName,
                        providerSupportsLogin:
                            _currentDescriptor?.capability(
                              'login',
                              fallback: false,
                            ) ??
                            false,
                        onProviderAction: (String action) => _onAction(action),
                        onAction: (String action) =>
                            unawaited(_onSettingsAction(action)),
                      ),
                    )
                  else
                    BasicSettingsWindow(
                      stage: resolved,
                      portrait: false,
                      // 横屏设置末尾补「插件管理」入口（竖屏设置页末尾那张同义卡）。
                      pluginsEntry: true,
                      model: _settingsPanelModel(),
                      dark: state.dark,
                      scrollStorage: _settingsScroll,
                      scrollMaximumStorage: _settingsScrollMaximum,
                      // 横屏设置第一屏的平台卡（Qt SettingsCard.cpp 的 providerCard）。
                      providerName: _currentDescriptor?.name ?? '',
                      providerLoggedIn:
                          _loginController?.state.loggedIn ?? false,
                      providerUserName: _accountName,
                      providerSupportsLogin:
                          _currentDescriptor?.capability(
                            'login',
                            fallback: false,
                          ) ??
                          false,
                      onProviderAction: (String action) =>
                          unawaited(_onSettingsAction(action)),
                      onAction: (String action) =>
                          unawaited(_onSettingsAction(action)),
                    ),
                  if (_modal == DiscWarningModal.kind)
                    BasicDiscWarningOverlay(
                      stage: resolved,
                      ports: widget.resources.ports,
                      dark: state.dark,
                      // 竖屏：DPI 相对化之后页宽不是 393 而是 stageWidth/unit（本机 586.1），
                      // 弹层按 393 网格重排（正文自动换行、按钮由段落高度累加、
                      // 底边让开播放条+底栏+手势区）。横屏保持 1080 舞台绝对坐标。
                      portrait: geometry == null,
                      stageScale: MediaQuery.sizeOf(inner).width /
                          HudScale.designStageHeight,
                      safeBottomLogical:
                          MediaQuery.paddingOf(inner).bottom,
                      onAction: (String action) =>
                          unawaited(_onSettingsAction(action)),
                    ),
                ],
              );
            },
          ),
        // 插件列表页 / 详情页：与设置页同构（竖屏 HUD 画纸色 + 通用页头 + 播放条 + 底栏；
        // 横屏由页面自己画遮罩 + modalBounds 面板）。竖屏页面按 393 网格 +
        // Transform.scale(unit) 排版，只对齐左上角；横屏页面按舞台坐标排版并自带缩放。
        if (pluginsOpen)
          Builder(
            builder: (BuildContext inner) {
              final HudStage resolved = stage ?? HudStageScope.of(inner);
              final bool landscape = geometry != null;
              // 与竖屏画布同一口径：PortraitBands 的 stageScale = 逻辑宽/1080。
              final double stageScale =
                  MediaQuery.sizeOf(inner).width / HudScale.designStageHeight;
              final PluginSnapshot snapshot = _plugins.snapshot();
              final PluginManifest? detail = _pluginDetailManifest();
              void onAction(String action) {
                // 横屏页自己的返回键发 settings / close-modal；这两个都是弹层
                // 开关，走 _onAction（settings 回设置面板、close-modal 回主界面），
                // 不进 plugin:* 处理器。
                if (action == HudAction.closeModal || action == 'settings') {
                  _onAction(action);
                  return;
                }
                unawaited(_onPluginAction(action));
              }

              final Widget page;
              if (_modal == 'plugin-detail' && detail != null) {
                page = landscape
                    ? BasicLandscapePluginDetailPage(
                        stage: resolved,
                        plugin: detail,
                        enabled: _pluginDetailEnabled,
                        userInstalled: _pluginDetailUserInstalled,
                        canRollback: _pluginDetailCanRollback,
                        pendingUninstall: _pendingPluginUninstall,
                        dark: state.dark,
                        message: snapshot.message,
                        onAction: onAction,
                      )
                    : BasicPortraitPluginDetailPage(
                        stage: resolved,
                        plugin: detail,
                        enabled: _pluginDetailEnabled,
                        userInstalled: _pluginDetailUserInstalled,
                        // `.backup-<id>` 存在才可回滚（Qt 重装/升级后才有）。
                        canRollback: _pluginDetailCanRollback,
                        pendingUninstall: _pendingPluginUninstall,
                        dark: state.dark,
                        stageScale: stageScale,
                        message: snapshot.message,
                        onAction: onAction,
                      );
              } else {
                page = landscape
                    ? BasicLandscapePluginsPage(
                        stage: resolved,
                        snapshot: snapshot,
                        dark: state.dark,
                        pendingUninstall: _pendingPluginUninstall,
                        installing: snapshot.progress.installing,
                        installLabel: snapshot.progress.id,
                        onAction: onAction,
                      )
                    : BasicPortraitPluginsPage(
                        stage: resolved,
                        snapshot: snapshot,
                        dark: state.dark,
                        pendingUninstall: _pendingPluginUninstall,
                        stageScale: stageScale,
                        // 进度条与「安装中…」按钮都靠这两个字段（不传只看得到状态行、看不到进度）。
                        installing: snapshot.progress.installing,
                        installLabel: snapshot.progress.id,
                        onAction: onAction,
                      );
              }
              return landscape
                  ? page
                  : Align(alignment: Alignment.topLeft, child: page);
            },
          ),
        // MV 视频面铺满整窗、压在最上层：Android 的场景是 PlatformView（独立
        // surface，永远压在 Flutter 之上），垫到 HUD 之下会被场景整个盖掉；Qt 那边
        // MvWindow 也是独立全屏窗口盖住 HUD。面板的版本/偏移按钮因此让位给视频面
        // 自带的「画面 −0.5s / +0.5s / 重新对齐 / 关闭」。
        if (_mvOpen)
          Builder(
            builder: (BuildContext inner) {
              final MvController mv = _mvController!;
              return Positioned.fill(
                child: BasicMvPlayer(
                  url: mv.state.track!.url,
                  title: mv.state.track!.title,
                  status: mv.state.status,
                  targetPositionMs: mv.videoPositionMs,
                  playing: controller.state.playing,
                  offsetMs: mv.offset,
                  onClose: () => _onAction(MvAction.close),
                  onOffsetChanged: (int delta) {
                    mv.adjustOffset(delta);
                    mv.syncToMusic(
                      controller.state.positionMs.toDouble(),
                      playing: controller.state.playing,
                    );
                    setState(() {});
                  },
                  onSync: () {
                    mv.syncToMusic(
                      controller.state.positionMs.toDouble(),
                      playing: controller.state.playing,
                    );
                    setState(() {});
                  },
                ),
              );
            },
          ),
        // 歌单表单（Qt modal == 'playlist-form'，NativeHudModal.cpp:240-243）：
        // 面板框由 HUD 画（这里只挂真实 widget 层：标签/输入框/提交/状态行）。
        if (_playlistFormKind != null)
          Builder(
            builder: (BuildContext inner) {
              final bool landscape = geometry != null;
              return PlaylistFormLayer(
                view: PlaylistFormView(
                  formKind: _playlistFormKind!,
                  provider: _providerId,
                  providerName: _currentDescriptor?.name ?? '',
                  status: _playlistFormStatus,
                  uid: _loginController?.state.accountId ?? '',
                  writeLoading: false,
                  formPid: _playlistFormId,
                  dark: state.dark,
                  // 舞台口径：stage = 逻辑尺寸 / (逻辑高 / 1080)。
                  // 写成 `宽 / 1080 * stageUnit` 会让 panelWidth 变负数，面板底根本不画。
                  stageWidth: () {
                    final Size screen = MediaQuery.sizeOf(inner);
                    final double scale = landscape
                        ? HudScale.landscapeStageScale(screen.height)
                        : HudScale.designStageHeight;
                    return screen.width / scale;
                  }(),
                  stageScale: () {
                    final Size screen = MediaQuery.sizeOf(inner);
                    return landscape
                        ? HudScale.landscapeStageScale(screen.height)
                        : 1.0;
                  }(),
                  portrait: !landscape,
                  viewport: Size(
                    MediaQuery.sizeOf(inner).width,
                    MediaQuery.sizeOf(inner).height,
                  ),
                ),
                port: _PlaylistFormPortAdapter(controller: controller),
                table: null,
                onCloseModal: () => setState(() {
                  _playlistFormKind = null;
                  _playlistFormId = '';
                  _playlistFormStatus = '';
                }),
                onCommitted: (PlaylistFormCommit commit) {
                  setState(() {
                    _playlistFormStatus = '';
                    _playlistFormKind = null;
                    _playlistFormId = '';
                  });
                  _notice(
                    '${commit.kind == PlaylistFormKind.create ? '已创建歌单' : '已重命名歌单'}：'
                    '${commit.verifiedTitle}',
                  );
                },
              );
            },
          ),
      ],
    );
  }

  /// 只有 3D 场景层，没有 HUD。
  ///
  /// 初始化页面在场时就是这个形态：Qt 的 boot 相位里 scene 在自己的时间轴上画
  /// boot 视觉，HUD 整块交给 NativeHudBoot（NativeHud.cpp:267-268 的 boot 分支
  /// 不画 brand/导航/曲目列/播放条）。若这里仍把详情 HUD 垫在底下，boot 页在
  /// 26.92s 淡出（backgroundOpacity→0）之后就会露出详情页——Qt 不会。
  Widget _sceneOnly(
    BasicViewState state, {
    required StageGeometry? geometry,
    required HudStage stage,
  }) {
    final StageGeometry? landscape = geometry;
    final Rect? sceneStage = basicSceneStageRect(
      portrait: landscape == null,
      width: stage.width,
      height: stage.height,
    );
    if (sceneStage == null) {
      return const SizedBox.expand();
    }
    // 竖屏子树已经在 stage 坐标里，横屏才要 logical→stage（与 BasicHudSurface 同式）。
    final Rect rawSceneRect = landscape == null
        ? sceneStage
        : landscape.rectToLogical(sceneStage);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fromRect(
          rect: rawSceneRect,
          child: QtSceneView(
            key: _sceneKey,
            state: state,
            settings: _sceneSettings(portrait: geometry == null),
            onAction: _onAction,
            onCreated: _onSceneCreated,
          ),
        ),
      ],
    );
  }

  /// 查看器那一支的舞台：3D 场景层（同一个 PlatformView）+ 查看器 HUD。
  ///
  /// 为什么不复用 [BasicHudSurface]：它会画详情/资料库的整页 HUD（brand、导航、
  /// 曲目列、播放条），而 Qt 的 viewer 页把这些全部让给查看器
  /// （NativeHud.cpp:267-268 只调 viewer()，:306-311 只补 modal 与播放条）。
  /// 这里也不去改 basic_hud.dart（source_A 的改动范围），免得两路同时改同一个文件。
  Widget _coverViewerSurface(
    BasicViewState state,
    ViewerState viewer, {
    StageGeometry? geometry,
    HudStage? stage,
  }) {
    return Builder(
      builder: (BuildContext inner) {
        final HudStage resolved = stage ?? HudStageScope.of(inner);
        final StageGeometry? landscape = geometry;
        final bool portrait = landscape == null;
        // 与 BasicHudSurface 同一份几何真值（basic_hud.dart:409-427）：横屏铺满整窗、
        // 竖屏铺到列表起点之上。查看器的相机视口就是这块，改它等于改 fov。
        final Rect? sceneStage = basicSceneStageRect(
          portrait: portrait,
          width: resolved.width,
          height: resolved.height,
        );
        final Rect? rawSceneRect = (sceneStage == null || landscape == null)
            ? sceneStage
            : landscape.rectToLogical(sceneStage);
        final Widget viewerHud = BasicCoverViewerOverlay(
          stage: resolved,
          ports: widget.resources.ports,
          state: _viewerHudState(state, viewer),
          onAction: _onCoverViewerAction,
        );
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (rawSceneRect != null)
              Positioned.fromRect(
                rect: rawSceneRect,
                child: QtSceneView(
                  key: _sceneKey,
                  state: state,
                  settings: _sceneSettings(portrait: landscape == null),
                  onAction: _onAction,
                  onCreated: _onSceneCreated,
                ),
              ),
            // 查看器 HUD 盖在场景上；指针同时照旧搬给 Qt（旋转/平移/双指缩放都在
            // NativeViewer::pointer 里），HUD 只有 6 个按钮，点一下同时到达两边
            // 也只是一次没有位移的 down/up，Qt 看不到拖动——不设 ownership 判据
            // 反而不会出现"点在按钮上时场景不动、拖动时按钮又吃掉"的半吊子状态。
            if (rawSceneRect != null)
              Positioned.fill(
                child: QtSceneRawPointerLayer(
                  sceneRect: rawSceneRect,
                  child: viewerHud,
                ),
              )
            else
              Positioned.fill(child: viewerHud),
          ],
        );
      },
    );
  }

  /// 初始化动画：黑色幕布淡出 + 舞台轻微上升（1200ms，ease-out）。
  ///
  /// 只在运转时包一层；静止后原样返回 [child]，不额外留一个恒等变换。
  Widget _startupCurtain(Widget child, {required double scale}) {
    if (!_startup.isAnimating && _startup.value >= 1) {
      return child;
    }
    return AnimatedBuilder(
      animation: _startup,
      child: child,
      builder: (BuildContext context, Widget? inner) {
        final double t = Curves.easeOutCubic.transform(
          _startup.value.clamp(0.0, 1.0),
        );
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Transform.translate(
              offset: Offset(0, (1 - t) * 24 * scale),
              child: Opacity(opacity: t, child: inner),
            ),
            if (t < 1)
              IgnorePointer(
                child: ColoredBox(color: Colors.black.withValues(alpha: 1 - t)),
              ),
          ],
        );
      },
    );
  }

  /// 面板模型：每次按当前偏好快照重建（写进去 -> 立刻读回 -> 行显示新值的同一条链）。
  /// 原生渲染参数：唯一真值仍是 [_settings]，这里只是投影给 Qt 的那一份。
  /// [portrait] 由调用点给出：本文件的竖屏判据就是"没有横屏 StageGeometry"
  /// （见 _surface / _coverViewerSurface 的 landscape == null 分支），与
  /// classifyOrientation() 的 1.05 阈值一致。Qt 拿它叠 0.8 的竖屏折扣。
  BasicSceneSettings _sceneSettings({required bool portrait}) => BasicSceneSettings(
    discRotation: _settings.discRotation,
    archiveMaskStrength: _settings.archiveMaskStrength,
    // vsync/后端/分辨率/AA 下发的是**当前请求值**：Qt 侧把它写进 panel/*，
    // 下次启动由 main.cpp 读同一套偏好（所以"请求值 vs 生效值"仍然分得开）。
    vsync: _settings.requestedVsync,
    renderScale: _settings.renderScalePercent,
    graphicsBackend: _settings.requestedGraphicsBackend,
    aaMode: _settings.aaMode,
    aaScale: _settings.aaScalePercent,
    msaa: _settings.msaaSamples,
    supersample: _settings.supersampleFactor,
    portrait: portrait,
    // 封面查看器命令（不是偏好）：seq 单调，Qt 侧执行一次就记账，重复应用被丢掉。
    viewerSeq: _viewerCommandSeq,
    viewerAction: _viewerCommand,
    // 初始化页面在场 → 场景走 "boot"（Qt 同相位），否则回到 detail/archive。
    bootPhase: _startupPageOpen,
    // FSR（fsr-quality / fsr-sharpness）按用户 m03406 暂缓：持久化契约里仍有这两项
    // （basic_settings.dart 的 antiAliasing 细项），但本阶段既不出档位 UI，也不把
    // 它们塞进场景快照/不 qputenv，渲染器继续按自己的缺省（native / 50）走。
  );

  /// 设置面板滚动偏移（跨越开关面板保持；由 BasicSettingsWindow 写回）。
  final ValueNotifier<double> _settingsScroll = ValueNotifier<double>(0);

  BasicSettingsPanelModel _settingsPanelModel() {
    return basicSettingsPanelModel(
      context: _settingsContext(),
      snapshot: _settings.snapshot,
      // 版本必须是真值：读到的包信息优先；平台没给（例如纯 Dart 预览）时
      // 如实显示“未知版本”，绝不编一个像版本号的串。
      version:
          _settings.version ??
          BasicSettingsVersion(
            version: basicSettingsUnknownVersion,
            releaseBuild: false,
          ),
      expandedId: _settings.expandedId,
    );
  }

  /// 面板上下文：当前平台的真实能力（无桌面歌词 / 官方音源 / 应用音量），
  /// 走 `PlatformCapabilities.forTarget` 的平台识别。
  SettingsPreferenceContext _settingsContext() {
    return SettingsPreferenceContext(
      capabilities: PlatformCapabilities.forTarget(defaultTargetPlatform),
      operatingSystem: PlatformCapabilities.operatingSystemFor(defaultTargetPlatform),
      providerId: sirenProvider,
      musicEnabled: true,
      providerIsLocal: false,
      gpuDeviceCount: 1,
      direct3d12Available: false,
      temporalAntialiasingAvailable: false,
      frameGenerationClickable: false,
      aaMode: _settings.aaMode,
      appliedGraphicsBackend: _settings.effectiveGraphicsBackend,
      gpuAppliedIndex: -1,
    );
  }

  /// 设置浮层的唯一动作入口：命中串 -> typed 命令 -> 真实落盘 -> 真实效果。
  // 插件（Qt/src/Host.cpp 的插件子系统 + ResponsiveHudPages.cpp:683-852 的竖屏页）

  /// 管理器状态变化（安装进度、市场载入、启停）只推一帧重建。
  void _onPluginsChanged() {
    if (mounted) {
      setState(() {});
    }
    // 插件装/卸/启停都会改变平台表（manifest 即 descriptor）：重读一次，
    // 让「音乐平台」页与切换器立刻看到新平台（Qt `ProviderRegistry::load`
    // 在宿主每次扫描后都会重建，见 `Qt/src/Host.cpp`）。
    if (!_providersLoading) {
      unawaited(_reloadProvidersFromPlugins());
    }
  }

  /// 插件表变动后重建平台注册表，并尽量保留当前平台（当前平台消失时落到
  /// `ProviderRegistry.fallbackId`，与 Qt `MusicAccount::refreshProviders` 同）。
  Future<void> _reloadProvidersFromPlugins() async {
    _providersLoading = true;
    try {
      final String previous = _providerId;
      await _loadProviders();
      if (!mounted) {
        return;
      }
      final ProviderRegistry? registry = _providerService?.registry;
      if (registry == null) {
        return;
      }
      if (registry.contains(previous)) {
        return;
      }
      final String fallback =
          registry.fallbackId(exclude: <String>{previous}) ?? 'siren';
      if (!mounted) {
        return;
      }
      setState(() => _providerId = fallback);
      _installProviderService(registry);
      _setNotice('当前平台已不可用，已回到 ${_currentDescriptor?.name ?? fallback}');
    } on Object catch (error) {
      if (mounted) {
        _setNotice('刷新平台列表失败：$error');
      }
    } finally {
      _providersLoading = false;
    }
  }

  /// 详情页要显示的 manifest：已装插件用磁盘上的那份；市场里未安装的用条目临时拼，
  /// 这样「点市场行的详情」也能看到发布者/许可证等字段（Qt 同）。
  PluginManifest? _pluginDetailManifest() {
    if (_pluginDetailId.isEmpty) {
      return null;
    }
    final PluginSnapshot snapshot = _plugins.snapshot();
    final InstalledPlugin? installed = snapshot.installedById(_pluginDetailId);
    if (installed != null) {
      return installed.manifest;
    }
    final MarketPluginEntry? entry = snapshot.marketById(_pluginDetailId);
    return entry == null
        ? null
        : BasicPortraitPluginDetailPage.fromMarket(entry);
  }

  bool get _pluginDetailEnabled {
    final InstalledPlugin? installed = _plugins.snapshot().installedById(
      _pluginDetailId,
    );
    return installed?.enabled ?? false;
  }

  bool get _pluginDetailUserInstalled {
    final InstalledPlugin? installed = _plugins.snapshot().installedById(
      _pluginDetailId,
    );
    return installed?.userInstalled ?? false;
  }

  /// 详情页「回滚上一版本」是否可点：安装成功后 `.backup-<id>` 会保留（与 Qt 同）。
  /// 待确认卸载的插件 id（空 = 无确认框）。
  String _pendingPluginUninstall = '';

  bool get _pluginDetailCanRollback =>
      _pluginDetailId.isNotEmpty && _plugins.hasRollback(_pluginDetailId);

  /// 插件页动作（Qt `NativeHudController.cpp:748-826` 的 `plugin:*` 分支）。
  ///
  /// 拒绝文案沿用 Host 原文（「正在安装插件，请稍候」「插件市场中没有该插件」…），
  /// 不自己造一套：同一件事在两个前端说法必须一致。
  Future<void> _onPluginAction(String action) async {
    if (action == 'plugins') {
      // 入口：开弹层 + 读市场（Qt openModal 之后立刻 refreshPluginMarketplace）。
      _setModal('plugins');
      setState(() => _pluginDetailId = '');
      unawaited(_plugins.refreshMarket());
      return;
    }
    if (action == 'plugin:close-detail') {
      if (mounted) {
        setState(() {
          _pluginDetailId = '';
          _modal = 'plugins';
        });
      }
      return;
    }
    if (action == 'plugin:refresh') {
      await _plugins.refreshMarket();
      return;
    }
    if (action.startsWith('plugin:market:')) {
      final String id = action.substring('plugin:market:'.length);
      final String refusal = await _plugins.install(id);
      if (!mounted) {
        return;
      }
      if (refusal.isNotEmpty) {
        _setNotice(refusal);
      }
      return;
    }
    if (action.startsWith('plugin:detail:')) {
      if (!mounted) {
        return;
      }
      setState(() {
        _pluginDetailId = action.substring('plugin:detail:'.length);
        _modal = 'plugin-detail';
      });
      return;
    }
    if (action.startsWith('plugin:toggle:')) {
      final String id = action.substring('plugin:toggle:'.length);
      final InstalledPlugin? plugin = _plugins.snapshot().installedById(id);
      if (plugin == null) {
        return;
      }
      await _plugins.setEnabled(id, !plugin.enabled);
      return;
    }
    if (action.startsWith('plugin:uninstall:')) {
      // 先弹二次确认（Qt `Host.cpp:797-826`），确认后才真删。
      if (!mounted) {
        return;
      }
      setState(
        () => _pendingPluginUninstall = action.substring(
          'plugin:uninstall:'.length,
        ),
      );
      return;
    }
    if (action == 'plugin:uninstall-cancel') {
      if (!mounted) {
        return;
      }
      setState(() => _pendingPluginUninstall = '');
      return;
    }
    if (action.startsWith('plugin:uninstall-confirm:')) {
      final String id = action.substring('plugin:uninstall-confirm:'.length);
      if (mounted) {
        setState(() => _pendingPluginUninstall = '');
      }
      final String refusal = await _plugins.uninstall(id);
      if (!mounted) {
        return;
      }
      if (refusal.isNotEmpty) {
        _setNotice(refusal);
        return;
      }
      // 卸载后详情页没有对象可看，退回列表（Qt 删完 reloadPlugins 后仍停在列表）。
      setState(() {
        _pluginDetailId = '';
        _modal = 'plugins';
      });
      return;
    }
    if (action.startsWith('plugin:rollback:')) {
      // Qt `rollbackPlugin`：备份目录提为当前版本，失败换回，文案「插件已回滚」。
      final String id = action.substring('plugin:rollback:'.length);
      final String refusal = await _plugins.rollback(id);
      if (!mounted || refusal.isEmpty) {
        return;
      }
      _setNotice(refusal);
      return;
    }
    if (action == 'plugin:import') {
      _setNotice('从文件导入插件尚未接入：本版只从市场安装');
    }
  }

  Future<void> _onSettingsAction(String action) async {
    if (action == 'plugins') {
      // 设置整页底部的「插件管理」卡：设置不是唯一真值来源，插件页自己读管理器。
      await _onPluginAction('plugins');
      return;
    }
    if (action == HudAction.closeModal) {
      // 设置窗自带的返回按钮回的就是 closeModal（SettingsModalFrame.backAction）。
      // 这里以前写 _setModal('settings')——面板已经开着时那是恒等操作，返回键点
      // 了没反应；按 Qt closeModal 语义应该是关掉当前弹层，并把焦点还给 HUD
      // （与 PopScope 的同一条路径一致）。
      _setModal('');
      _hudFocusNode.requestFocus();
      return;
    }
    // 横屏设置面板里的「切换平台 ▾ / 登录账号 / 退出登录」是 HUD 动作，不属于
    // 设置项存储（`_settings.apply` 只认设置键）。不转给 `_onAction` 的话，
    // 横屏点这两处没有任何反应（= 缺陷「横屏无法切换平台」）。
    if (action == 'provider' ||
        action == 'music:login' ||
        action == 'music:logout') {
      _onAction(action);
      return;
    }
    if (action == 'disc-rotation:cancel') {
      // 风险弹层的“保持关闭”：不写任何值，退回设置面板。
      _setModal('settings');
      return;
    }
    final BasicSettingsApplyResult result = await _settings.apply(
      action,
      context: _settingsContext(),
    );
    if (!mounted) {
      return;
    }
    if (result.requiresWarning) {
      _setModal(DiscWarningModal.kind);
      return;
    }
    // 风险确认的**成功**分支：退回打开它的设置面板（关闭风险窗），让用户立刻看到
    // 开关已经是"开"、并且这一条真的落盘了。旧实现只处理了 'disc-rotation:cancel'，
    // 成功路径既没关窗也没退回——用户必须手动按返回，也就是"确认后窗口没有消失"。
    // 风险页在 Qt 侧就是设置面板上的一层弹层（NativeHudController 的 modal 栈），
    // 收掉它不等于关掉设置，所以这里回到 'settings' 而不是 ''。
    if (_modal == DiscWarningModal.kind) {
      _setModal('settings');
    }
    if (result.command is BasicSettingsActionRowCommand &&
        (result.command as BasicSettingsActionRowCommand).dispatchAction ==
            'replay') {
      // “手动显示初始化动画”：真的重放那一段动效，不弹 toast 了事。
      // 先收掉设置面板：Qt 侧 replay 就是场景相位切换（NativeHudController.cpp:698
      // → `m_scene.mode("boot")`），面板留在最上层会把整页初始化盖住——用户看不到
      // "重新显示"发生，就会以为这一项还是没反应。
      _setModal('');
      _hudFocusNode.requestFocus();
      _replayStartup();
      return;
    }
    // 抗锯齿 / 图形后端换成了非默认值 ⇒ 给下一次启动记一条标记：这一轮如果没跑到
    // 首帧（TAA / 新后端在建场景时起不来），下轮启动由 [_renderGuard] 静默改回默认。
    // 标记只在本地持久化，不产生任何可见反馈。
    final BasicSettingsCommand command = result.command;
    if (command is BasicSettingsWriteCommand &&
        (command.setting == BasicSettingId.antiAliasing ||
            command.setting == BasicSettingId.graphicsBackend)) {
      unawaited(_renderGuard.markLaunchPending(
        graphicsBackend: _settings.requestedGraphicsBackend,
        aaMode: _settings.aaMode,
      ));
    }
    _applySettingsEffects();
    setState(() {});
    if (result.notice.isNotEmpty) {
      _notice(result.notice);
    } else if (result.restartPending) {
      _notice('已保存：${_settings.pendingRestart.join('、')} 下次启动生效');
    }
  }

  /// 切换音乐平台（Qt `MusicAccount::choose`）。
  ///
  /// 顺序照抄 Qt：先让播放器停下并丢掉队列/历史，再把 provider 真值换掉并落盘，
  /// 然后重建 [ProviderService]（网关、评论、登录、MV 全部依赖它），最后把
  /// 该平台的账号会话恢复出来。任何一步失败都只上屏提示，不半途切换。
  void _switchProvider(ProviderDescriptor target) {
    final ProviderService? old = _providerService;
    // 1) 先停播 + 清队列：Qt 在同一处 `player.stop()` + `emit musicClearRequested()`。
    unawaited(_providerSwitchReset());
    // 2) 换真值并落盘（Qt `host->setPreference("provider", source)`）。
    setState(() {
      _providerId = target.id;
      // 上一个平台的评论/登录态不能跟着新平台走。
      _loginController = null;
      _mvController = null;
      // 登录收尾的哨兵按平台重置：换平台后新建的控制器从空账号开始，
      // 不能沿用上一个平台的账号 id。
      _loginSettledAccountId = '';
      _commentsScroll = 0;
    });
    // 提示必须走单写口，否则「已切换至 …」会永久挂在底部（同 _notice 的契约）。
    _setNotice('已切换至 ${target.name}');
    widget.playerPreferences.write(
      PlatformSwitcher.providerPreferenceKey,
      target.id,
    );
    _setModal('');
    // 3) 重建服务（注册表不变，只是把 current 指到新平台）。
    final ProviderService? service = old;
    if (service != null) {
      _installProviderService(service.registry);
    }
  }

  /// 平台切换时的播放器清理（Qt `player.stop()` + 清 history 的那一段）。
  Future<void> _providerSwitchReset() async {
    final BasicController active = controller;
    await active.pause();
    active.clearUpcoming();
  }

  void _onAction(String action) {
    // 任何 `music:`/`tab:`/`mv:` 动作都先收起「歌曲操作」面板。
    // 必须放在最前：后面各分支都有自己的 return，末尾统一收会漏掉提前返回的。
    if (_songOptionsExpanded &&
        (action.startsWith('music:') ||
            action.startsWith('tab:') ||
            action.startsWith('mv:'))) {
      setState(() => _songOptionsExpanded = false);
    }
    // 详情页的「查看封面 ↗」（lib/hud/pages/song_detail.dart:710 的 'viewer' 命中）。
    // Qt 侧同一条：NativeHudController.cpp:688 value=="viewer" → scene.openViewer()。
    if (action == 'viewer') {
      _openCoverViewer();
      return;
    }
    // Tab Mode：surface 自己消费命中后回写 `_trackListMode`；键盘路径（Tab 键）
    // 走的是 key_router → ports.action，没有 surface 参与，所以在这里翻同一份真值。
    // 守卫照 Qt `supportsTrackList()`（NativeHudController.cpp:1323）：无弹层、
    // 当前条目必须是曲目，否则这个开关没有意义（专辑列本来就只走单条面板）。
    if (action == HudAction.archiveTabMode) {
      if (_modal.isNotEmpty) {
        return;
      }
      final BasicViewState state = controller.state;
      final List<BasicListItem> items = basicLibraryItems(state);
      if (items.isEmpty ||
          items[basicSelectedItemIndex(state, items)].kind != 'song') {
        return;
      }
      setState(() => _trackListMode = !_trackListMode);
      return;
    }
    // 3D 归档里点到某一格：Qt 只回传**几何格**（lane+物理行），条目身份仍由这里的
    // 唯一列表真值折出来。折不出来（不是当前列/空列）就不动，不猜下标。
    // 详情页唱片转到底：原生只报手势方向，切哪一张由这里的列表真值决定。
    final int? step = qtSceneStepOf(action);
    if (step != null) {
      unawaited(controller.stepDetailFromScene(step));
      return;
    }
    final QtSceneCellRef? cell = QtSceneCellRef.parse(action);
    if (cell != null) {
      final int? row = qtSceneRowOfCell(controller.state, cell);
      if (row != null) {
        // 手势进行中的身份回执一律丢掉：拖动松手 ≠ 选曲（见 selectCellFromScene）。
        unawaited(controller.selectCellFromScene(row));
      }
      return;
    }
    // Qt/src/NativeHudController.cpp:684：'search' 走 openModal("search")；
    // :686 'close-modal' 走 closeModal()。两者是弹层开关，不是“尚未接入”的动作。
    if (action == HudAction.search) {
      _setModal('search');
      return;
    }
    if (action == HudAction.closeModal) {
      // 歌词偏移浮层自己的「关闭」（Qt `NativeHudModal.cpp:96` 的 close-modal）
      // 只收这一层，不能把整个歌词页一起关掉。
      if (_lyricsOffsetOpen) {
        setState(() => _lyricsOffsetOpen = false);
        return;
      }
      if (_modal == DiscWarningModal.kind) {
        _setModal('settings');
        return;
      }
      // 百科/专辑信息是叠加在详情页上的临时页：先关它们，别把底下的 modal 一起抹了。
      if (controller.wikiActive) {
        controller.closeSongWiki();
        _setModal('');
        return;
      }
      if (controller.albumInfoActive) {
        controller.closeAlbumInfo();
        _setModal('');
        return;
      }
      // 关登录页要真的把这次会话作废（Qt `NativeHudController.cpp:161-163`：
      // `modal == "login"` 时 `closeModal()` 直接调 `m_music->cancelLogin()`）。
      // Qt 的 `cancelLogin()`（`Qt/src/MusicAccount.cpp:374-393`）干三件事：
      // `++m_loginGeneration` 让在飞的轮询失效、`bumpEpoch()` 让待发请求作废、
      // 清 `qrKey`/`qr`。控制器里的 [LoginController.cancel] 就是它的镜像；
      // [LoginController.close] 只把 `_closed` 置真，**不 bump 代数也不清 token**，
      // 单靠它会让用户按返回后、二维码轮询仍把结果写回状态（下次进登录页
      // 立刻显示上一轮扫到的账号）。所以先 cancel 再 close。
      if (_modal == 'login') {
        final LoginController? login = _loginController;
        if (login != null) {
          unawaited(login.cancel());
          login.close();
        }
      }
      _setModal('');
      return;
    }
    // 竖屏（compact）顶部来源 tab：直接换列（只选中不播放，见 selectLane）。
    if (action.startsWith(basicPortraitLaneActionPrefix)) {
      final int? lane = int.tryParse(
        action.substring(basicPortraitLaneActionPrefix.length),
      );
      if (lane == null) {
        return;
      }
      unawaited(controller.selectLane(lane));
      return;
    }
    // 竖屏底栏：资料库 = 关掉弹层回主页；发现页本版没有内容，诚实提示不装作有。
    if (action == 'mobile:nav:archive') {
      _setModal('');
      return;
    }
    // 页头 / 设置页 / 平台弹层的「发现音乐」都发 `discover`：
    // 塞壬直接 return（内置平台没有发现页），其余打开 discover 弹层。
    if (action == 'discover') {
      if (_providerId == 'siren') {
        _notice('塞壬唱片不提供发现音乐');
        return;
      }
      setState(() {
        _discoverScroll = 0;
        if (_discoverTab.isEmpty) {
          _discoverTab = basicDiscoverInitialTab(_currentDescriptor);
        }
      });
      _setModal('discover');
      unawaited(_loadDiscover());
      return;
    }
    // 竖屏底栏「发现」+ 收藏总览里的「播放历史」：Qt 都开发现页
    // （`NativeHudController.cpp:524-527` 先把 modal 切成 discover，再转发
    // `discover:tab:history`/`discover:tab:artists`）。
    if (action == 'mobile:nav:discover') {
      setState(() {
        _discoverScroll = 0;
        if (_discoverTab.isEmpty) {
          _discoverTab = basicDiscoverInitialTab(_currentDescriptor);
        }
      });
      _setModal('discover');
      unawaited(_loadDiscover());
      return;
    }
    if (action == 'mobile:history' || action == 'mobile:artists') {
      // Qt `NativeHudController.cpp:521-524`：compact 下 history / artists 都先
      // `openModal("discover")` 再切到对应 tab；artists 走的是远端收藏歌手。
      setState(() {
        _discoverTab = action == 'mobile:artists'
            ? 'artists'
            : basicDiscoverHistoryTab;
        _discoverScroll = 0;
      });
      _setModal('discover');
      if (action == 'mobile:artists') {
        unawaited(_loadDiscover());
      }
      return;
    }
    if (action.startsWith(basicDiscoverCategoryPrefix)) {
      final String name = Uri.decodeComponent(
        action.substring(basicDiscoverCategoryPrefix.length),
      );
      if (name.isEmpty || name == _discoverCategory) {
        return;
      }
      setState(() {
        _discoverCategory = name;
        _discoverEntries = const <PortraitDiscoverEntry>[];
        _discoverItems = const <Map<String, Object?>>[];
        _discoverStatus = '';
        _discoverMore = false;
        _discoverRawCount = 0;
      });
      unawaited(_loadDiscover());
      return;
    }
    if (action.startsWith(basicDiscoverAreaPrefix)) {
      final String area = action.substring(basicDiscoverAreaPrefix.length);
      if (area.isEmpty || area == _discoverArea) {
        return;
      }
      setState(() {
        _discoverArea = area;
        _discoverEntries = const <PortraitDiscoverEntry>[];
        _discoverItems = const <Map<String, Object?>>[];
        _discoverStatus = '';
        _discoverMore = false;
        _discoverRawCount = 0;
      });
      unawaited(_loadDiscover());
      return;
    }
    if (action.startsWith(basicDiscoverTabPrefix)) {
      setState(() {
        _discoverTab = action.substring(basicDiscoverTabPrefix.length);
        _discoverScroll = 0;
        _discoverEntries = const <PortraitDiscoverEntry>[];
        _discoverItems = const <Map<String, Object?>>[];
        _discoverStatus = '';
        _discoverMore = false;
      });
      if (_modal.isEmpty) _setModal('discover');
      unawaited(_loadDiscover());
      return;
    }
    if (action == basicDiscoverMoreAction) {
      unawaited(_loadDiscover(append: true));
      return;
    }
    if (action.startsWith(basicDiscoverItemPrefix)) {
      final int? index = int.tryParse(
        action.substring(basicDiscoverItemPrefix.length),
      );
      final List<PortraitDiscoverEntry> entries = _discoverSnapshot().entries;
      if (index == null || index < 0 || index >= entries.length) {
        _setNotice('该条目已不在列表里');
        return;
      }
      final String tab = _discoverSnapshot().tab;
      if (tab == basicDiscoverHistoryTab) {
        final List<SirenSong> songs = controller.playHistory;
        if (index >= songs.length) {
          _setNotice('该条目已不在列表里');
          return;
        }
        unawaited(controller.openSong(songs[index]));
        return;
      }
      if (index >= _discoverItems.length) {
        _setNotice('该条目已不在列表里');
        return;
      }
      final Map<String, Object?> row = _discoverItems[index];
      // `discover:item`：只有 `kind == "song"` 当曲目播，其余都是 `enterDirectory`。
      // 只认 playlist 会让专辑与歌手行被当成曲目播放。
      final String kind = '${row['kind'] ?? 'song'}';
      if (kind == 'artist') {
        final String name = '${row['title'] ?? ''}'.trim();
        final String artistId = '${row['id'] ?? ''}'.trim();
        if (name.isEmpty) {
          _setNotice('该条目已不在列表里');
          return;
        }
        setState(() => _artistScroll = 0);
        _setModal('');
        unawaited(
          controller.openArtistDirectory(name, artistId: artistId),
        );
        return;
      }
      if (kind == 'playlist' || kind == 'album') {
        // 处理完 `discover:item` 一律收起弹层，否则它会盖住刚进去的目录。
        _setModal('');
        unawaited(
          controller.enterRemotePlaylist(
            BasicLocalPlaylist(
              id: '${row['id'] ?? ''}',
              title: '${row['title'] ?? ''}',
              trackCount: _intOf(row['trackCount']),
            ),
            kind: kind,
            cover: '${row['cover'] ?? ''}',
          ),
        );
        return;
      }
      _setModal('');
      unawaited(controller.openRemoteTrack(row));
      return;
    }
    if (action.startsWith(basicPlayDiscoverPrefix)) {
      final int? index = int.tryParse(
        action.substring(basicPlayDiscoverPrefix.length),
      );
      if (index == null || index < 0) {
        _setNotice('该条目已不在列表里');
        return;
      }
      final String tab = _discoverSnapshot().tab;
      if (tab == basicDiscoverHistoryTab) {
        final List<SirenSong> songs = controller.playHistory;
        if (index >= songs.length) {
          _setNotice('该条目已不在列表里');
          return;
        }
        unawaited(controller.openSong(songs[index]));
        return;
      }
      if (index >= _discoverItems.length) {
        _setNotice('该条目已不在列表里');
        return;
      }
      // 歌单行的「▶ 全部」：进目录再整列播放（Qt `playDiscover` 同序）。
      final Map<String, Object?> row = _discoverItems[index];
      unawaited(() async {
        final String notice = await controller.enterRemotePlaylist(
          BasicLocalPlaylist(
            id: '${row['id'] ?? ''}',
            title: '${row['title'] ?? ''}',
            trackCount: _intOf(row['trackCount']),
          ),
        );
        if (!mounted) return;
        if (notice.isNotEmpty) {
          _setNotice(notice);
          return;
        }
        await controller.play();
      }());
      return;
    }
    // 竖屏检索页的四列 tab = Qt 的四种检索分类（`music:kind:<i>`，i 是
    // [portraitSearchKindActionOrder] 的下标：0=歌曲、1=歌手、2=专辑、3=歌单）。
    // Qt `NativeHudMusic.cpp:218-236`：有词立即重搜、空词只换分类（见
    // BasicController.setSearchKind）。
    // 竖屏检索页自己发的是 Qt 原生词表 `music:kind:<n>`（`portraitSearchKindAction`
    // 的拼法，n 直接是 [portraitSearchKindKeys] 的下标）。两套前缀都认，是因为
    // 页面历史上有过 `mobile:search-tab:`，宿主不能因为换过一次拼法就丢命中。
    if (action.startsWith(basicSearchKindActionPrefix)) {
      final int? kindIndex = int.tryParse(
        action.substring(basicSearchKindActionPrefix.length),
      );
      if (kindIndex == null ||
          kindIndex < 0 ||
          kindIndex >= basicSearchKindQtOrder.length) {
        return;
      }
      // `n` 是 Qt `kinds = {song, album, playlist, artist}` 的下标
      // （`Qt/src/NativeHudSearch.cpp:66-76`），**不是**页面上那四列的显示序。
      _resetResultScroll();
      controller.setSearchKind(basicSearchKindQtOrder[kindIndex]);
      return;
    }
    if (action.startsWith(basicPortraitSearchTabActionPrefix)) {
      final int? tab = int.tryParse(
        action.substring(basicPortraitSearchTabActionPrefix.length),
      );
      if (tab == null ||
          tab < 0 ||
          tab >= portraitSearchKindActionOrder.length) {
        return;
      }
      final String kind =
          portraitSearchKindKeys[portraitSearchKindActionOrder[tab]];
      if (!controller.setSearchKind(kind)) {
        return;
      }
      _resetResultScroll();
      return;
    }
    // 分组条（Qt `music:group:<i>` = none/artist/album，只对曲目分类生效）。
    if (action.startsWith(portraitSearchGroupActionPrefix)) {
      final int? group = int.tryParse(
        action.substring(portraitSearchGroupActionPrefix.length),
      );
      if (group == null ||
          group < 0 ||
          group >= portraitSearchGroupKeys.length) {
        return;
      }
      _resetResultScroll();
      controller.setSearchGroup(portraitSearchGroupKeys[group]);
      return;
    }
    // 展开某个分组（Qt `music:expand:<percentEncoded 标题>`）。
    if (action.startsWith(portraitSearchExpandActionPrefix)) {
      final String title = Uri.decodeComponent(
        action.substring(portraitSearchExpandActionPrefix.length),
      );
      _resetResultScroll();
      controller.expandSearchGroup(title);
      return;
    }
    // 退出分组视图（Qt `music:group-back`）。
    if (action == portraitSearchGroupBackAction) {
      _resetResultScroll();
      controller.clearSearchGroup();
      return;
    }
    // 竖屏详情页的「随机播放 / 更多」：模式本身已在下方按词表接入
    // （player:mode:<x>），这枚旧的无载荷 'player:mode' 命中按 Qt 的
    // `NativeHudController.cpp` "mode" 分支循环切到下一个模式。
    if (action == 'player:mode') {
      final int next =
          (portraitQueueModes.indexOf(controller.queueMode) + 1) %
          portraitQueueModes.length;
      controller.setQueueMode(portraitQueueModes[next]);
      setState(() => _queueModesExpanded = false);
      return;
    }
    // 播放队列（Qt ResponsiveHudLayout::handleAction :430-490 与
    // NativeHudController.cpp 的 player 动作分派）：模式区展开/收起、四模式切换。
    if (action == basicQueueModesAction) {
      setState(() => _queueModesExpanded = !_queueModesExpanded);
      return;
    }
    if (action.startsWith(basicQueueModeActionPrefix)) {
      final String mode = action.substring(basicQueueModeActionPrefix.length);
      if (controller.setQueueMode(mode)) {
        // Qt handleAction：点模式 chip 后收起展开区（:486-489）。
        setState(() => _queueModesExpanded = false);
      }
      return;
    }
    // 队列行：选中并播放该行（Qt "queue" → player.play(queue.at(index), index=i)）。
    if (action.startsWith(basicQueueRowActionPrefix)) {
      final int? index = int.tryParse(
        action.substring(basicQueueRowActionPrefix.length),
      );
      if (index == null) {
        return;
      }
      unawaited(controller.playQueueIndex(index));
      return;
    }
    // 移除待播行（Qt "remove" → player.remove(index)；当前曲目由播放器拒绝）。
    if (action.startsWith(basicQueueRemoveActionPrefix)) {
      final int? index = int.tryParse(
        action.substring(basicQueueRemoveActionPrefix.length),
      );
      if (index == null) {
        return;
      }
      controller.removeFromQueue(index);
      return;
    }
    // 清空待播（Qt "clear" → player.clearUpcoming()；当前曲目继续播放）。
    if (action == basicQueueClearAction) {
      controller.clearUpcoming();
      return;
    }
    // 分类检索的结果行（见 basic_hud.dart 的 _portraitSearchRows）：
    // 专辑行打开该专辑列（Qt selectResult(open=true) 对非 song 走 enterDirectory），
    // 歌手/歌单行本仓库没有详情页，给可见反馈。
    if (action.startsWith(basicSearchAlbumActionPrefix)) {
      final String name = Uri.decodeComponent(
        action.substring(basicSearchAlbumActionPrefix.length),
      );
      // 专辑行的数据源就是当前状态里的专辑列表（专辑分类的命中项），按标题取回。
      SirenAlbum? album;
      for (final SirenAlbum candidate in controller.state.albums) {
        if (candidate.name == name) {
          album = candidate;
          break;
        }
      }
      if (album == null) {
        _setNotice('专辑已不在当前列表里');
        return;
      }
      unawaited(controller.enterAlbumColumn(album));
      _setModal('');
      return;
    }
    if (action.startsWith(basicSearchPlaylistActionPrefix)) {
      // 检索结果里的歌单行：插件平台把它当远端歌单打开（Qt `enterDirectory` 的
      // playlist 分支），标题从当前检索行里取——动作串只带 id，标题是展示用的。
      final String id = Uri.decodeComponent(
        action.substring(basicSearchPlaylistActionPrefix.length),
      );
      if (id.isEmpty) {
        return;
      }
      String title = '';
      int trackCount = 0;
      for (final Map<String, Object?> row in controller.state.searchRows) {
        if ('${row['id'] ?? ''}' != id) {
          continue;
        }
        title = '${row['title'] ?? ''}';
        trackCount = _intOf(row['trackCount']);
        break;
      }
      if (title.isEmpty) {
        _setNotice('歌单已不在当前结果里');
        return;
      }
      unawaited(() async {
        final String notice = await controller.enterRemotePlaylist(
          BasicLocalPlaylist(id: id, title: title, trackCount: trackCount),
        );
        if (!mounted) return;
        // 打开成功时 controller 已经把 `directory` 建好，状态串是「已打开：<标题>」——
        // 那也是非空 notice，不能拿它当失败信号；只有真没进目录才留在检索页。
        if (controller.state.directory == null) {
          _setNotice(notice.isEmpty ? '歌单暂无可播放曲目' : notice);
          return;
        }
        _setModal('');
        if (notice.isNotEmpty) {
          _setNotice(notice);
        }
      }());
      return;
    }
    // 详情页「↗ 歌手作品」（Qt `NativeHudDetail.cpp:175` 的 `music:artist:<i>`）：
    // i 是这首歌 `artists[]` 的下标。本仓库没有独立歌手页，用分类检索把该歌手的歌
    // 真列出来——比留一句「尚未接入」有用，也不伪造页面。
    if (action.startsWith(basicArtistActionPrefix)) {
      final int index =
          int.tryParse(action.substring(basicArtistActionPrefix.length)) ?? 0;
      final SirenSong? song = controller.state.song;
      final List<String> names = song == null
          ? const <String>[]
          : <String>[
              for (final String part in song.artist.split(' / '))
                if (part.trim().isNotEmpty) part.trim(),
            ];
      if (names.isEmpty) {
        return;
      }
      final String name = names[index.clamp(0, names.length - 1)];
      // 这条分支在通用收起逻辑之前提前 return，必须自己收操作面板。
      if (_songOptionsExpanded) {
        setState(() => _songOptionsExpanded = false);
      }
      // 真开歌手目录（Qt `MusicLibrary::openArtist` 的那条路）：插件平台按
      // `artists[i].id` 取该歌手作品，塞壬平台在本地曲库里筛。
      // 换歌手/新开一页都要回到列表顶部：沿用上一位歌手的滚动量会直接落到中段。
      setState(() => _artistScroll = 0);
      unawaited(controller.openArtistDirectory(name, artistIndex: index));
      _setModal('');
      return;
    }
    if (action == 'music:artist-tab:songs' ||
        action == 'music:artist-tab:albums') {
      // 曲目 / 发行专辑是两份不同的列表，滚动量不能串（串了会看到中段起头）。
      setState(() => _artistScroll = 0);
      controller.setArtistTab(action.endsWith(':albums') ? 'albums' : 'songs');
      return;
    }
    if (action.startsWith('music:artist-album:')) {
      final int index =
          int.tryParse(action.substring('music:artist-album:'.length)) ?? -1;
      if (index >= 0) {
        unawaited(controller.openArtistAlbum(index));
      }
      return;
    }
    if (action == 'music:wiki') {
      // Qt `ResponsiveHudLayout.cpp:455-470`：任何 `music:` 动作都收起操作面板。
      // 这条分支在通用收起逻辑之前提前 return，必须自己收，否则百科页会被面板压住。
      if (_songOptionsExpanded) {
        setState(() => _songOptionsExpanded = false);
      }
      unawaited(controller.openSongWiki());
      // 新开一首的百科从正文顶部起，不沿用上一首的滚动量。
      setState(() => _wikiScroll = 0);
      _setModal('wiki');
      return;
    }
    if (action == 'music:album-info') {
      if (_songOptionsExpanded) {
        setState(() => _songOptionsExpanded = false);
      }
      // 专辑 id 只能从当前曲目拿：`openAlbumInfo()` 不传参时回落到 `_album/_directory`，
      // 而详情页多半从收藏列/检索结果进，那两个是空的。
      final SirenSong? song = controller.state.song;
      final String albumId = song?.albumId ?? '';
      if (albumId.isEmpty) {
        _setNotice('这首歌没有关联专辑');
        return;
      }
      unawaited(
        controller
            .openAlbumInfo(
              albumId: albumId,
              title: song?.album ?? '',
              artist: song?.artist ?? '',
              cover: song?.cover ?? '',
            )
            .then((_) {
              if (!mounted) {
                return;
              }
              if (controller.albumInfoActive) {
                // 新开一页从顶部开始，不能沿用上一张专辑的滚动量。
                setState(() => _albumInfoScroll = 0);
                _setModal('album-info');
              } else {
                _setNotice(controller.albumInfoStatus);
              }
            }),
      );
      return;
    }
    if (action.startsWith('music:album-track:')) {
      if (_songOptionsExpanded) {
        setState(() => _songOptionsExpanded = false);
      }
      final int index =
          int.tryParse(action.substring('music:album-track:'.length)) ?? -1;
      final List<SirenSong> songs = controller.albumInfoSongs;
      if (index >= 0 && index < songs.length) {
        controller.closeAlbumInfo();
        _setModal('');
        unawaited(controller.openSong(songs[index]));
      }
      return;
    }
    if (action == 'music:official') {
      // Qt 只在 `capabilities.officialPlayback` 为真的平台给这个入口；Android 上没有
      // 官方客户端可跳，直接说清楚，不做假跳转。
      _setNotice('本机没有官方客户端入口');
      return;
    }
    if (action.startsWith(basicSearchArtistActionPrefix)) {
      // 歌手行：本仓库没有独立歌手页（Qt 的 artist 页由 wiki/artistAlbums 支撑），
      // 但「点歌手看他唱的歌」用现成的分类检索就能真给出来，不摆占位。
      final String name = Uri.decodeComponent(
        action.substring(basicSearchArtistActionPrefix.length),
      );
      if (name.isEmpty) {
        return;
      }
      controller.setSearchKind('song');
      unawaited(controller.setQuery(name));
      return;
    }
    // 音乐平台页（Qt `providerPage`）的入口与平台切换：`provider` 打开弹层，
    // `provider:<id>` 切到该平台。找不到就留可见反馈，不猜、不静默。
    if (action == 'provider') {
      // 每次重新打开平台页都从顶部起（Qt `openModal` 之后 arrange 会把
      // `m_scroll` 夹回上界，但不会保留上一次的位置）。
      if (_providerScroll != 0) {
        setState(() => _providerScroll = 0);
      }
      _setModal('provider');
      return;
    }
    if (action.startsWith(basicProviderSwitchPrefix)) {
      final String id = action.substring(basicProviderSwitchPrefix.length);
      // 点当前平台那行 = 什么都不用换：只收起弹层（Qt `providerCardsState()`
      // 的卡片点击对同一 id 只关窗，不重选、不重连）。
      if (id == _providerId) {
        _setModal('');
        return;
      }
      ProviderDescriptor? target;
      for (final ProviderDescriptor descriptor in _providers) {
        if (descriptor.id == id) {
          target = descriptor;
          break;
        }
      }
      final ProviderDescriptor? found = target;
      if (found == null) {
        _setNotice('未知平台：$id');
        return;
      }
      // Qt `MusicAccount::choose`（MusicAccount.cpp:200-330）：切换 = 停播 + 清空
      // 列表/选中态 + 落盘 `provider` + 重建服务 + 恢复账号会话。这里按同一顺序收口，
      // 少做一步就会出现「切了平台但列表还是上一个平台的」。
      _switchProvider(found);
      return;
    }
    // 歌单表单（Qt `music:create-playlist` / `music:rename-playlist` →
    // `music:create-playlist` 入口见 NativeHudMusic.cpp:314-317、rename :346-351）。
    // siren 是本地歌单，不需要登录；其它平台当前没有真网关，给可见反馈不伪造。
    if (action == 'music:create-playlist') {
      // 插件平台走服务端 `mutate("/playlist/create")`（网关有账号能力时）；
      // 塞壬仍走本机集合。两者都需要表单输入名字，所以都开同一个表单。
      final bool canCreate = controller.remoteSearchActive
          ? (_currentDescriptor?.capability('userPlaylists', fallback: true) ??
                true)
          : _providerId == 'siren';
      if (!canCreate) {
        _setNotice('当前平台不支持创建歌单');
        return;
      }
      setState(() {
        _playlistFormKind = PlaylistFormKind.create;
        _playlistFormId = '';
        _playlistFormStatus = '';
        _modal = PlaylistFormSpec.modalKind;
      });
      return;
    }
    if (action.startsWith('music:rename-playlist:')) {
      final String id = action.substring('music:rename-playlist:'.length);
      if (_providerId != 'siren' && !controller.remoteSearchActive) {
        _setNotice('当前平台不支持重命名歌单');
        return;
      }
      setState(() {
        _playlistFormKind = PlaylistFormKind.rename;
        _playlistFormId = id;
        _playlistFormStatus = '';
        _modal = PlaylistFormSpec.modalKind;
      });
      return;
    }
    if (action.startsWith('music:delete-playlist:')) {
      final String id = action.substring('music:delete-playlist:'.length);
      unawaited(
        controller.deletePlaylist(id).then((String notice) {
          if (!mounted) {
            return;
          }
          _setNotice(notice);
        }),
      );
      return;
    }
    // 「加入歌单」选择器（Qt `NativeHudMusic.cpp:483-486`：先开
    // `playlist-picker` 弹层，歌单列为空时再拉一次）。
    if (action == 'music:add-to-playlist') {
      setState(() {
        _playlistPickerNotice = '';
        _pickerScroll = 0;
      });
      _setModal('playlist-picker');
      return;
    }
    if (action.startsWith(portraitPlaylistPickPrefix)) {
      final String playlistId = action.substring(
        portraitPlaylistPickPrefix.length,
      );
      final String songId = controller.selectedSongId;
      unawaited(
        controller.addToPlaylist(playlistId, songId).then((String notice) {
          if (!mounted) {
            return;
          }
          setState(() => _playlistPickerNotice = notice);
          _notice(notice);
        }),
      );
      return;
    }
    // Qt `ResponsiveHudLayout::handle`（ResponsiveHudLayout.cpp:457-462）：
    // `mobile:song-options` 只翻转面板，任何 `music:`/`tab:` 动作都会把它收起。
    if (action == 'mobile:song-options') {
      setState(() => _songOptionsExpanded = !_songOptionsExpanded);
      return;
    }
    // `mv:` 也要收起：MV 面板是从这张操作面板里打开的，不收就两层叠在一起
    // （Qt 的 optionsSheet 只在 `m_song || m_lyricsPage` 时画，MV 打开后自然消失）。
    if (_songOptionsExpanded &&
        (action.startsWith('music:') ||
            action.startsWith('tab:') ||
            action.startsWith('mv:'))) {
      setState(() => _songOptionsExpanded = false);
    }
    // 喜欢开关（Qt `music:like` / `music:like-current`，
    // `MusicMutation.cpp:337`：`enabled = !liked` 再落一次写入）。两者都走
    // 控制器的本地收藏写入口，成功与否都以 `store.status` 回话上屏。
    if (action == 'music:like-current') {
      unawaited(
        controller.toggleLikeCurrent().then((String notice) {
          if (!mounted) {
            return;
          }
          _setNotice(notice);
        }),
      );
      return;
    }
    if (action == 'music:like') {
      // Qt 的 `music:like` 带的是选中曲目（`music.current`），不是播放曲目。
      final SirenSong? selected = controller.state.song;
      unawaited(
        controller.toggleLiked(selected?.id ?? '').then((String notice) {
          if (!mounted) {
            return;
          }
          _setNotice(notice);
        }),
      );
      return;
    }
    // 歌词偏移三条（Qt `player:lyrics-earlier/later/reset`，
    // `ResponsiveLyrics.cpp:246-252`：每步 0.2s）。状态行走控制器算好的文案。
    if (action == 'player:lyrics-earlier' || action == 'player:lyrics-later') {
      final double delta = action == 'player:lyrics-earlier' ? -200 : 200;
      unawaited(
        controller.shiftLyricsOffset(delta).then((String notice) {
          if (!mounted) {
            return;
          }
          _setNotice(notice);
        }),
      );
      return;
    }
    // 横屏「歌词偏移」浮层（Qt `modal == "lyrics-offset"`，
    // `NativeHudController.cpp:375-379`：同一条动作开/收）。浮层只挂在歌词面板上，
    // 所以关面板或离开歌词页时由宿主自己收起（见 _setModal 的清理）。
    if (action == 'player:lyrics-offset') {
      setState(() => _lyricsOffsetOpen = !_lyricsOffsetOpen);
      return;
    }
    // 「全局应用」把当前偏移写成默认（Qt `player:lyrics-apply-global`）。
    if (action == 'player:lyrics-apply-global') {
      unawaited(
        controller.applyGlobalLyricsOffset().then((String notice) {
          if (!mounted) {
            return;
          }
          _setNotice(notice);
          setState(() {});
        }),
      );
      return;
    }
    // 检索框右侧箭头（Qt `mobile:search-submit`，`NativeHudController.cpp:531-533`）：
    // 用**当前**关键词重新检索一次并把结果列表回顶。输入层的每次击键已经
    // 写进 `state.query`（见 _onSearchChanged），这里不再另取第二份文本。
    if (action == 'mobile:search-submit') {
      _resetResultScroll();
      unawaited(controller.setQuery(controller.state.query));
      return;
    }
    if (action == 'player:lyrics-reset') {
      unawaited(
        controller.resetLyricsOffset().then((String notice) {
          if (!mounted) {
            return;
          }
          _setNotice(notice);
        }),
      );
      return;
    }
    // 喜欢的歌曲整列开播（Qt `music:play-liked`，`NativeHudController.cpp:530-533`：
    // `showSource(1)` + `playDirectory(true)`）。
    if (action == 'mobile:play-liked') {
      unawaited(_playLiked());
      return;
    }
    // 收藏列卡片上的「▶ 全部」（Qt `ResponsiveHudPages.cpp:32-35` 的
    // `collectionPlayRoute(value)` = `mobile:play-collection:<json>` →
    // `MusicLibrary::playCollection`：只有 playlist/album 才动作，先取 detail 再
    // `loadQueue` + `start`）。竖屏网格把条目压成 `lane:index`，按 lane 取数据源。
    if (action.startsWith(basicPlayCollectionPrefix)) {
      final List<String> parts = action.split(':');
      final int? lane = parts.length >= 4 ? int.tryParse(parts[2]) : null;
      final int? index = parts.length >= 4 ? int.tryParse(parts[3]) : null;
      if (lane == null || index == null) {
        _notice(basicUnimplementedPrefix + action);
        return;
      }
      unawaited(_playCollection(lane, index));
      return;
    }
    if (action == 'music:enqueue' || action == 'music:play-next') {
      final bool next = action == 'music:play-next';
      unawaited(
        controller.enqueueCurrent(next: next).then((String notice) {
          if (!mounted) {
            return;
          }
          _setNotice(notice);
        }),
      );
      return;
    }
    // 收藏列（Qt compact `saved`）：`mobile:mine` 进喜欢列，`music:collection:<lane>`
    // 切列并清空滚动（`ResponsiveHudLayout.cpp:455-464`）。
    if (action == 'mobile:mine' || action == 'saved') {
      // Qt 两个动作都只把 `m_savedOverview` 置真（`mobile:mine` 顺带清滚动）。
      // 关键：**清所有滚动量**。两套几何（总览行 / 封面网格）各自记账，
      // 只清 `_savedScroll` 会让 `_galleryScroll` 留在上一列的偏移上。
      setState(() {
        _savedOverview = true;
        _savedScroll = 0;
        _galleryScroll = 0;
      });
      _setModal('saved');
      // 进总览必须回到第一列：Qt 的 `saved` 由上层的 `musicCollection =
      // max(1, selectedLane)` 决定，而 Flutter 侧 `_savedLane` 是上个页面的
      // 陈旧值（刚从「收藏专辑」返回时是 4）。不复位就会「回到我的音乐，
      // 但里面还是收藏专辑的列、还是那一列的提示串」。
      if (_savedLane != 1) {
        setState(() => _savedLane = 1);
      }
      unawaited(controller.selectLane(1));
      return;
    }
    if (action.startsWith(basicCollectionActionPrefix)) {
      final int? lane = int.tryParse(
        action.substring(basicCollectionActionPrefix.length),
      );
      if (lane != null && lane >= 1 && lane <= 4) {
        // 保留真实 lane：Qt 的 `music:collection:<lane>` 只把 `m_savedOverview`
        // 置假、清滚动，**不改列**（ResponsiveHudLayout.cpp:483-486）。旧实现
        // 写成 `_savedLane = lane >= 2 ? 2 : 1` 把 lane 3/4 折叠成 2，于是点
        // 「收藏专辑」永远画成「我的歌单」。
        setState(() {
          _savedLane = lane;
          _savedOverview = false;
          // 换列即复位两套滚动量（Qt 同一个 `m_scroll = 0`）。
          _savedScroll = 0;
          _galleryScroll = 0;
        });
        _setModal('saved');
        unawaited(controller.selectLane(lane));
      }
      return;
    }
    if (action == 'settings') {
      _setModal('settings');
      return;
    }
    // 插件：入口 'plugins'（设置页末尾的那张卡）+ 全部 'plugin:*' 动作。
    if (action == 'plugins' || action.startsWith('plugin:')) {
      unawaited(_onPluginAction(action));
      return;
    }
    final String? notice = _route(action);
    if (!mounted) {
      return;
    }
    // 只动动作槽：资源失败横幅不受点击影响（见 _resourceNotice 的注释）。
    _setNotice(notice);
  }

  /// 打开播放队列（Qt `openModal("player")`，NativeHudController.cpp）。
  ///
  /// 每次打开都把面板首行重置到当前曲目（Qt `queueOffset = max(0, queue.indexOf(current))`，
  /// 再 clamp 到 maximumOffset）；竖屏的滚动量交给页面按同一规则推算。
  void _openQueue() {
    if (!mounted) {
      return;
    }
    final int current = controller.state.queueIndex;
    final int count = controller.state.queue.length;
    setState(() {
      _queueOffset = current < 0 ? 0 : current;
      _queueOffset = _queueOffset.clamp(0, queueModalMaximumOffset(count));
      // 竖屏滚动量交回 null，让页面按 Qt `newScope` 规则「当前行置顶」重算；
      // 用户在本页拖过之后才用真值（关掉再开也归零，与 Qt openModal 一致）。
      _queueScroll = null;
      // Qt openModal("player") 不展开模式区（那是 `mobile:queue-modes` 的态）。
      _queueModesExpanded = false;
    });
    _setModal('queue');
  }

  /// 弹层开关。Qt 打开检索弹层时把 m_music->keyword 灌进输入框且【不】发检索
  /// （Qt/src/NativeHudController.cpp:117-119）；本外壳对应为 [_textInput] 把
  /// state.query 交给 Overlay，同样不调 setQuery。关闭也不清 controller 的 query
  /// （Qt closeModal 只清 editingSetting，NativeHudController.cpp:132-143，清理在
  /// :138-140；:145 起已是 setQuery）。
  /// 选项面板末尾的「专辑 / 时长」摘要（Qt `m_song->album + " / " + m_song->duration`）。
  String _songOptionsDetail(BasicViewState state) {
    final SirenSong? song = state.song;
    if (song == null) {
      return '';
    }
    final String album = song.album.isEmpty ? sirenUnknownTitle : song.album;
    final String duration = song.durationMs <= 0
        ? '--:--'
        : '${(song.durationMs ~/ 60000).toString().padLeft(2, '0')}:'
              '${((song.durationMs ~/ 1000) % 60).toString().padLeft(2, '0')}';
    return '$album / $duration';
  }

  /// 选项面板的详情正文（Qt `source["detailBody"]`）。本机没有独立的详情长文，
  /// 用曲目元信息组一条可读段落，不编造来源。
  String _songOptionsDetailBody(BasicViewState state) {
    final SirenSong? song = state.song;
    if (song == null) {
      return '';
    }
    // 插件的 artist 串常带尾随分隔符，与列表行共用同一套清洗。
    final String artist = basicCleanArtist(song.artist);
    final List<String> parts = <String>[
      if (artist.isNotEmpty) artist,
      if (song.album.isNotEmpty) song.album,
      // 平台名取自当前描述符（Qt 的详情页底注是 `providerName`，
      // 插件平台下写死「塞壬唱片」会把曲目张冠李戴）。
      _currentDescriptor?.name ?? '塞壬唱片',
    ];
    return parts.join(' · ');
  }

  void _setModal(String modal) {
    if (_modal == modal || !mounted) {
      return;
    }
    // 离开检索页就收键盘，否则输入层会一直挂在新页面上。
    if (modal != 'search') {
      _textInputKey.currentState?.unfocusAll();
    }
    // Qt openModal 会 cacheMessage.clear()（Qt/src/NativeHudController.cpp:95）：
    // 开弹层时旧的动作反馈必须收起，否则「尚未接入」的提示会挂在搜索框上。
    // 资源失败横幅是另一槽（_resourceNotice），与弹层无关，不跟着清。
    setState(() {
      _modal = modal;
      // 换页/关弹层时歌词偏移浮层必须跟着收：它只属于歌词面板那一层，
      // 留在其它页面上会变成一个没有主人的浮块。
      if (modal != 'lyrics') {
        _lyricsOffsetOpen = false;
      }
    });
    if (modal.isNotEmpty) {
      // 收起提示时同时取消计时器：否则到点后还会再 setState 一次。
      _clearNotice();
    }
  }

  /// 喜欢的歌曲整列开播（Qt `music:play-liked`：
  /// `MusicLibrary::playDirectory(true)` 从该列第一个开始放）。
  Future<void> _playLiked() async {
    final BasicController active = controller;
    if (active.state.directory != null) {
      // 目录里没有「喜欢的歌曲」这一列，先退出去再切列（Qt 同序：
      // `showSource(1)` 内部会 `leaveDirectory`）。
      await active.back();
    }
    await active.selectLane(1);
    // 插件平台的「喜欢的歌曲」是服务端 likedIDs（`serverLikedSongs`），不能读本地集合。
    final List<SirenSong> rows = active.remoteSearchActive
        ? active.serverLikedSongs
        : active.likedSongs;
    if (rows.isEmpty) {
      _notice('还没有喜欢的歌曲');
      return;
    }
    await active.openSong(rows.first, play: true);
    _notice('开始播放喜欢的歌曲');
  }

  /// 收藏列卡片「▶ 全部」：整张歌单/专辑从第一首开播。
  ///
  /// Qt `MusicLibrary::playCollection`（`Qt/src/MusicLibrary.cpp:1209-1260`）
  /// 只接受 `kind == "playlist" || kind == "album"`，取 detail 后
  /// `loadQueue(ids, songs)` + `start(0)`；本地集合直接用 `local->tracks(value)`。
  /// 这里复用同一条 `enterRemotePlaylist`（它已经建目录并落到首曲），差别只在
  /// 打开后要**顺带开播**。
  Future<void> _playCollection(int lane, int index) async {
    final BasicController active = controller;
    if (lane == 3) {
      final List<BasicLocalPlaylist> rows = active.remoteSearchActive
          ? active.serverCollectedPlaylists
          : active.localPlaylists;
      if (index < 0 || index >= rows.length) {
        _notice('歌单已不在收藏列表里');
        return;
      }
      final String notice = active.remoteSearchActive
          ? await active.enterRemotePlaylist(rows[index])
          : await active.enterLocalPlaylist(rows[index]);
      if (!mounted) {
        return;
      }
      if (notice.isNotEmpty) {
        _setNotice(notice);
      }
      final List<SirenSong> songs = active.state.directory?.songs ?? const <SirenSong>[];
      if (songs.isEmpty) {
        return;
      }
      // 「▶ 全部」= 从第一首开始出声：只切列不播等于点了没反应。
      await active.openSong(songs.first, play: true);
      if (!mounted) {
        return;
      }
      _notice('开始播放：${rows[index].title}');
      return;
    }
    if (lane == 4) {
      final List<SirenAlbum> rows = active.remoteSearchActive
          ? active.serverAlbums
          : active.state.albums;
      if (index < 0 || index >= rows.length) {
        _notice('专辑已不在收藏列表里');
        return;
      }
      await active.enterAlbumColumn(rows[index], play: true);
      if (!mounted) {
        return;
      }
      _notice('开始播放：${rows[index].name}');
      return;
    }
    _notice('$basicUnimplementedPrefix mobile:play-collection:$lane:$index');
  }

  /// 动作反馈单写口（见 [_actionNotice] 的两槽说明）。
  ///
  /// 所有一次性提示都必须从这里走：直接 `setState(() => _actionNotice = ...)`
  /// 会把提示永久挂在底部（用户报的「黑色 toast 不会自动消失」就是这么来的），
  /// 因为它绕过了 [_scheduleNoticeDismiss]。
  void _notice(String text) => _setNotice(text);

  /// 每次写动作反馈都重启一次消失计时器：连续点击时最后一条提示从头计时。
  void _scheduleNoticeDismiss() {
    _noticeTimer?.cancel();
    _noticeTimer = Timer(_noticeResidence, () {
      if (!mounted) {
        return;
      }
      _clearNotice();
    });
  }

  /// 写一条一次性提示并重新计时。传 null 表示主动收起（不重启计时器）。
  void _setNotice(String? text) {
    if (!mounted) {
      return;
    }
    setState(() => _actionNotice = text);
    if (text == null) {
      _noticeTimer?.cancel();
      return;
    }
    _scheduleNoticeDismiss();
  }

  /// 收起当前提示（计时器到点或界面切换时用）。
  void _clearNotice() {
    _noticeTimer?.cancel();
    if (!mounted || _actionNotice == null) {
      return;
    }
    setState(() => _actionNotice = null);
  }

  // ── TextInputPorts（lib/hud/input/text_input_overlay.dart:361-391）────────────
  //
  // 输入层只在这里落地一次。composing / commit 的去重由 Overlay 自己的
  // TextCommitTracker 负责（text_input_overlay.dart:487-505：acceptText 与上一份
  // 已提交文本相同就返回 null、程序化回填后 resetTo），所以这里【不得】再加第二层
  // 去重——加了会把真实的组合态二次提交吞掉（中文输入法最典型）。

  /// Overlay.qml:549 → rhine.action("close-modal")：回到命中层。
  @override
  void action(String action) => _onAction(action);

  /// Overlay.qml:540（onTextEdited）→ Engine::query → NativeHud::setQuery
  /// （Qt/src/Engine.cpp:1022-1025、NativeHudController.cpp:145-163）。
  /// 真实检索入口只有 [BasicController.setQuery]，这里不做节流、不去重：
  /// Qt 的 setQuery 也不因取词相同而跳过（重新计时 700ms 再搜一次）。
  @override
  void query(String text) {
    // 不在外壳再加 700ms 计时器：Qt 把整次 m_music->search 推迟 700ms ——
    // schedule(700) 的 lambda 里才调 search（NativeHudController.cpp:145-163，:153
    // 起），在 lambda 真正执行前不发起任何检索，且没有 provider 条件；本版
    // BasicController.setQuery 的本地过滤与 publish 立即生效
    // （lib/basic/siren_controller.dart:183-205）。
    //
    // 这是【已知的可见时序差异】：Qt 的结果列表在最后一次击键后约 700ms 才更新，
    // 本版立即更新。外壳再加计时器会变成第二份时间源，并与 700ms 后的真实检索
    // 双触发，故不加，只记录差异。
    unawaited(controller.setQuery(text));
  }

  /// Overlay.qml:550-552 → Engine::searchAccepted（Qt/src/Engine.cpp:1006-1012）。
  /// 新的一次检索（回车/点检索）→ 结果列表回到顶部。
  void _resetResultScroll() {
    if (_resultScroll == 0) {
      return;
    }
    setState(() => _resultScroll = 0);
  }

  @override
  void searchAccepted(String text, {required bool control}) {
    if (control) {
      // Qt 带 Control 时把回车交给键盘通路（NativeHudController.cpp:905-907 →
      // m_music->play()，播放当前队列项）。BasicController 有真实 play()
      // （lib/basic/siren_controller.dart:965），不再用 toggle 顶替、也不再只弹提示。
      unawaited(controller.play());
      return;
    }
    _resetResultScroll();
    unawaited(controller.setQuery(text));
  }

  /// 账号表单（发送验证码 / 提交）在本外壳不可达：formVisible 只在
  /// modal ∈ {login, playlist-form} 时为真（text_input_overlay.dart 的
  /// TextInputStageState.formVisible），而本预览只有 '' 与 'search' 两个 modal，
  /// 账号三平台保持暂停。空实现是“不可达”，不是伪造动作；将来接登录必须换真实调用。
  @override
  void submitForm(String account, String captcha) {
    // 登录弹层（modal == 'login'）打开时 `formVisible` 为真，这个入口才可达。
    final LoginController? login = _loginController;
    if (login == null) {
      return;
    }
    unawaited(login.submitCode(account, captcha));
  }

  @override
  void sendLoginCode(String phone) {
    final LoginController? login = _loginController;
    if (login == null) {
      return;
    }
    unawaited(login.sendCode(phone));
  }

  /// 设置编辑框同理不可达（editingSetting 恒为 false，设置页未接入）。
  @override
  void settingEditText(String text) {}

  @override
  void settingEditAccepted() {}

  @override
  void settingEditCancel() {}

  /// Overlay.qml:541-548（隐藏分支 :546）：输入框隐藏时 inputLayer.forceActiveFocus()，
  /// 把焦点交回 HUD 输入层（Qt 侧由 QML 焦点作用域实现）。
  ///
  /// 这里不能只 unmount 焦点：Qt 是「交还」，不是「丢掉」——直接 unfocus 会让
  /// 关框后没有任何节点持焦点，硬件键盘/遥控器导航断掉。
  @override
  void focusInputLayer() {
    if (!_hudFocusNode.hasFocus) {
      _hudFocusNode.requestFocus();
    }
  }

  /// HUD 记的舞台字段矩形 → 输入层的窗口逻辑矩形。
  ///
  /// `PortraitCanvas.field` 存的是 `网格坐标 × unit`（舞台内坐标，原点在 HUD 画布左上），
  /// 输入层乘 `stageScale` 后落在窗口坐标系；两者差一个舞台原点下移量
  /// （`PortraitStage` 的 `Padding(top: containerTop * stageScale)`，与
  /// `StageGeometry.originY` 同源）。
  Rect? _shiftedField(String name, StageGeometry geometry) {
    final Rect? field = _frameFields[name];
    if (field == null) {
      return null;
    }
    return geometry.originY == 0
        ? field
        : field.shift(Offset(0, geometry.originY));
  }

  /// 把输入层铺到窗口级。
  ///
  /// Overlay.qml:528-531 的 x / y / width 是「舞台值 × stageScale」的**逻辑像素**，
  /// 和 HUD 面板同处一个窗口坐标系。PortraitStage 的子树活在舞台单位里（外面套了
  /// Transform.scale，lib/ui/layout/portrait_stage.dart:34-150），把 Overlay 挂进去
  /// 会再乘一次 stageScale（竖屏 s≈0.38 时框只剩 1/2.6），所以挂在 Scaffold body 的
  /// Stack 上，用 [TextInputStageState.fromGeometry] 拿同一份 scale。
  ///
  /// [geometry] 为 null 表示竖屏首帧还没接管到作用域里的实例：这一帧不铺，第二帧再来。
  Widget? _textInput(
    BasicViewState state, {
    required StageGeometry? geometry,
    bool portrait = false,
  }) {
    if (geometry == null) {
      return null;
    }
    // playlist-form（创建/重命名歌单）的输入框几何来自 `PlaylistFormLayout`
    // （Overlay.qml:355-484 的 formFields），不是检索框；这里退回 null 让
    // `PlaylistFormLayer` 自己挂那份 TextInputOverlay（它已内置）。
    if (_modal == PlaylistFormSpec.modalKind) {
      return null;
    }
    final Rect rect = _searchInputStageRect(geometry, portrait: portrait);
    // 竖屏的舞台原点被 PortraitStage 下移了 originY 个舞台单位（状态栏带，
    // lib/ui/layout/portrait_stage.dart:34-150 的 Padding(top: containerTop*stageScale)），
    // 而 Overlay 的 y 是「舞台值 × stageScale」、不带原点（Overlay.qml:529）。
    // 把 originY 折进舞台 y 才是 Qt 那个「y 从 HUD 原点量起」的坐标；横屏 originY
    // 恒为 0（StageGeometry 默认值），数字与 Qt 逐字相同。
    final double stageY = rect.top + geometry.originY;
    // 检索框的框高与字号按 393 网格量；不传会用 QML 缺省的 54 / 22，字小且贴框上沿。
    final double compactUnit = HudScale.portraitUnit(
      geometry.stageWidth,
      geometry.stageScale,
    );
    // 详情/歌词页是整页绘制，输入层必须退场，否则检索框会残留在封面上。
    final bool songPage =
        state.song != null &&
        (state.phase == BasicPhase.detail || state.phase == BasicPhase.lyrics);
    return TextInputOverlay(
      key: _textInputKey,
      state: TextInputStageState.fromGeometry(
        geometry,
        modal: songPage ? '' : _modal,
        // Qt/src/NativeHud.cpp:184-186 的 inputX / inputY / inputWidth（舞台单位），
        // 检索分支见 :154-157（:158 是 bounds 返回）。
        inputX: rect.left,
        inputY: stageY,
        inputWidth: rect.width,
        inputHeight: portrait ? 44.0 * compactUnit : null,
        inputFontSize: portrait ? 14.0 * compactUnit : null,
        // 竖屏登录页的短信两栏：按 HUD 画出来的矩形摆输入层，否则输入层用
        // 横屏 QML 常量（Overlay.qml:387-390 / 447-450），竖屏里根本看不见。
        //
        // 必须补 [StageGeometry.originY]：`PortraitCanvas.field` 记的是**舞台内**网格坐标
        // （`y*unit`，不含状态栏那一段），而输入层画在 Scaffold body 的窗口坐标里；
        // 舞台被 PortraitStage 下移 originY 个舞台单位（portrait_stage.dart:106-108）。
        // 少这一步，输入的文字会比 HUD 画的框高出一整个状态栏带（真机 f4：字压在
        // 「手机号码（中国大陆）」label 上、框是空的）。检索框在 :4591 早就补了，
        // 表单三处漏掉。
        formFieldRect: portrait && _modal == 'login'
            ? _shiftedField('account', geometry)
            : null,
        formCaptchaRect: portrait && _modal == 'login'
            ? _shiftedField('captcha', geometry)
            : null,
        // 竖屏的字段底与两个按钮都由 HUD 画布画（`portrait_pages_login.dart` 的
        // `c.fill`/`c.border` 与琥珀「登录 →」）。输入层若照 QML 常量再画一份，
        // 会得到压在标题上的整宽色带 + 叠在琥珀按钮上的灰绿小按钮（真机 e3）。
        formButtonsExternal: portrait && _modal == 'login',
        // 竖屏的短信两框由 HUD 画成整框矩形，文字必须再靠 14 网格的内边距离开左边线，
        // 与检索框（18/14）取同一套常量；横屏的 14 已由矩形起点表达，这里不传。
        formFieldInset: portrait && _modal == 'login'
            ? TextInputMetrics.formInset * compactUnit
            : null,
        // `loginMethod` 是表单的开关：`formVisible` 只在选中的方式 id 是 `phone`
        // 时为真（text_input_overlay.dart:231-233，对应 Overlay.qml:357 的
        // `loginMethod === "phone"`）。不传这一项，手机号与验证码两栏永远不画，
        // 竖屏点「手机号登录」看到的是一张只有二维码的空面板。
        loginMethod: _modal == 'login'
            ? (_loginController?.state.methodId ?? '')
            : '',
        loginBusy: _loginController?.state.loading ?? false,
        smsRetrySeconds: _loginController?.smsRetrySeconds ?? 0,
        // 本预览不播 Qt 的 0.3s 淡入 / 0.2s 淡出（Qt/src/UiMotion.cpp:101-120，
        // SurfaceMotion::set：shown duration 0.3 :112、hidden 0.2 :114，reduced 时
        // duration 0 瞬变）：打开即全不透明，关闭即不可见，属明示的未实现动画。
        // modalOpacity 同时是 QML 里输入框自身的 opacity（Overlay.qml:535），
        // 给 0 会让已经 visible 的框彻底透明——所以按弹层状态二值化。
        modalOpacity: _modal.isEmpty ? 0.0 : 1.0,
        // Qt NativeHudController.cpp:117-119：检索弹层打开时输入框取 m_music->keyword。
        query: state.query,
        dark: state.dark,
        // BasicGlyphPorts 没有 fontFamily getter（basic_hud_resources.dart:133-140 只暴露
        // glyphs/text 与各端口方法），字体族直接用常量（basic_hud_resources.dart:32）。
        rhineFontFamily: basicRhineMiSansFamily,
      ),
      ports: this,
    );
  }

  /// Qt/src/NativeHud.cpp:140-158（modalBounds，检索分支 :154-157）+ :184-186
  /// （input 矩形），逐项照抄；[stageWidth] 是舞台宽（= StageGeometry.stageWidth
  /// = HudStage.width）。
  ///
  /// libraryToolbarActionWidth() 只在 modal == 'saved' 时非 0
  /// （Qt/src/NativeHudLibrary.cpp:60-72），检索弹层恒为 0，所以 inputWidth 就是
  /// modalWidth - 106。height 54 是 QML 常量（Overlay.qml:531），由 Overlay 自己固定，
  /// 这里只填以保持矩形完整。
  static Rect _searchInputStageRect(
    StageGeometry geometry, {
    required bool portrait,
  }) {
    final double stageWidth = geometry.stageWidth;
    if (portrait) {
      // 竖屏检索页（lib/hud/portrait/portrait_pages_library.dart 的
      // `field('search', Rect.fromLTWH(58, top, c.gridWidth - 78, 44))`）用的是网格坐标；
      // 这里把同一份网格矩形换回舞台单位，输入层就贴在画出来的框上。
      // 网格宽随 DPI 适配变化（比 393 宽），必须和绘制同源取 portraitGridWidth。
      final double unit = HudScale.portraitUnit(
        stageWidth,
        geometry.stageScale,
      );
      final double gridWidth = HudScale.portraitGridWidth(
        stageWidth,
        geometry.stageScale,
      );
      final double stageHeight = geometry.stageScale > 0
          ? geometry.logicalHeight / geometry.stageScale
          : 852.0 * unit;
      final double gridHeight = unit > 0 ? stageHeight / unit : 852.0;
      final double top = math.min(126.0, gridHeight * .22);
      return Rect.fromLTWH(
        58.0 * unit,
        top * unit,
        (gridWidth - 78) * unit,
        44.0 * unit,
      );
    }
    final double modalWidth = math.min(
      stageWidth - 100.0,
      math.max(760.0, math.min(1000.0, stageWidth * 0.5 - 59.0)),
    );
    final double left = stageWidth - modalWidth - 59.0;
    return Rect.fromLTWH(
      left + 53.0,
      122.0 + 180.0,
      math.max(0.0, modalWidth - 106.0),
      54.0,
    );
  }

  /// 接管竖屏那份 [StageGeometry]（只存引用，不重算 scale）。
  ///
  /// [StageGeometry] 没有 operator==（lib/hud/input/hit_layer.dart:55-150），
  /// 所以按字段比较：值相同就不 setState，避免 PortraitStage 每帧新造实例
  /// 引起的无限重建。
  void _adoptPortraitGeometry(StageGeometry geometry) {
    final StageGeometry? current = _portraitGeometry;
    if (current != null &&
        current.stageScale == geometry.stageScale &&
        current.logicalWidth == geometry.logicalWidth &&
        current.logicalHeight == geometry.logicalHeight &&
        current.originY == geometry.originY) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (!mounted) {
        return;
      }
      setState(() => _portraitGeometry = geometry);
    });
  }

  /// 硬件键 → HUD 动作。Overlay.qml:118-120 / Engine.cpp:952-1012 /
  /// NativeHudController.cpp:887-943 的接线点。
  ///
  /// 只在这个焦点节点持焦时生效：检索框是**兄弟**节点（不是祖先链），输入法
  /// 持焦期间按键不会冒泡到这里，所以不抢输入框的 Return/Escape。
  KeyEventResult _onHudKeyEvent(FocusNode node, KeyEvent event) {
    // 查看器开着时 HUD 键路由整块让位：Esc 只关查看器（NativeViewer.cpp:132-134
    // "Escape 即使在网格没装载时也关"），不往下走 HUD/settings 的键。
    if (_coverViewer != null) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape) {
        _requestCloseCoverViewer();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final EngineKeyOutcome outcome = _engineKeyRouter.keyEvent(
      basicHudKeyEvent(
        event,
        command: keyboard.isControlPressed || keyboard.isMetaPressed,
      ),
    );
    // Qt 把 Engine::keyEvent 的返回值直接赋给 event.accepted（Overlay.qml:118-120）；
    // 与 consumed 不是同一个东西：frameEmpty 时 HUD 不动作但 Engine 仍返回 true。
    return outcome.accepted ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  /// NativeHud::key(...)：Qt 里 settingsScroll / desktopLyricsScroll 是 NativeHud
  /// 的成员变量，本外壳把 settingsScroll 换成真实滚动存储的读-改-写。
  HudKeyOutcome _dispatchHudKey(String value, bool command) {
    _keyScrollOffsets.settingsScroll = _settingsScroll.value;
    final HudKeyOutcome outcome = _keyRouter.key(
      _hudKeySnapshot(),
      _keyScrollOffsets,
      value: value,
      command: command,
    );
    if (outcome.region == 'settings') {
      // 步进被 clamp 在真实 maxScrollExtent 上，再写回面板的滚动存储（面板 jumpTo）。
      _settingsScroll.value = _keyScrollOffsets.settingsScroll;
    }
    if (outcome.region == 'settings' || outcome.region == 'desktop-lyrics') {
      setState(() {});
    }
    return outcome;
  }

  /// NativeHud 的状态投影。基础外壳没有 3D viewer 键域（viewer 键盘归 Qt 场景），
  /// 只有设置/桌面歌词两个弹层是滚动域；本外壳的 _modal 只有 ''/'search'/'settings'
  /// 与唱片确认弹层，故内容高度按 0 传（无弹层时用不到）。
  HudKeySnapshot _hudKeySnapshot() {
    final BasicViewState state = controller.state;
    return HudKeySnapshot(
      frameEmpty: state.phase == BasicPhase.boot,
      modal: _modal,
      closing: false,
      viewer: false,
      // NativeHudController.cpp:891-897 把 contentBottom - settingsViewportTop 当作
      // 「内容高度」再减视口高求上界，所以这里按同一算法反推：
      // contentBottom = viewportTop + 真实内容高（= maxScrollExtent + 视口高）。
      settingsContentBottom: _settingsScrollMaximum.value > 0
          ? HudWheelConstants.settingsViewportTop +
                _settingsScrollMaximum.value +
                (HudWheelConstants.settingsViewportBottom -
                    HudWheelConstants.settingsViewportTop)
          : 1600.0,
      desktopLyricsContentBottom: 0,
    );
  }

  /// 命中动作 → controller 调用；返回 null 表示已分派，返回文案表示这是
  /// 可见的“尚未接入”反馈（不静默 no-op、不伪造功能、不复制 controller）。
  String? _route(String action) {
    final BasicViewState state = controller.state;
    // 'player:lyrics-retry' 是歌词面板的重试热区（94 已上线），与 retry 同一条重读路径。
    if (action == 'retry' || action == 'player:lyrics-retry') {
      unawaited(controller.retry());
      return null;
    }
    // 'music:parent' 是 HUD 返回键（archive_page.dart 一级返回），与 back 同一条路径。
    if (action == 'back' || action == 'music:parent') {
      unawaited(controller.back());
      return null;
    }
    if (action == 'player:toggle') {
      unawaited(controller.togglePlay());
      return null;
    }
    // 播放器传输：只有 player:prev / player:next 才推播放队列
    // （Qt/src/NativeApplication.cpp:202-203 的 music.player.next）。
    if (action == 'player:prev') {
      unawaited(controller.previous());
      return null;
    }
    if (action == 'player:next') {
      unawaited(controller.next());
      return null;
    }
    // 竖屏详情页的传输键按详情页所在列表换曲，不推进播放队列。
    if (action == 'music:detail-prev') {
      unawaited(controller.playDetailSibling(-1));
      return null;
    }
    if (action == 'music:detail-next') {
      unawaited(controller.playDetailSibling(1));
      return null;
    }
    // HUD 的 ↑/↓ 是**逐项选曲**，不是播放器换曲（Qt/src/NativeHud.cpp:465/478 →
    // NativeHudController.cpp:655-660 → MusicLibrary::next(±1)，只动选中与滚动窗口）。
    if (action == 'prev' || action == 'next') {
      unawaited(controller.stepLibrarySelection(action == 'next' ? 1 : -1));
      return null;
    }
    // player:lyrics 仍是歌词面板；player:open 改开播放队列（Qt
    // NativeHudController.cpp 的 "open"：已经在队列页就关闭，否则打开并把
    // 当前曲目置顶）。竖屏点播放条、横屏点播放条中部都命中这一枚。
    if (action == 'player:lyrics') {
      // 进歌词页重新开始跟随当前行（Qt 在 `newScope` 里把 `m_followLyrics` 复位
      // 成真、`m_lyricScroll` 归零：ResponsiveHudLayout.cpp:80-85）。
      if (_lyricsScroll != null) {
        setState(() => _lyricsScroll = null);
      }
      unawaited(controller.openLyrics());
      return null;
    }
    if (action == 'player:lyrics-follow') {
      // Qt `NativeHudController.cpp` 的「回到当前句」：把歌词滚动拉回当前行。
      // 竖屏歌词页有独立滚动量（`_lyricsScroll`），所以要把跟随态恢复成 null 才会
      // 重新按当前行居中；横屏歌词面板每帧都按 `activeLine` 居中重画
      // （`paintLyricsPanel` 没有独立滚动量），天然就在当前句上。
      if (_lyricsScroll != null) {
        setState(() => _lyricsScroll = null);
      }
      return null;
    }
    if (action == 'player:open') {
      if (_modal == 'queue') {
        _setModal('');
        return null;
      }
      _openQueue();
      return null;
    }
    // 竖屏底栏播放条的文字区：进正在播放那首的详情页，不打断播放（`openSong(play: false)`）。
    // 队列由播放条上独立的队列键负责。
    if (action == 'player:detail') {
      final SirenSong? track = state.playingTrack ?? state.song;
      if (track == null) {
        return '还没有可打开的曲目';
      }
      if (_modal.isNotEmpty) {
        _setModal('');
      }
      unawaited(controller.openSong(track, play: false));
      return null;
    }
    // 歌词/评论不可用时发提示动作；塞空串会被 `PortraitCanvas.hit` 直接跳过，成了死键。
    if (action == portraitSongHintLyrics ||
        action == portraitSongHintComments) {
      final bool wantLyrics = action == portraitSongHintLyrics;
      final SirenSong? detail = state.song;
      if (detail == null) {
        return wantLyrics ? '先选一首曲目，再看歌词' : '先选一首曲目，再看评论';
      }
      final String playingId = state.playingTrack?.id ?? '';
      if (playingId.isEmpty || playingId != detail.id) {
        // 歌词/评论都挂在**正在播放**的曲目上（Qt compact `song()` 同样只在
        // `selectedSongIsCurrent` 时给歌词入口），不是本页曲目的属性。
        return wantLyrics ? '先播放这首曲目，再看歌词' : '先播放这首曲目，再看评论';
      }
      return wantLyrics ? '这首歌暂时没有歌词' : '当前平台不支持评论';
    }
    // 横屏播放条上的 MV 键（Qt `PlayerBar.cpp:277-282` 发 `player:mv`，Qt 侧由
    // `NativeHud::playerAction` 转成 `mvRequested`）。本仓库没有独立的 MV 窗口，
    // 直接走与竖屏「更多 → 关联 MV」同一个弹层：先记下当前是否在播（MV 会抢音频
    // 焦点），再按**正在播放**的曲目去取 MV 版本（播放条上的 MV 键属于当前音轨，
    // 不是详情页选中的那一行）。
    if (action == 'player:mv') {
      final MvController? mv = _mvController;
      if (mv == null) {
        return 'MV 尚未接入：播放服务未就绪';
      }
      final String playingId = controller.state.playingTrack?.id ?? '';
      if (playingId.isEmpty) {
        return '当前没有正在播放的曲目';
      }
      _mvResumeAfterClose = controller.state.playing;
      unawaited(_syncMv());
      // 每次打开都从版本表顶部起（`_mvScroll` 是上个 MV 的列表位置）。
      if (_mvScroll != 0) {
        setState(() => _mvScroll = 0);
      }
      _setModal('mv');
      unawaited(mv.refresh(trackId: playingId, force: true));
      return null;
    }
    if (action == 'player:lyrics-close') {
      unawaited(controller.closeLyrics());
      return null;
    }
    // 详情页主按钮 'music:play'（song_detail.dart:755 无条件产出）是"真实播放"的入口：
    // 当前曲目 → controller.openSong（详情播放）；没有当前曲目 → 播放条语义的 toggle。
    // 两者都只走唯一 controller（94 已上线的语义，合并保留）。
    if (action == 'music:play') {
      final SirenSong? detailSong = state.song;
      if (detailSong != null) {
        unawaited(controller.openSong(detailSong));
      } else {
        // Qt NativeHudController.cpp:905-907 的 m_music->play()：播放，不是暂停开关。
        unawaited(controller.play());
      }
      return null;
    }
    // 'music:play-loaded'：曲库装载完成后"播放全部"热区，落到第一条真实条目并**播放**
    // （Qt/src/MusicLibrary.cpp:943-957 只在用户按下播放时才 replaceQueue）。
    if (action == 'music:play-loaded') {
      if (basicLibraryItems(state).isEmpty) {
        return basicEmptyLibraryNotice;
      }
      return _openAt(state, 0, play: true);
    }
    if (action.startsWith(basicSeekFractionActionPrefix)) {
      final double? fraction = double.tryParse(
        action.substring(basicSeekFractionActionPrefix.length),
      );
      // NaN/Infinity 也是 tryParse 的"成功"（如 'NaN'），落到 controller 会毁掉播放位置。
      if (fraction == null || !fraction.isFinite) {
        return basicUnimplementedPrefix + action;
      }
      unawaited(controller.seekToFraction(fraction));
      return null;
    }
    if (action == 'open') {
      return _openSelected(state);
    }
    // 行点击 = **纯选中**（Qt/src/NativeHudMusic.cpp:79-91 的 selectResult/selectDirectory
    // 都是 open=false：只写 current/index/highlight，不回放、不换队列、不进详情）。
    if (action.startsWith(basicSearchOpenPrefix)) {
      final int index =
          int.tryParse(action.substring(basicSearchOpenPrefix.length)) ?? -1;
      unawaited(
        controller.openRemoteSong(index).then((String notice) {
          if (!mounted) {
            return;
          }
          if (notice.isNotEmpty) {
            _setNotice(notice);
            return;
          }
          // 打开成功就把检索弹层关掉：HUD 的 `modal == 'search'` 分支优先级高于
          // 详情相位，不关的话界面停在检索页、看起来像「点了没反应」。
          _setModal('');
        }),
      );
      return null;
    }
    if (action.startsWith(basicMusicIndexActionPrefix)) {
      final int? index = int.tryParse(
        action.substring(basicMusicIndexActionPrefix.length),
      );
      if (index == null) {
        return basicUnimplementedPrefix + action;
      }
      return _selectAt(state, index);
    }
    // 'music:slot:<i>' 与 music:index:<i> 指向同一份列表下标（archive_page.dart:311）。
    if (action.startsWith(basicMusicSlotActionPrefix)) {
      final int? index = int.tryParse(
        action.substring(action.lastIndexOf(':') + 1),
      );
      if (index == null) {
        return basicUnimplementedPrefix + action;
      }
      return _selectAt(state, index);
    }
    // 收藏列/歌单列的行点击：`music:result:<lane>:<index>`。
    // Qt 真值（`Qt/src/NativeHudMusic.cpp:157-163`）：`selectResult(index, lane)`（默认
    // open=true，即曲目行进详情、歌单/专辑/歌手行进目录）+ 清 tab/trackOffset/bodyOffset
    // + `closeModal()`。此前这里没有 handler，点歌单行只落到「尚未实现」提示，
    // 表现为「面板里点歌单没反应」。
    if (action.startsWith(basicMusicResultActionPrefix)) {
      return _openResult(state, action);
    }
    // 歌词行点击：按歌词时间轴换算进度（94 已上线的真实跳转，player 面板热区）。
    if (action.startsWith(basicLyricLineActionPrefix)) {
      final int? line = int.tryParse(
        action.substring(basicLyricLineActionPrefix.length),
      );
      if (line == null ||
          line < 0 ||
          line >= state.lyrics.length ||
          !(state.durationMs > 0)) {
        return basicUnimplementedPrefix + action;
      }
      unawaited(
        controller.seekToFraction(
          state.lyrics[line].startMs / state.durationMs,
        ),
      );
      return null;
    }
    // ←/→：目录内 ±8 换页（始终取模）、目录外按 sourceOrder() 换资料库列，
    // 两条分支都只选中/换列，不播放、不建队列（Qt/src/NativeHudController.cpp:650-662）。
    if (action == 'column-prev' || action == 'column-next') {
      unawaited(controller.navigateColumn(action == 'column-next' ? 1 : -1));
      return null;
    }
    // 检索：controller.setQuery 是真实过滤（Qt/src/MusicSiren.cpp:91-124）。
    // 载荷沿用本契约既有的 `动作:参数` 形状（music:index:<i>、player:seek-fraction:<f>）。
    // 裸 'search' 不在这里：它在 [_onAction] 里已被拦成 openModal("search")
    // （Qt/src/NativeHudController.cpp:684），承载文本走 TextInputOverlay 的
    // TextInputPorts.query，不再是“尚未接入”。
    if (action.startsWith(basicSearchActionPrefix)) {
      unawaited(
        controller.setQuery(action.substring(basicSearchActionPrefix.length)),
      );
      return null;
    }
    // 'music:open-all-siren'：把全部已加载曲目当成虚拟歌单 'siren-all' 打开，只选中
    // 第一首，不替换播放队列、不开始播放（对应 Qt 的 openSirenAllSongs）。
    if (action == 'music:open-all-siren') {
      unawaited(controller.openAllSirenSongs());
      return null;
    }
    if (action.startsWith(basicVolumeFractionActionPrefix)) {
      final double? fraction = double.tryParse(
        action.substring(basicVolumeFractionActionPrefix.length),
      );
      if (fraction == null) {
        return null;
      }
      unawaited(controller.setVolumeFraction(fraction));
      return null;
    }
    // 账号入口只做开关分发：登录开弹层，退出因没有会话实现只给可见反馈。
    // 不伪造登录态（`_providerAccounts` 恒为空）。
    if (action == 'music:login') {
      unawaited(_openLogin());
      return null;
    }
    if (action == 'music:logout') {
      unawaited(_logoutAccount());
      return null;
    }
    if (action == 'music:qr') {
      final LoginController? login = _loginController;
      if (login == null) {
        return '账号功能尚未接入：预览不伪造登录态';
      }
      unawaited(login.regenerate());
      return null;
    }
    if (action.startsWith(kPortraitLoginMethodPrefix)) {
      final LoginController? login = _loginController;
      if (login == null) {
        return null;
      }
      unawaited(
        login.chooseMethod(action.substring(kPortraitLoginMethodPrefix.length)),
      );
      return null;
    }
    // 竖屏登录页的两个表单按钮（`portrait_pages_login.dart` 的
    // `kPortraitLoginSendCodeAction` / `kPortraitLoginSubmitAction`）只是 HUD 画出来的
    // 命中区，手机号与验证码文本只存在输入层（`TextEditingController`）。宿主拿不到
    // 这两串文本，所以这里把按下转发回输入层，由它读真实文本后调
    // `sendLoginCode` / `submitForm` 端口（与 QML MouseArea 的点击同一入口）。
    if (action == kPortraitLoginSendCodeAction) {
      _textInputKey.currentState?.activateFormButton(FormButtonKind.sendCode);
      return null;
    }
    if (action == kPortraitLoginSubmitAction) {
      _textInputKey.currentState?.activateFormButton(FormButtonKind.submit);
      return null;
    }
    // 评论页（Qt/src/NativeHudController.cpp:483-499 的 music:comments 与
    // ResponsiveComments.cpp 的全部动作串）。
    if (action == 'music:comments') {
      final CommentController? comments = _commentController;
      final BasicViewState state = controller.state;
      final String trackId = state.song?.id ?? '';
      if (comments == null || trackId.isEmpty) {
        return '当前来源不支持歌曲评论';
      }
      _commentsScroll = 0;
      _setModal('comments');
      unawaited(
        comments.load(trackId: trackId, trackLabel: state.song?.title ?? ''),
      );
      return null;
    }
    if (action == 'music:comments-close' || action == 'comments:close') {
      _commentController?.close();
      _setModal('');
      return null;
    }
    if (action == '${commentSortActionPrefix}hot' ||
        action == '${commentSortActionPrefix}new') {
      final String sort = action.substring(commentSortActionPrefix.length);
      unawaited(
        _commentController?.setSort(
          sort == 'new' ? ProviderCommentSort.newest : ProviderCommentSort.hot,
        ),
      );
      return null;
    }
    if (action == 'comments:refresh' || action == 'comments:retry') {
      unawaited(_commentController?.refresh());
      return null;
    }
    if (action == 'comments:load-more') {
      unawaited(_commentController?.loadMore());
      return null;
    }
    if (action.startsWith('comments:expand:')) {
      _commentController?.toggleExpanded(
        action.substring('comments:expand:'.length),
      );
      setState(() {});
      return null;
    }
    if (action.startsWith('comments:replies-more:')) {
      unawaited(
        _commentController?.loadMoreReplies(
          action.substring('comments:replies-more:'.length),
        ),
      );
      return null;
    }
    if (action.startsWith('comments:replies:')) {
      unawaited(
        _commentController?.toggleReplies(
          action.substring('comments:replies:'.length),
        ),
      );
      return null;
    }
    // MV（`MvAction` 是 `mv:*` 动作串的唯一作者，见 domain/mv/mv_controller.dart:662+）。
    if (action == MvAction.open) {
      final MvController? mv = _mvController;
      if (mv == null) {
        return 'MV 尚未接入：播放服务未就绪';
      }
      // 视频面会抢音频焦点，关掉后系统不会把音乐还回来；
      // 所以记住开 MV 前是否在播，关的时候补一次 resume。
      _mvResumeAfterClose = controller.state.playing;
      unawaited(_syncMv());
      if (_mvScroll != 0) {
        setState(() => _mvScroll = 0);
      }
      _setModal('mv');
      unawaited(mv.refresh(trackId: state.song?.id ?? '', force: true));
      return null;
    }
    if (action == MvAction.close) {
      _mvController?.close();
      _setModal('');
      if (_mvResumeAfterClose && !controller.state.playing) {
        unawaited(controller.play());
      }
      _mvResumeAfterClose = false;
      return null;
    }
    if (action == MvAction.retry) {
      unawaited(_mvController?.reload());
      return null;
    }
    if (action == MvAction.autoOn || action == MvAction.autoOff) {
      unawaited(_mvController?.setAuto(action == MvAction.autoOn));
      return null;
    }
    if (action == MvAction.offsetReset) {
      _mvController?.resetOffset();
      return null;
    }
    if (action.startsWith(MvAction.versionPrefix)) {
      unawaited(
        _mvController?.selectVersion(
          action.substring(MvAction.versionPrefix.length),
        ),
      );
      return null;
    }
    if (action.startsWith(MvAction.offsetPrefix)) {
      final int? delta = int.tryParse(
        action.substring(MvAction.offsetPrefix.length),
      );
      if (delta != null) {
        _mvController?.adjustOffset(delta);
      }
      return null;
    }
    return basicUnimplementedPrefix + action;
  }

  /// `music:result:<lane>:<index>` 的落地（Qt `NativeHudMusic.cpp:157-163` 的 `result`）。
  ///
  /// 面板里的行**不是** `state.songs` 的下标，而是这一列自己的行下标（[lane] 决定
  /// 数据源）：1 = 喜欢的歌曲（本机 `likedSongs` / 插件 `serverLikedSongs`）、
  /// 2 = 我的歌单（本机 `localPlaylists` / 插件 `serverPlaylists`）。所以不能复用
  /// [_openAt] 的 `basicLibraryItems` 下标，必须按 lane 自己取行。
  ///
  /// Qt 在这个动作里同时做三件事：`selectResult(index, lane)`（默认 open=true，
  /// 曲目行进详情、歌单/专辑/歌手行进目录）、`tab = "overview"`、`closeModal()`。
  String? _openResult(BasicViewState state, String action) {
    final List<String> parts = action.split(':');
    if (parts.length < 4) {
      return basicUnimplementedPrefix + action;
    }
    final int? lane = int.tryParse(parts[2]);
    final int? index = int.tryParse(parts[3]);
    if (lane == null || index == null || lane < 1 || lane > 4 || index < 0) {
      return basicUnimplementedPrefix + action;
    }
    // Qt 先 closeModal 再开目录/详情：面板不能留在已经换了列的资料库上面。
    _setModal('');
    if (lane == 1) {
      final List<SirenSong> songs = controller.remoteSearchActive
          ? controller.serverLikedSongs
          : controller.likedSongs;
      if (index >= songs.length) {
        return '该曲目已不在喜欢的歌曲里';
      }
      final SirenSong song = songs[index];
      unawaited(controller.openSong(song, play: false));
      unawaited(controller.autoplayDetailIfEnabled(song));
      return null;
    }
    if (lane == 2 || lane == 3) {
      // lane 2 = 我的歌单（服务端 owned），lane 3 = 收藏歌单（服务端 collected）。
      // Qt 两列的条目都是 `kind == "playlist"`，打开都走 `MusicDirectory` 的 detail
      // （MusicDirectory.cpp:88-150），所以这里共用一条路径，只换数据源。
      final List<BasicLocalPlaylist> playlists = controller.remoteSearchActive
          ? (lane == 3
              ? controller.serverCollectedPlaylists
              : controller.serverPlaylists)
          : controller.localPlaylists;
      if (index >= playlists.length) {
        return '歌单已不在当前列表里';
      }
      final BasicLocalPlaylist playlist = playlists[index];
      unawaited(
        (controller.remoteSearchActive
                ? controller.enterRemotePlaylist(playlist)
                : controller.enterLocalPlaylist(playlist))
            .then((String notice) {
          if (!mounted || notice.isEmpty) {
            return;
          }
          _setNotice(notice);
        }),
      );
      return null;
    }
    if (lane == 4) {
      // 收藏专辑：点开是「进专辑目录」（Qt `selectResult(open=true)` 对非 song 行
      // 走 enterDirectory），不是停在收藏列表里。
      final List<SirenAlbum> albums = controller.remoteSearchActive
          ? controller.serverAlbums
          : state.albums;
      if (index >= albums.length) {
        return '专辑已不在收藏列表里';
      }
      unawaited(controller.enterAlbumColumn(albums[index]));
      return null;
    }
    return basicUnimplementedPrefix + action;
  }

  String? _openSelected(BasicViewState state) {
    final List<BasicListItem> items = basicLibraryItems(state);
    if (items.isEmpty) {
      return basicEmptyLibraryNotice;
    }
    return _openAt(state, basicSelectedItemIndex(state, items));
  }

  /// 索引全部越界就原地给可见反馈：不打开错的行，也不假装成功。
  /// 曲目行的 `item.index` 是 [basicLibraryItems] 的列表内下标，指回哪份列表随相位不同：
  /// 专辑详情 → album.songs；资料库首屏 → state.songs。
  String? _openAt(BasicViewState state, int index, {bool play = false}) {
    final List<BasicListItem> items = basicLibraryItems(state);
    if (index < 0 || index >= items.length) {
      return '${basicUnimplementedPrefix}music:index:$index';
    }
    final BasicListItem item = items[index];
    final SirenAlbum? album = state.album;
    if (item.kind == 'song') {
      final List<SirenSong> tracks =
          (state.phase == BasicPhase.detail && album != null)
          ? album.songs
          : state.songs;
      if (item.index < 0 || item.index >= tracks.length) {
        return '${basicUnimplementedPrefix}music:index:$index';
      }
      unawaited(controller.openSong(tracks[item.index], play: play));
      if (!play) {
        // 「打开」进详情：只有 detail-autoplay 开着才自动出声
        // （Qt/src/NativeHudController.cpp:626-638 的 music.play(false)）。
        // 浏览路径（music:index:<i> / music:slot:<i> → [_selectAt]）不经过这里，
        // 所以关着时点行永远不播。
        unawaited(controller.autoplayDetailIfEnabled(tracks[item.index]));
      }
      return null;
    }
    if (item.kind == 'playlist') {
      // 歌单行是**目录**，不是专辑（Qt/src/MusicDirectory.cpp:88-150 对 playlist 走
      // `detail` 拿 songs）。插件平台读服务端歌单；塞壬/本机歌单仍没有目录实现，
      // 如实标记未接入而不是编造内容。
      if (controller.remoteSearchActive) {
        final String playlistId = item.id.isEmpty ? '' : item.id;
        // owned 与 collected 两份都要找：拆开之后「收藏歌单」列的行不在
        // `serverPlaylists` 里，只查 owned 会回「歌单已不在当前列表里」。
        for (final BasicLocalPlaylist playlist in <BasicLocalPlaylist>[
          ...controller.serverPlaylists,
          ...controller.serverCollectedPlaylists,
        ]) {
          if (playlist.id == playlistId) {
            unawaited(
              controller.enterRemotePlaylist(playlist).then((String notice) {
                if (!mounted || notice.isEmpty) return;
                _setNotice(notice);
              }),
            );
            return null;
          }
        }
        return '歌单已不在当前列表里';
      }
      return '${basicUnimplementedPrefix}music:playlist:${item.id.isEmpty ? item.index : item.id}';
    }
    if (item.index < 0 || item.index >= state.albums.length) {
      return '${basicUnimplementedPrefix}music:index:$index';
    }
    // 点专辑行 = 换列（进入该专辑目录），不抽唱片；只有曲目行才进详情。
    // 调 openAlbum 会让相位跳到 detail，单曲专辑一进去就只剩一个当前行。
    unawaited(
      controller.enterAlbumColumn(state.albums[item.index], play: play),
    );
    return null;
  }

  /// 列表行的纯选中（Qt 的 selectResult/selectDirectory 都是 open=false）：只写
  /// current/index/highlight 与滚动窗口，不回放、不换队列、不进详情。越界给可见反馈。
  String? _selectAt(BasicViewState state, int index) {
    final List<BasicListItem> items = basicLibraryItems(state);
    if (index < 0 || index >= items.length) {
      return '${basicUnimplementedPrefix}music:index:$index';
    }
    unawaited(controller.selectLibraryRow(index));
    return null;
  }

  /// 系统返回键：只有资料库根（未打开目录）可以退出 App，目录、详情、歌词都在
  /// App 内退回上一相位（94 已上线的行为）。
  ///
  /// 判据必须同时看 [BasicViewState.directory]：在资料库里打开目录后 controller 仍是
  /// [BasicPhase.library]（siren_controller.dart:532-560 的 _openAllSirenDirectory 只设置
  /// _directory），只看 phase 会让系统返回键在目录里直接退出 App。Qt 侧返回键由 HUD 自己
  /// 消费（Qt/src/NativeHudController.cpp:643-654：目录打开时走 returnToDirectory()/
  /// leaveDirectory()，只有资料库根才冒泡到宿主退出）。
  ///
  /// 只转成既有 controller 调用，不新造导航栈、不改 PopScope 之外的返回语义。
  Widget _popScope(BasicViewState state, Widget child) {
    final bool libraryRoot =
        state.phase == BasicPhase.library && state.directory == null;
    // 开着模态（设置/搜索/风险确认）时返回键先收模态：面板盖在资料库根上，
    // 若还让 canPop=true，一按返回就把整个 App 退了。
    final bool modalOpen = _modal.isNotEmpty;
    // 查看器也是一层"盖在相位上的界面"：返回键先关它，不能直接退出 App，
    // 也不该顺手把详情页退掉（关掉后回到打开前的详情/列表）。
    final bool viewerOpen = _coverViewer != null;
    return PopScope(
      canPop: libraryRoot && !modalOpen && !viewerOpen,
      onPopInvoked: (bool didPop) {
        if (didPop) {
          return;
        }
        if (viewerOpen) {
          _requestCloseCoverViewer();
          return;
        }
        if (_startupPageOpen) {
          // 初始化页在场上时返回键 = Qt 的 skip（NativeHudController.cpp:682-683
          // 'skip' → archive），看完就正常回到原本相位，不做别的。
          _finishStartupPage();
          return;
        }
        if (_modal == DiscWarningModal.kind) {
          // 风险确认收起来后回到设置面板，不是直接关掉整页。
          _setModal('settings');
          return;
        }
        if (modalOpen) {
          // 关闭模态同时撤掉输入层 -> 焦点回到 HUD，输入法随之收起。
          _setModal('');
          _hudFocusNode.requestFocus();
          return;
        }
        if (state.phase == BasicPhase.lyrics) {
          unawaited(controller.closeLyrics());
          return;
        }
        // 详情（含目录内详情）与已打开目录都交给 controller.back()：它自己按
        // phase/directory 分派到 closeLyrics / 离开详情 / 返回上一级目录
        // （siren_controller.dart:294-324）。
        if (state.phase == BasicPhase.detail || state.directory != null) {
          unawaited(controller.back());
        }
      },
      child: child,
    );
  }
}

/// 启动阶段的可见状态页：装载中 / 失败 + 可选重试。
class _BasicMessage extends StatelessWidget {
  const _BasicMessage({required this.text, this.actionLabel, this.onAction});

  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final String? label = actionLabel;
    final VoidCallback? action = onAction;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFE6E1DA), fontSize: 16),
              ),
              if (label != null && action != null) ...<Widget>[
                const SizedBox(height: 16),
                TextButton(onPressed: action, child: Text(label)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 未接入动作的可见反馈条：只显示文案，不吃命中、不伪装成设置/账号界面。
class _BasicNotice extends StatelessWidget {
  const _BasicNotice({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xE6000000),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: Color(0xFFE6E1DA), fontSize: 14),
      ),
    );
  }
}

/// [HudKeyPorts] 的本外壳实现：四个端口全部落到**产品里已有的**那条动作链，
/// 不新增第二条播放/导航路径。
class _BasicHudKeyPorts implements HudKeyPorts {
  _BasicHudKeyPorts(this._app);

  final _BasicShellState _app;

  /// Qt 的两条 Ctrl+Enter 入口完全同路（NativeHudController.cpp:905-907 与
  /// Overlay 键盘都是 key("Enter", true) → m_music->play()），所以这里也不绕
  /// _route('music:play')：那条详情按钮语义会 openSong(选中曲)，键盘不该借它。
  @override
  void play() => unawaited(_app.controller.play());

  @override
  void viewerKey(String value) => _app._onAction('viewer:$value');

  @override
  void action(String action) => _app._onAction(action);

  @override
  void togglePlayer() => unawaited(_app.controller.togglePlay());
}

/// 桥接层：Flutter 的 KeyEvent → Qt 的 (key, modifiers, text) 三元组。
///
/// Engine.cpp:952-1012 的判定顺序（媒体键 → 7 个翻译键 → event.text → 空则不接受）
/// 全部在 [EngineKeyRouter] 里，这里只负责把 Flutter 的键码翻成 [KeySymbol]，
/// 并把 `event.character` 当作 QKeyEvent::text()——翻译表因此只有一份真值。
HudKeyEvent basicHudKeyEvent(KeyEvent event, {bool command = false}) {
  final String? symbol = basicHudKeySymbol(event.logicalKey);
  String text = '';
  if (event is KeyDownEvent || event is KeyRepeatEvent) {
    text = event.character ?? '';
  }
  if (text.isEmpty && symbol == KeySymbol.space) {
    // Qt 里空格 key 与 text 都是 " "；某些平台键事件不带 character。
    text = KeySymbol.space;
  }
  return HudKeyEvent(
    symbol: symbol ?? '',
    key: event.logicalKey.keyId,
    text: text,
    command: command,
  );
}

/// Flutter 平台键 → Qt::Key 语义名（Engine.cpp:963-995 的翻译输入）。
///
/// 媒体键五枚（Engine.cpp:963-973）与七个被翻译的键（:974-995）；其余返回 null，
/// 由 `event.text` 决定（空格与 "/" 就属于这一类）。
String? basicHudKeySymbol(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.arrowLeft) {
    return KeySymbol.arrowLeft;
  }
  if (key == LogicalKeyboardKey.arrowRight) {
    return KeySymbol.arrowRight;
  }
  if (key == LogicalKeyboardKey.arrowUp) {
    return KeySymbol.arrowUp;
  }
  if (key == LogicalKeyboardKey.arrowDown) {
    return KeySymbol.arrowDown;
  }
  if (key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter) {
    return KeySymbol.enter;
  }
  if (key == LogicalKeyboardKey.escape) {
    return KeySymbol.escape;
  }
  if (key == LogicalKeyboardKey.tab) {
    return KeySymbol.tab;
  }
  if (key == LogicalKeyboardKey.space) {
    return KeySymbol.space;
  }
  if (key == LogicalKeyboardKey.mediaPlayPause) {
    return KeySymbol.mediaTogglePlayPause;
  }
  if (key == LogicalKeyboardKey.mediaPlay) {
    return KeySymbol.mediaPlay;
  }
  if (key == LogicalKeyboardKey.mediaPause) {
    return KeySymbol.mediaPause;
  }
  if (key == LogicalKeyboardKey.mediaTrackNext) {
    return KeySymbol.mediaNext;
  }
  if (key == LogicalKeyboardKey.mediaTrackPrevious) {
    return KeySymbol.mediaPrevious;
  }
  return null;
}

/// [EngineKeyPorts] 的本外壳实现：三处端口都落到唯一的产品动作链
/// （_onAction / _dispatchHudKey / controller.setQuery），不新增第二条路径。
class _BasicEngineKeyPorts implements EngineKeyPorts {
  _BasicEngineKeyPorts(this._app);

  final _BasicShellState _app;

  @override
  void action(String action) => _app._onAction(action);

  @override
  void key(String value, bool command) => _app._dispatchHudKey(value, command);

  @override
  void query(String text) => unawaited(_app.controller.setQuery(text));
}

/// `BasicSettingsPort` → 异步 `PreferencePort` 的适配（键拼成 `panel/<key>`）。
///
/// 为什么不复用 `basic_settings_store.dart` 里那个私有的 `_PortAdapter`：
/// 它把键原样交给 `BasicSettingsStore` 的 port（后者只认已存在的 `panel/` 前缀
/// 键），而收藏的键是 `collections/<provider>.json`，必须在写之前自己加前缀。
/// 前缀与 `SharedPreferencesBasicSettingsPort.write` 的前缀校验一致，所以能真正
/// 落到 SharedPreferences，绕开的只是 `PreferenceStore.panelKeys` 白名单
/// （那张表逐项被设置页测试锁死，不能为了收藏往里加键）。
/// `PlaylistFormLayer` 的提交端口：siren 走本机收藏存储
/// （`MusicMutation.cpp:421-455` 的本地分支），其它平台当前没有真网关，回「不支持」。
class _PlaylistFormPortAdapter implements PlaylistFormPort {
  const _PlaylistFormPortAdapter({required this.controller});

  final BasicController controller;

  @override
  Future<PlaylistFormResult> createPlaylist({required String name}) async {
    final String status = await controller.createPlaylist(name);
    final bool ok = status.startsWith('已创建歌单');
    return ok
        ? PlaylistFormResult.accepted(verifiedTitle: name.trim())
        : PlaylistFormResult.rejected(status: status);
  }

  @override
  Future<PlaylistFormResult> renamePlaylist({
    required String id,
    required String name,
  }) async {
    final String status = await controller.renamePlaylist(id, name);
    final bool ok = status.startsWith('已重命名歌单');
    return ok
        ? PlaylistFormResult.accepted(verifiedTitle: name.trim())
        : PlaylistFormResult.rejected(status: status);
  }
}

class _BasicSettingsPreferencePort implements PreferencePort {
  _BasicSettingsPreferencePort(this._store);

  final BasicSettingsStore _store;

  static const String _prefix = 'panel/';

  @override
  Future<String?> read(String key) async {
    final Map<String, String> all = await _store.port.readAll();
    final String? value = all['$_prefix$key'];
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  Future<void> write(String key, String value) async {
    // 收藏是整份 JSON，不在 `PreferenceStore` 的白名单里，会被静默丢弃；
    // 这里直接落端口层，与 Qt 把收藏存成独立文件同构。
    final bool written = await _store.port.write('$_prefix$key', value);
    if (!written) {
      throw StateError('settings write rejected: $_prefix$key');
    }
  }

  @override
  Future<void> remove(String key) async {
    await _store.port.remove('$_prefix$key');
  }
}
