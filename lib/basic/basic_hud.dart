import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../hud/input/hit_layer.dart';
import '../hud/modals/lyrics_panel.dart' as lyrics;
import '../hud/modals/lyrics_offset_modal.dart' as lyrics_offset;
import '../hud/modals/modal_shell.dart';
import '../hud/modals/modal_shell.dart' as modal_shell;
import '../hud/modals/comments_modal.dart' as comments_modal;
import '../hud/modals/login_modal.dart' as login_modal;
import '../hud/modals/mv_modal.dart' as mv_modal;
import '../hud/modals/provider_modal.dart' as provider_modal;
import '../hud/modals/settings_modal.dart' show PlatformCapabilities;
import '../hud/modals/queue_modal.dart' as queue_modal;
import '../hud/modals/search_panel.dart' as search_panel;
import '../hud/pages/archive_page.dart';
import '../hud/pages/chrome.dart';
import '../hud/pages/song_detail.dart' as detail;
import '../hud/portrait/portrait_canvas.dart';
import '../hud/portrait/portrait_layout.dart';
import '../hud/portrait/portrait_pages_library.dart';
import '../hud/portrait/portrait_pages_provider.dart';
import '../hud/portrait/portrait_playlist_picker.dart';
import '../hud/portrait/portrait_saved_overview.dart';
import '../hud/portrait/portrait_discover_page.dart';
import '../hud/portrait/portrait_pages_queue.dart';
import '../hud/portrait/portrait_pages_search_kinds.dart';
import '../hud/portrait/portrait_pages_album_info.dart';
import '../hud/portrait/portrait_pages_artist.dart';
import '../hud/portrait/portrait_pages_song.dart';
import '../hud/portrait/portrait_pages_wiki.dart';
import 'basic_aux_pages.dart';
import '../hud/portrait/portrait_song_options.dart';
import '../hud/player/player_bar.dart' as player;
import '../plugin/plugin_models.dart';
import '../plugin/plugin_manager.dart';
import '../provider/provider_descriptor.dart';
import '../domain/account/login_controller.dart'
    show LoginState;
import '../hud/portrait/portrait_pages_collection_likes.dart';
import '../hud/portrait/portrait_pages_collection_playlists.dart';
import '../hud/portrait/portrait_pages_gallery.dart';
import '../hud/portrait/portrait_pages_comments.dart';
import '../hud/portrait/portrait_pages_mv.dart';
import '../hud/portrait/portrait_pages_login.dart';
import '../provider/provider_gateway.dart' show ProviderAccount, ProviderLoginMethod;
import '../hud/protocol/hud_frame.dart';
import '../hud/protocol/hud_hit.dart';
import '../hud/render/hud_painter.dart';
import '../hud/modals/discover_modal.dart' show discoverModalBounds;
import '../hud/widgets/discover_card.dart';
import '../hud/widgets/track_ruler.dart' as ruler;
import '../ui/layout/portrait_stage.dart';
import 'basic_hud_resources.dart';
import 'basic_discover_mapper.dart';
import 'basic_models.dart';
import 'library_gesture_adapter.dart';
import 'qt_scene_view.dart';

// 列表真值（BasicListItem / basicLibraryItems / basicSelectedItemIndex）住在
// basic_models.dart：controller 选曲与 HUD 绘制/命中必须用同一份顺序，
// 所以这里只做再导出，保持既有 import 站点不变。
export 'basic_models.dart' show BasicListItem, basicLibraryItems, basicSelectedItemIndex;

/// 资料库名（Qt NativeHud.cpp:380 的 "MUSIC DATABASE / <libraryName>"）。
const String basicLibraryName = '塞壬唱片';

/// 竖屏重排时曲目列的旧固定带顶（stage unit）。
///
/// 现在竖屏 3D/列表按 1:1 分割（[portraitListTop] 与 [basicSceneStageRect] 都取
/// 舞台高的一半）；这个常量只留给拿不到可视高度时的旧调用点兜底。
const double basicPortraitListOffset = 1080.0;

/// 竖屏列表块的位移（stage unit）：让 ruler 裁剪窗口上沿（219）落在 band 顶线上。
/// 直接平移会把整块 610 高的窗口下移，选中行压到播放条上沿，窗口只露一行。
const double basicPortraitListShift =
    basicPortraitListOffset - ruler.trackRulerWindowTop;

/// 侧栏起点：Qt NativeHud.cpp:408 `navigationLeft(width) = width - 789`。
double basicNavigationLeft(double width) => width - 789;

/// 资料库标题（Qt MusicLibrary::libraryName()，Qt/src/MusicLibrary.cpp:188-193）：
/// 目录打开时是目录标题（'全部歌曲'），否则是**当前列名**（`columns.value(lane)`：
/// 搜索结果 / 喜欢的歌曲 / 我的歌单 / 全部歌曲 / 全部专辑）。
String basicLibraryTitle(BasicViewState state, {String providerName = basicLibraryName}) {
  final BasicDirectory? directory = state.directory;
  if (directory != null) {
    // Qt/src/MusicLibrary.cpp:189-193：目录内就是 directory->item["title"]。
    // 目录确实可能没标题（来源没给），那时回落到 provider 名——不编造标题，
    // 也不拿根列的列名冒充目录名（目录不是列）。
    return directory.title.isEmpty ? providerName : directory.title;
  }
  final String lane = state.laneName(state.selectedLane);
  return lane.isEmpty ? providerName : lane;
}

/// 当前平台是否内置塞壬（Qt `isSiren()`，`Qt/src/NativeHud.cpp:347-361` 的
/// 「＋ 塞壬曲库」/ `SIREN RECORDS` 分支）。
///
/// **以平台显示名为准，布尔只作兜底**：宿主的 `isSirenProvider` 是
/// `_providerId == 'siren'` 的快照（basic_app.dart:1949），一旦平台切换后这枚布尔
/// 与真实平台不同步，横屏右上角就会在网易云/QQ 渠道下继续挂「＋ 塞壬曲库」。
/// 平台名（[BasicHudSurface.providerName] / `_currentDescriptor.name`）是同一帧里
/// 的真值，所以这里让名字优先：名字说不是塞壬，就不许再画塞壬专属字样。
bool basicIsSirenPlatform(bool isSirenProvider, String providerName) {
  if (!isSirenProvider) {
    // 宿主已经明确"不是塞壬"：名字再像也不冒充内置平台（插件平台也可能自称塞壬）。
    return false;
  }
  final String name = providerName.trim();
  if (name.isEmpty) {
    // 名字没给（descriptor 未装载）：只能信布尔，否则内置平台会丢自己的字样。
    return true;
  }
  return name.contains('塞壬');
}

/// 索引代次 pending（worker 结果还没到）时的列表空态文案。
///
/// 这一列**暂时**没有行，既不是空列（[basicLaneEmptyNotice] 的「暂无…」）
/// 也不是错误：滚动与行点击在这期间被闸住，文案必须如实说「还在更新」。
const String basicLaneIndexPendingNotice = '正在更新…';

/// 惰性行视图：`[]` 时才把源条目投影成页面行（[ListBase] 的其余成员都走这两条）。
///
/// 资料库一列可能有上千行，而一屏只画 4–5 行；先把整列 map 成页面行等于每帧
/// 重建上千个临时对象。这里只让真正被 `rows[i]` 读到的行付出投影成本，
/// `length` 仍是完整计数（`PortraitArchive.total` / 「共 N 首」都读它）。
///
/// 只读：写操作一律抛错，避免某处「顺手改一行」把源列表与视图分叉。
final class _MappedReadOnlyList<S, T> extends ListBase<T> {
  _MappedReadOnlyList(this.source, this.project);

  final List<S> source;
  final T Function(S item) project;

  @override
  int get length => source.length;

  @override
  set length(int value) => throw UnsupportedError('read-only projection');

  @override
  T operator [](int index) => project(source[index]);

  @override
  void operator []=(int index, T value) =>
      throw UnsupportedError('read-only projection');
}

/// 一帧的扁平命令流 + 命中集合。绘制（HudStagePainter）与命中（HitLayer）
/// 消费同一份，禁止各自再推导坐标。
/// 相邻行封面预热的方向追踪器（HUD 一侧，纯状态，不碰几何也不碰网络）。
///
/// 方向**只**由同一页自己的滚动量按相邻两次采样的差推导：
///   * `1` = 向下滚（内容上移），该读**下**一行；
///   * `-1` = 向上滚，该读**上**一行；
///   * `0` = 不动 / 没有可比的前值，谁也不抢读。
///
/// [identity] 把「同一页同一段内容」绑起来：模态页、tab、lane、网格列数
/// 任一变化都换 identity，追踪器于是把前值丢掉重新落种。否则「切页后
/// scroll 归零」会被算成一次向上滚，反手把上一行预取进来（越界噪声）。
/// 主库的行号（`listPosition`）不参与：它与像素滚动量单位不同，混用会读错行。
///
/// 单侧邻居的挑选（`index ± 1` 还是 `index ± columns`）由宿主按自己的网格
/// 几何决定，本类不猜列数。
class BasicPrefetchDirection {
  String? _identity;
  double? _mark;

  /// 当前方向的符号（-1/0/1）；[scroll] 是这一页自己的像素滚动量。
  int sample({required String identity, required double scroll}) {
    final double? previous = _identity == identity ? _mark : null;
    _identity = identity;
    _mark = scroll;
    if (previous == null || scroll == previous) {
      return 0;
    }
    return scroll > previous ? 1 : -1;
  }

  /// 丢掉全部状态（离开这一页/回到初始态时用）。
  void reset() {
    _identity = null;
    _mark = null;
  }
}

/// 一帧内相邻行预热的收集器：painter 算完可见行后把「相邻一行」的封面 key
/// 交进来，帧合成完成后 [flush] 一次性交给 [BasicGlyphPorts.primeImages]。
///
/// 为什么不是 painter 直接 prime：绘制期间 ports 还在被读（`imageFor` 定可见
/// 优先级），先排预热会让同一 URL 的可见请求与预热请求抢排队位置。收集到帧尾
/// 再排，可见的那批已经以 visible 下单，预热只补真正的邻居。
///
/// 去重做在这一层：同一帧里首图与列表可能给出同一张封面，多列/多面板也可能
/// 重复；同一 URL 一帧只排一次（`BasicCoverImages.prime` 自己还会再拦一道）。
class BasicHudPrefetch {
  final Set<String> _keys = <String>{};
  final BasicPrefetchDirection _direction = BasicPrefetchDirection();
  String? _identity;
  int _current = 0;

  /// 这一帧的相邻行 key（只读，供测试与诊断）。
  Iterable<String> get keys => _keys;

  /// 本帧的滚动方向（-1/0/1）；[identity] 变化时按新的一页重新落种。
  int sample({required String identity, required double scroll}) {
    _identity = identity;
    _current = _direction.sample(identity: identity, scroll: scroll);
    return _current;
  }

  /// 收尾：把这一帧的 identity/方向/keys 固化成 [BasicHudPrefetchRequest]。
  ///
  /// 这一帧不动（方向 0）或没有收集到任何 key 时返回 null——宿主据此**不排**
  /// post-frame 回调，静止的帧不会每帧排一次空任务。
  BasicHudPrefetchRequest? settle() {
    final int direction = _current;
    final String? identity = _identity;
    _current = 0;
    if (direction == 0 || identity == null || _keys.isEmpty) {
      _keys.clear();
      return null;
    }
    return BasicHudPrefetchRequest(
      identity: identity,
      direction: direction,
      keys: take(),
    );
  }

  /// 记下一个相邻行封面 key；空串/重复直接忽略。
  void add(String key) {
    final String trimmed = key.trim();
    if (trimmed.isNotEmpty) {
      _keys.add(trimmed);
    }
  }

  /// 取走本帧收集到的 key（快照副本）并清空待发集合。
  ///
  /// 宿主在帧尾取走快照、跨到 post-frame 再派发：回调借用的是**这一帧**的列表，
  /// 之后新帧往 [_keys] 里写的 key 不会混进同一个回调。
  Set<String> take() {
    if (_keys.isEmpty) {
      return const <String>{};
    }
    final Set<String> taken = Set<String>.of(_keys);
    _keys.clear();
    return taken;
  }

  /// 把本帧收集到的 key 交给 [ports] 排进 prefetch 队列，并清空待发集合。
  void flush(BasicGlyphPorts ports) {
    final Set<String> taken = take();
    if (taken.isEmpty) {
      return;
    }
    ports.primeImages(taken);
  }

  /// 丢掉方向与待发集合（离开这一页/回到初始态时用）。
  void reset() {
    _keys.clear();
    _direction.reset();
  }
}

/// 竖屏发现页的预热身份：模态页 + tab + 瓦片列数。
///
/// tab 变了内容就换了（「推荐歌单」与「新歌速递」是两套列表），列数变了行边界
/// 也换了；这两种情况都必须重新落种方向，否则切页后的归零会被算成向上滚。
String basicDiscoverPrefetchIdentity({required String tab, required int columns}) =>
    'discover:$tab:$columns';

/// 竖屏收藏封面网格页的预热身份：lane + 列数（lane 决定是哪一列收藏）。
String basicGalleryPrefetchIdentity({required int lane, required int columns}) =>
    'saved-gallery:$lane:$columns';

/// 一帧里需要结算的「相邻行预热」目标：哪个页面、哪一段内容、朝哪边滚。
///
/// 由 [BasicHudFrame] 在合成时按实际画到的页面算出来，宿主据此决定是否要在
/// 帧尾排一次预热。页面/身份不同就视为不同目标（切页后不派旧任务）。
class BasicHudPrefetchRequest {
  const BasicHudPrefetchRequest({
    required this.identity,
    required this.direction,
    required this.keys,
  });

  /// 「模态页 + tab + lane + 列数」拼成的内容身份。
  final String identity;

  /// 这一帧的滚动方向（-1/0/1）。0 表示不动，不排预热。
  final int direction;

  /// 本帧要预热的相邻行封面 key（已去重、已过滤空串）。
  final Set<String> keys;
}

class BasicHudFrame {

  BasicHudFrame({
    required this.generation,
    required this.commands,
    required this.hits,
    this.fields = const <String, Rect>{},
    this.animating = false,
    this.prefetch,
  });

  final int generation;
  final List<List<Object?>> commands;
  final List<HudHit> hits;

  /// 本帧的输入框矩形（舞台单位，键是 `field(name, rect)` 的 name）。
  ///
  /// 宿主在派发命中之前先查这张表：点中的若是输入框，就把焦点交给输入层，
  /// 不再依赖输入层自己的命中面与 HUD 画出来的框完全重合。
  final Map<String, Rect> fields;

  /// 本帧绘制结束后，共享滚动文字是否仍有字符槽在动。宿主
  /// （[BasicHudSurface]）据此续帧；静止帧为 false，不空转 ticker。
  final bool animating;

  /// 本帧的相邻行预热请求；null = 这一帧该页不动（或调用点没接预热端口）。
  ///
  /// 宿主在帧尾把它交给 [BasicGlyphPorts.primeImages]。值里带 identity 与方向，
  /// 宿主可以在传到 post-frame 时复核「还是同一页」，避免切页后派旧任务。
  BasicHudPrefetchRequest? prefetch;

  static int _generation = 0;

  static BasicHudFrame build({
    required BasicViewState state,
    required BasicGlyphPorts ports,
    /// 相邻行封面收集器；null = 不预热（离屏/测试调用点保持旧行为）。
    BasicHudPrefetch? prefetch,
    required double width,
    required double height,
    required bool portrait,
    /// 拖动中的临时滚动位置（条目单位）；null = 用 state.listPosition。
    double? listPosition,
    /// 本帧的共享滚动文字时钟（秒，与 kReelDuration 同单位）。宿主 ticker 推进；
    /// 缺省 0 时首帧仍会画静态文字（RollingLabel 首帧 alpha=1），不会空白。
    double animationTime = 0,
    /// 是否让值变化走卷动动画；false 时滚动标签退化为单条静态 text。
    ///
    /// 默认 **false**：没有帧时钟的调用点（离屏/测试逐帧构造）必须拿到与旧行为
    /// 同形的单条 text 命令（如整条歌名），不能因为它们不推进时间就把文字拆成
    /// 逐字槽或整段不画。宿主 [BasicHudSurface] 有 ticker，显式传 true。
    bool animateText = false,
    /// 当前弹层（'' = 无，'search' = 检索，'settings' = 设置，'queue' = 播放队列）。
    /// 竖屏用它决定画哪一页：设置窗是真实 Flutter widget 层（不走命令流），
    /// 检索页与播放队列页是命令流页面；横屏队列面板由本帧叠加（见下）。
    String modal = '',
    /// 横屏队列面板的滚动偏移（Qt `queueOffset`，行单位）。
    /// 调用方负责 clamp 到 [queue_modal.queueModalMaximumOffset]。
    int queueOffset = 0,
    /// 竖屏「专辑信息」页同专辑曲目列表的滚动量（网格单位）。
    double albumInfoScroll = 0,
    /// 竖屏「歌曲百科」正文的滚动量（网格单位）。
    double wikiScroll = 0,
    /// 竖屏「歌手页」曲目/专辑列表的滚动量（网格单位）。
    double artistScroll = 0,
    /// 竖屏「发现页」的滚动量（网格单位）。
    double discoverScroll = 0,
    /// 竖屏分类检索结果列表的滚动量（网格单位）。
    double resultScroll = 0,
    /// 竖屏「音乐平台」页的滚动量（网格单位，Qt `m_scroll`）。
    double providerScroll = 0,
    /// 竖屏「加入歌单」选择器列表的滚动量（网格单位）。
    double pickerScroll = 0,
    /// 竖屏队列页的滚动量（Qt `m_scroll`，网格单位）。null = 按 Qt 的
    /// `newScope` 缺省规则「当前行置顶」（当前行 > 0 时 251 + index*68）。
    double? queueScroll,
    /// 竖屏队列页的播放模式 chip 是否展开（Qt `m_queueModesExpanded`，
    /// 由 `mobile:queue-modes` 翻转）。横屏面板不用它（四模式按钮常驻）。
    bool queueModesExpanded = false,
    /// 横屏检索面板的行级滚动偏移（舞台像素，0 = 首行贴表头）。宿主拖动列表时
    /// 只改这一个临时量，不碰库表的 `listPosition`（那是资料库列的真值）。
    double searchScroll = 0,
  /// 歌手页 / 歌曲百科 / 专辑信息的数据包（见 [BasicAuxPages]）。
  BasicAuxPages? aux,
  /// 播放条音量滑轨的位置（0..1）。宿主快照里没有音量字段（`BasicViewState` 只有
  /// 播放位置），所以这份值由 surface 自己持有：横屏播放条右下角的输出模块在
  /// `applicationVolume` 时用它画滑轨，拖动/点击后由 `_dispatch` 回写。
  double volume = 1.0,
    /// 右栏遮罩强度（0..100，Qt `archive-mask-strength` / 设置页“右侧画面遮罩”）。
    /// 默认就是 Qt 常量 [HudChrome.defaultArchiveMaskStrength]；注入只来自设置页真值。
    double archiveMaskStrength = 0, // = HudChrome.defaultArchiveMaskStrength（int 常量转 double）
    /// 资料库列表页的「列表形式」真值（Qt `NativeHud::trackListMode`）：
    /// true = 右栏是曲目列表；false = 右栏是当前条目的单条面板（Tab Mode 切换）。
    /// 只影响资料库列表页的绘制分支，不参与选中/滚动真值。
    bool trackListMode = true,
    /// 舞台缩放（逻辑像素 / 舞台单位）。竖屏用它把「1 网格 = 1.3dp」的 DPI 策略
    /// 换算成网格宽度（见 [HudScale.portraitGridWidth]）；0 = 旧口径（1 网格 = 屏宽/393）。
    double stageScale = 0,
    /// 插件管理页的数据真值（modal == 'plugins' 时用）。页面内容本身是 widget 层
    /// （`basic_plugins_portrait.dart`），HUD 只画纸色 + 通用页头 + 播放条/底栏。
    PluginSnapshot? plugins,
    /// 插件详情（modal == 'plugin-detail'）；null 时详情页不画。
    PluginManifest? pluginDetail,
    bool pluginDetailEnabled = true,
    bool pluginDetailUserInstalled = true,
    bool pluginDetailCanRollback = false,
    String pluginMessage = '',
    /// 竖屏「歌曲操作」面板是否展开（Qt `m_songOptionsExpanded`，
    /// `mobile:song-options` 翻转；任何 `music:`/`tab:` 动作都会收起）。
    bool songOptionsExpanded = false,
    /// 「关联 MV」是否可用（当前平台 descriptor 声明 `capabilities.mv` 或
    /// `operations.mvVersions`；Qt 移动端该路径恒关，见 `PlatformFeatures.h:23-27`）。
    bool mvAvailable = false,
    /// 「查看评论」是否可用（Qt `commentsAvailable` = 非 local 且评论 provider 非空；
    /// siren 在 descriptor 里 `operations.comments` 为 false，因此这里是 false）。
    bool commentsAvailable = false,
    /// 当前详情曲目的「专辑 / 时长」摘要与详情正文（Qt `optionsSheet` 末尾两行）。
    String songOptionsDetail = '',
    String songOptionsDetailBody = '',
    /// 音乐平台页的数据真值（`modal == 'provider'` 时用）：平台表已按
    /// `display.order` 排好（见 `ProviderRegistry.ids`）。
    List<ProviderDescriptor> providers = const <ProviderDescriptor>[],
    /// 当前平台 id（`music.provider`，决定平台行高亮与 ACCOUNT 段分支）。
    String providerId = '',
    /// 当前平台显示名（Qt `providerName()`）。切到插件平台后横屏页头/页脚、
    /// 详情页的 provider 字段都必须跟着换，不能继续写死「塞壬唱片」。
    String providerName = basicLibraryName,
    /// 当前平台是否就是内置塞壬（Qt `isSiren()`）。false 时横屏页头的
    /// 「＋ 塞壬曲库」应变成「＋ 我的音乐」、页脚 session 不再是 SIREN RECORDS。
    bool isSirenProvider = true,
    /// 当前登录会话的用户 id（Qt `uid`）：页脚会话串来自它，空串才是 `GUEST SESSION`。
    String accountUid = '',
    /// 当前平台是否本地曲库（Qt `music.isLocal()`）：本地平台页脚与发现文案不同。
    bool localPlatform = false,
    /// 平台 id → 已恢复的账号；null / 未登录即「未登录」。
    Map<String, ProviderAccount?> providerAccounts = const <String, ProviderAccount?>{},
    /// `music.nickname`（仅登录态使用）。
    String providerUserName = '',
    /// `PlatformFeatures::LocalMusic`：关掉时 `local` 平台不进列表
    /// （Qt `providerCardsState()` 跳过 `id == "local"`；过滤是调用方的事，
    /// `paintPortraitProviderPage` 不重复判断）。
    /// 当前帧的评论页数据（`modal == 'comments'`）：由宿主把
    /// `CommentState` 经 `basic_comment_mapper` 映射成竖屏只读视图模型。
    PortraitCommentsModel? comments,
    /// 评论页滚动位置（Qt `NativeHudController.cpp:483` 打开时归零，拖动改它）。
    double commentsScroll = 0,
    /// 登录页状态（`modal == 'login'`，Qt `music:login` 打开的那一层）。
    LoginState? loginState,
    /// 当前平台的登录方式（Qt `loginMethods`，未 open 时为空表）。
    List<ProviderLoginMethod> loginMethods = const <ProviderLoginMethod>[],
    /// 登录页的平台名（Qt `providerName()`）。
    String loginProviderName = '',
    /// 平台 `strings.scanHint`（空则用 Qt 兜底串）。
    String loginScanHint = '',
    /// 平台 `strings.deviceNotice`（空则不画）。
    String loginDeviceNotice = '',
    /// 冷却文案（Qt `loginPanel` 现算：`请等待 N 秒后重新生成` / `正在处理扫码登录…`）。
    String loginCooldownLabel = '',
    /// 短信重发剩余秒数（Qt `smsRetrySeconds()`）。
    int loginSmsRetrySeconds = 0,
    /// 收藏列（`modal == 'saved'`）要画哪一列：1 = 喜欢的歌曲、2 = 我的歌单；
    /// 其它值（含 0）= 画「我的音乐」总览。Qt 的真值是两个布尔
    /// `m_savedOverview` / `musicCollection`（`ResponsiveHudLayout.cpp:455-464`）。
    int savedLane = 0,
    /// 收藏列是否停在「我的音乐」总览（Qt `m_savedOverview`）。
    bool savedOverview = true,
    /// 收藏列数据：喜欢曲目（`BasicViewState` 没有单独的 likes 列，由宿主从
    /// 控制器取；空表 = 还没读到）。
    List<PortraitLikesRow> likedRows = const <PortraitLikesRow>[],
    /// 收藏列数据：本机歌单。
    List<PortraitPlaylistRow> playlistRows = const <PortraitPlaylistRow>[],
    /// 收藏计数（`X 首` / `Y 个歌单` 的读数），空串 = 未知。
    String savedNotice = '',
    /// MV 面板数据（`modal == 'mv'`）：由宿主把 `MvState` 经 `basic_mv_mapper`
    /// 映射成面板视图模型；null = 没有可展示的 MV 态。
    MvPanelModel? mv,
    /// MV 面板播放位置（毫秒；面板只用来画 `静音跟随音乐 · Np` 那句附注）。
    double mvPositionMs = 0,
    /// 竖屏 MV 页「视频版本」列表的滚动窗口（**条目单位**，可为小数）。
    ///
    /// 与 [mvPositionMs] 不是同一个量：那个是视频播放进度（毫秒），这个列表位置。
    /// 原先竖屏把 `mvPositionMs` 当 `position` 传下去 —— 列表的滚动窗口等于播放
    /// 毫秒数，播放一分钟后版本表整段滚出屏幕，而且完全拖不动。
    double mvScroll = 0,
    /// 「加入歌单」选择器（Qt compact `playlist-picker`，`NativeHudMusic.cpp:483`）
    /// 的可选歌单与状态行；空表时页面画空态。
    List<(String, String, int)> pickerPlaylists =
        const <(String, String, int)>[],
    String pickerNotice = '',
    bool canCreatePlaylist = false,
    /// 「我的音乐」总览（Qt `m_savedOverview`）用的平台名/用户名与收藏列行。
    String savedProviderName = '',
    String savedUserName = '',
    List<PortraitSavedOverviewRow> savedOverviewRows = const <PortraitSavedOverviewRow>[],
    bool savedShowArtists = false,
    double savedScroll = 0,
    /// 竖屏收藏列的页头标题（= 当前列名，Qt `NativeHud.cpp:487` 的 `collectionTitle`）。
    String savedTitle = '',
    /// 竖屏封面网格页的卡片（lane 3 = 收藏歌单、lane 4 = 收藏专辑）。
    List<PortraitGalleryTile> savedGalleryTiles = const <PortraitGalleryTile>[],
    /// 竖屏收藏列封面网格页（lane≥2 的「收藏歌单 / 收藏专辑」）的滚动量（网格单位）。
    double galleryScroll = 0,
    /// 竖屏歌词页的手动滚动量（画布网格）。null = 跟随播放行。
    ///
    /// Qt 的真值是 `m_followLyrics`（`Qt/src/ResponsiveLyrics.cpp:180-201`）：
    /// 自动跟随时用动画把当前行移到目标；用户一拖就置假，之后按 `m_scroll` 手动滚。
    /// 宿主在这里传 null 表示「还在跟随」，传具体值表示「用户已接管」。
    double? lyricsScroll,
    /// 发现页（`modal == 'discover'`）：tab chip、条目、状态行与「加载更多」。
    /// 发现页（`modal == 'discover'`）的一帧快照；null = 不进发现页。
    BasicDiscoverSnapshot? discover,
    bool localMusicEnabled = true,
    /// 横屏「歌词偏移」浮层是否打开（Qt `modal == "lyrics-offset"`，
    /// `player:lyrics-offset` 翻转）。竖屏不走这一层：竖屏的
    /// 歌词提前/延后/重置在「歌曲操作」面板里。
    bool lyricsOffsetOpen = false,
    /// 竖屏窗口底部安全区（逻辑像素，= `MediaQuery.paddingOf(context).bottom`）。
    double safeBottomLogical = 0,
  }) {
    final bool dark = state.dark;
    // 竖屏（compact）走独立排版：393 网格、归档主页 + 迷你播放条 + 底栏，
    // 与横屏的 1080 设计稿是两套几何，不能互相平移/缩放复用。
    if (portrait) {
      return _buildPortraitFrame(
        albumInfoScroll: albumInfoScroll,
        wikiScroll: wikiScroll,
        artistScroll: artistScroll,
        discoverScroll: discoverScroll,
        resultScroll: resultScroll,
        providerScroll: providerScroll,
        state: state,
        ports: ports,
        width: width,
        height: height,
        dark: dark,
        aux: aux,
        listPosition: listPosition,
        animationTime: animationTime,
        animateText: animateText,
        modal: modal,
        // 竖屏页脚也要按登录态/平台显示（`_buildPortraitFrame` 已经把这两项透到
        // `paintPortraitShell` 的页脚），漏传就永远是 GUEST SESSION / 发现音乐。
        accountUid: accountUid,
        localPlatform: localPlatform,
        stageScale: stageScale,
        safeBottomLogical: safeBottomLogical,
        queueScroll: queueScroll,
        queueModesExpanded: queueModesExpanded,
        plugins: plugins,
        pluginDetail: pluginDetail,
        pluginDetailEnabled: pluginDetailEnabled,
        pluginDetailUserInstalled: pluginDetailUserInstalled,
        pluginDetailCanRollback: pluginDetailCanRollback,
        pluginMessage: pluginMessage,
        songOptionsExpanded: songOptionsExpanded,
        commentsAvailable: commentsAvailable,
        mvAvailable: mvAvailable,
        songOptionsDetail: songOptionsDetail,
        songOptionsDetailBody: songOptionsDetailBody,
        providers: providers,
        providerId: providerId,
        providerName: providerName,
        isSirenProvider: isSirenProvider,
        providerAccounts: providerAccounts,
        providerUserName: providerUserName,
        localMusicEnabled: localMusicEnabled,
        comments: comments,
        commentsScroll: commentsScroll,
        loginState: loginState,
        loginMethods: loginMethods,
        loginProviderName: loginProviderName,
        loginScanHint: loginScanHint,
        loginDeviceNotice: loginDeviceNotice,
        loginCooldownLabel: loginCooldownLabel,
        loginSmsRetrySeconds: loginSmsRetrySeconds,
        savedLane: savedLane,
        savedOverview: savedOverview,
        likedRows: likedRows,
        playlistRows: playlistRows,
        savedNotice: savedNotice,
        mv: mv,
        mvPositionMs: mvPositionMs,
        mvScroll: mvScroll,
        pickerPlaylists: pickerPlaylists,
        pickerNotice: pickerNotice,
        canCreatePlaylist: canCreatePlaylist,
        pickerScroll: pickerScroll,
        savedProviderName: savedProviderName,
        savedUserName: savedUserName,
        savedOverviewRows: savedOverviewRows,
        savedShowArtists: savedShowArtists,
        discover: discover,
        savedScroll: savedScroll,
        savedTitle: savedTitle,
        savedGalleryTiles: savedGalleryTiles,
        galleryScroll: galleryScroll,
        lyricsScroll: lyricsScroll,
        prefetch: prefetch,
      );
    }
    final _HudSink sink = _HudSink();
    // 本帧绑定：滚动标签与静态 hudText 走同一个 sink、同一发射顺序，
    // ink 取同一 hudInk(dark)，暗/亮主题不会画出两套颜色。
    ports.beginFrame(
      sink: sink,
      time: animationTime,
      ink: hudInk(dark),
      animate: animateText,
    );
    // 塞壬专属字样（「＋ 塞壬曲库」/ `SIREN RECORDS`/「查看曲库 →」）一律按平台名判，
    // 不只信宿主那枚布尔快照（见 [basicIsSirenPlatform]）。
    final bool sirenPlatform = basicIsSirenPlatform(isSirenProvider, providerName);
    HudChrome(sink, ports, dark: dark).chromeView(
      width: width,
      archiveMode: state.phase == BasicPhase.library && !portrait,
      // 场景铺满整窗（见 basicSceneStageRect），3D 会画到右栏文字下面，所以归档态必须
      // 让 HudChrome 自己盖右栏遮罩（lib/hud/pages/chrome.dart:231 的 archiveMask，
      // fadeWidth 300 = 原 Qt 的 NativeHud.cpp:313-330 FadeWidth）。
      suppressMask: false,
      libraryName: basicLibraryTitle(state, providerName: providerName),
      isLocal: localPlatform,
      isSiren: sirenPlatform,
      uid: accountUid,
      provider: providerId,
      archiveMaskStrength: archiveMaskStrength.round(),
      updaterAvailable: false,
    );

    // 歌手页是目录，不是曲目详情：`openArtistDirectory` 会把第一首放进 `state.song`，
    // 照 `songPage` 判会画成那首歌的详情卡。目录优先，横屏走资料库列表。
    final bool artistDirectory = state.directory?.kind == 'artist';
    final bool songPage = state.song != null &&
        (state.phase == BasicPhase.lyrics ||
            (!artistDirectory && state.phase == BasicPhase.detail));
    if (songPage) {
      final detail.SongDetailDrawing drawing = detail.renderSongDetail(
        _detailState(
          state,
          providerId: providerId,
          providerName: providerName,
          isSiren: sirenPlatform,
          commentsAvailable: commentsAvailable,
          // 喜欢态与本机集合同源（Qt `NativeHud.cpp:472` 的 `selectedLiked`）：
          // 端口没接上就当"未知/未喜欢"，不伪造已喜欢。
          songLiked: state.song == null
              ? false
              : ports.songLiked?.call(state.song!.id) ?? false,
          // 喜欢按钮的可点条件：有当前曲目且宿主的喜欢端口存在。平台不支持的
          // 情况下宿主 `music:like` 会给可见提示（不静默），不会变成死按钮。
          canMutateLike: state.song != null && ports.songLiked != null,
        ),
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
        if (lyricsOffsetOpen) {
          // Qt `modal == "lyrics-offset"`：浮层是**面板之上的独立一层**
          // （`NativeHudModal.cpp:83-119`），自带面板底色与六个命中，
          // 不铺遮罩、不抢外部点击。几何全在 lyrics_offset_modal 里按 1080 舞台。
          final lyrics_offset.LyricsOffsetModalFrame popover =
              lyrics_offset.LyricsOffsetModal(
            lyrics_offset.LyricsOffsetModalState(
              width: width,
              opacity: 1,
              offset: 0,
              offsetMs: state.lyricsOffsetMs,
              globalOffsetMs: state.lyricsGlobalOffsetMs,
              measureText: (String value, double size, String? weight, double tracking) =>
                  ports.glyphWidth(value, size, weight ?? 'regular'),
              dark: dark,
            ),
          ).build();
          // popover.hits 是六字段命中行（x,y,w,h,action,label），
          // `addDrawing` 的第二参要的是 Map 形式；这里按同一契约解码。
          sink.addDrawing(
            _commandRows(popover.commands),
            <Map<String, Object?>>[
              for (final List<Object?> row in popover.hits)
                <String, Object?>{
                  'x': row[0],
                  'y': row[1],
                  'width': row[2],
                  'height': row[3],
                  'action': row[4],
                  'label': row[5],
                },
            ],
          );
        }
      }
    } else {
      _paintLibrary(
        sink,
        ports,
        state,
        width,
        portrait: portrait,
        listPosition: listPosition,
        trackListMode: trackListMode,
        providerId: providerId,
        providerName: providerName,
        isSirenProvider: isSirenProvider,
        accountUid: accountUid,
        localPlatform: localPlatform,
      );
    }

    // 横屏播放队列面板（Qt `modal == "player"`）：宿主先画全舞台遮罩 + 836 面板底，
    // 面板内容由 queue_modal 产出（NativeHudModal.cpp:163-186 对 player 不走标题区）。
    if (modal == 'search') {
      // Qt `modal == "search"` 走通用弹层路径（`Qt/src/NativeHudModal.cpp:163-202`）：
      // 遮罩 + 贴右的面板 + 标题带，内容由 NativeHudSearch 在面板内画
      // （工具栏 / 分类 / 分组 / 表头 / 列表 / 页脚）。这里把同一套内容交给
      // search_panel，行数据复用竖屏检索页已移植的投影（见 _portraitSearchRows）。
      _paintSearchModal(
        sink,
        ports,
        state,
        width,
        dark,
        searchScroll,
        localMusicEnabled,
      );
    } else if (modal == 'queue') {
      _paintQueueModal(sink, ports, state, width, height, dark, queueOffset);
    } else if (modal == 'comments' && comments != null) {
      _paintCommentsPanel(sink, ports, comments, width, height, dark, commentsScroll);
    } else if (modal == 'mv' && mv != null) {
      _paintMvModal(sink, ports, mv, width, mvPositionMs, dark);
    } else if (modal == 'login' && loginState != null) {
      _paintLoginModal(sink, ports, loginState, loginMethods, loginProviderName, loginScanHint,
          loginDeviceNotice, loginCooldownLabel, width, dark);
    } else if (modal == 'provider') {
      _paintProviderModal(sink, ports, providers, providerId, providerAccounts, width, dark,
          localMusicEnabled);
    } else if (modal == 'discover') {
      // 横屏发现页走 Qt 的桌面弹层：`discoverModalBounds` 外框里由 `DiscoverCard`
      // 自己画面板、tabs、档案网格与页脚；按竖屏稿整屏拉伸会让页头与标题重叠。
      // 方向只由这一页自己的像素滚动量推（横屏 DiscoverCard 的 scroll 就是舞台
      // px，与竖屏网格滚动量单位不同，不能混用）。
      final int direction = prefetch == null
          ? 0
          : prefetch.sample(
              identity: basicDiscoverPrefetchIdentity(
                tab: (discover ?? BasicDiscoverSnapshot.empty).tab,
                columns: archiveColumns,
              ),
              scroll: discoverScroll,
            );
      _paintDiscoverPanel(
        sink,
        ports,
        width,
        height,
        dark,
        discover,
        discoverScroll,
        scrollDirection: direction,
        onPrefetchImage: prefetch?.add,
      );
    } else if (modal == 'playlist-picker' || modal == 'saved') {
      // 我的音乐 / 发现页 / 加入歌单只有 393 网格的竖屏排版；横屏用同一套 painter
      // 按舞台高重采样（unit = 高度 / 852），保证内容与动作都可达。
      _paintPortraitPageInLandscape(
        sink,
        ports: ports,
        state: state,
        width: width,
        height: height,
        dark: dark,
        modal: modal,
        savedLane: savedLane,
        savedOverview: savedOverview,
        likedRows: likedRows,
        playlistRows: playlistRows,
        savedNotice: savedNotice,
        savedProviderName: savedProviderName,
        savedUserName: savedUserName,
        savedOverviewRows: savedOverviewRows,
        savedShowArtists: savedShowArtists,
        savedScroll: savedScroll,
        savedTitle: savedTitle,
        savedGalleryTiles: savedGalleryTiles,
        galleryScroll: galleryScroll,
        discover: discover,
        pickerPlaylists: pickerPlaylists,
        pickerNotice: pickerNotice,
        canCreatePlaylist: canCreatePlaylist,
        pickerScroll: pickerScroll,
        prefetch: prefetch,
      );
    }

    // 输出音量块读 `PlatformCapabilities.forTarget`：移动端该特性恒假，只剩「系统音量」。
    final player.PlayerBarDrawing bar = player.renderPlayerBar(
      _playerState(
        state,
        musicVideo: mvAvailable,
        volume: volume,
        applicationVolume:
            PlatformCapabilities.forTarget(defaultTargetPlatform).applicationVolume,
      ),
      player.PlayerBarRect(0, height - player.playerBarRowHeight, width, player.playerBarRowHeight),
      dark,
      ports,
    );
    sink.addDrawing(bar.commands, bar.hits);

    // 横屏检索条也是一枚文本输入框：注册成 field 之后 `_dispatch` 的
    // 「输入框优先」路径才会把点击交给宿主去要焦点。漏了这一步，横屏点检索条
    // 弹不出键盘（`search_panel` 只画底色，输入文本在 Overlay 里）。
    final Map<String, Rect> fields = <String, Rect>{};
    if (modal == 'search') {
      final search_panel.SearchPanelGeometry geometry =
          search_panel.searchPanelGeometry(width);
      final ModalShellBounds bounds = geometry.bounds;
      // 输入层（Qt/qml/Overlay.qml:563-565）用的是 `bounds.y + 180` 与高 54，
      // 而画出来的条是 172..238（上下各留 8 的内边距），命中要跟输入层同源。
      fields['search'] = Rect.fromLTWH(
        bounds.left + modal_shell.kModalShellHeaderInset,
        geometry.barTop + 8,
        math.max(0.0, bounds.width - modal_shell.kModalShellHeaderInset * 2),
        54,
      );
    }
    final bool animating = ports.endFrame();
    _generation += 1;
    return BasicHudFrame(
      generation: _generation,
      commands: sink.commands,
      hits: sink.hits,
      fields: fields,
      animating: animating,
      prefetch: prefetch?.settle(),
    );
  }

  /// 分类检索页的行：把 `BasicViewState.searchRows` 的 Map 投影成
  /// [PortraitSearchKindsRow]（标题 / 明细行 / 右锚戳 / 点击动作）。
  ///
  /// 动作串按分类分派（Qt `NativeHudMusic.cpp` 的 `result` 与 `index` 两个分支）：
  /// 曲目行用 `music:index:<i>`（只选中，进入详情由宿主再决定），专辑/歌单/歌手行
  /// 用 `music:expand:<percentEncoded 标题>`，与 Qt `music:expand:` 同一个词表。
  /// 百科正文的内容总高（网格单位，估算）：拖动的上界与绘制用同一套规则。
  ///
  /// 换行只取决于 `PortraitCanvas.wrappedLines`，但这里没有画布，只能按「每行
  /// 约 N 个字符折一行」粗估——宁可比实际多一点（多出来的部分只是拖不到底）。
  static double _wikiContentHeight(BasicWikiPageModel? page) {
    if (page == null || page.lines.isEmpty) {
      return 0;
    }
    // 393 网格下 13 号正文一行约 28 个汉字宽；按网格宽度换算成每行容量。
    double total = 0;
    for (final String line in page.lines) {
      final int colon = line.indexOf('：');
      final bool headed = colon > 0 && colon < line.length - 1;
      final String body = headed ? line.substring(colon + 1) : line;
      final int lines = math.max(1, (body.length / 26).ceil());
      total += (headed ? 15.0 : 0.0) + lines * 13 * 1.5 + 16;
    }
    return total;
  }

  /// 检索行的明细口径（Qt `NativeHudSearch.cpp:196-202` 的 `searchRowDetail`）：
  /// 优先艺人，否则专辑；有条目播放数时追加 ` / N 次播放`。
  static String _searchRowDetail(Map<String, Object?> item) {
    final String artist = (item['artist'] ?? '').toString();
    final String detail = artist.isNotEmpty
        ? artist
        : (item['album'] ?? '').toString();
    final Object? playCount = item['playCount'];
    if (playCount is num && playCount > 0) {
      return '$detail / ${playCount.round()} 次播放';
    }
    return detail;
  }

  /// 检索行的动作串（Qt `NativeHudSearch.cpp:208-211` 的 `music:result` 分派，
  /// 本仓库用语义动作替代 lane/index 二元组）。
  static String _searchRowAction(BasicViewState state, Map<String, Object?> item, int index) {
    final String kind = (item['kind'] ?? '').toString();
    final String title = (item['title'] ?? '').toString();
    return switch (kind) {
      // 远端（插件平台）的行不在本地 lane 里：`music:index:<i>` 会指到塞壬曲库，
      // 所以换成专用动作，由宿主向插件要播放地址再打开。
      'song' => state.searchRemote
          ? 'music:search-open:$index'
          : 'music:index:$index',
      'album' => 'music:search-album:${Uri.encodeComponent(title)}',
      'playlist' => 'music:search-playlist:${Uri.encodeComponent(item['id']?.toString() ?? '')}',
      _ => 'music:search-artist:${Uri.encodeComponent(title)}',
    };
  }

  /// 横屏检索面板的行：Qt 的列式口径（编号 / 标题 / 分类标签 / 明细 / 查看），
  /// 见 `Qt/src/NativeHudSearch.cpp:176-214` 的 `resultListRow`。
  static List<search_panel.SearchPanelRow> _searchPanelRows(BasicViewState state) {
    final List<search_panel.SearchPanelRow> rows = <search_panel.SearchPanelRow>[];
    for (final Map<String, Object?> item in state.searchRows) {
      final String kind = (item['kind'] ?? '').toString().toUpperCase();
      rows.add((
        id: (item['id'] ?? '').toString(),
        title: (item['title'] ?? '').toString(),
        detail: _searchRowDetail(item),
        kind: kind.isEmpty ? 'SONG' : kind,
        action: _searchRowAction(state, item, rows.length),
      ));
    }
    return rows;
  }

  static List<PortraitSearchKindsRow> _portraitSearchRows(BasicViewState state) {
    final List<PortraitSearchKindsRow> rows = <PortraitSearchKindsRow>[];
    for (final Map<String, Object?> item in state.searchRows) {
      final String kind = (item['kind'] ?? '').toString();
      final String title = (item['title'] ?? '').toString();
      final String detail = _searchRowDetail(item);
      // 曲目行右侧是时长（Qt `MusicData::time(value)`），专辑/歌手是曲目数，
      // 歌单没有右列（参考图 m13779 的 `03:21` 就是这一列）。
      final String stamp = switch (kind) {
        'album' => '${item['trackCount'] ?? 0} 首',
        'artist' => '${item['trackCount'] ?? 0} 首',
        'playlist' => '歌单',
        _ => _trackTime(item['durationMs']),
      };
      // 行点击按分类分派：曲目只选中（`music:index:<i>`，与 Qt 的行下标同义）；
      // 专辑进专辑列（Qt `selectResult(open=true)` 对非 song 走 enterDirectory）；
      // 歌手/歌单本仓库还没有详情页，给可见反馈而不是静默吞掉。
      final String action = _searchRowAction(state, item, rows.length);
      rows.add((title: title, artist: detail, stamp: stamp, action: action));
    }
    return rows;
  }

  /// 毫秒 → `mm:ss`（Qt `MusicData::time`；未知时长回空串，行右列留白）。
  static String _trackTime(Object? durationMs) {
    final double ms = durationMs is num ? durationMs.toDouble() : 0;
    if (ms <= 0) {
      return '';
    }
    final int seconds = ms.round() ~/ 1000;
    final int minutes = seconds ~/ 60;
    final int rest = seconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${rest.toString().padLeft(2, '0')}';
  }

  /// 竖屏一帧：`Qt/src/ResponsiveHudPages.cpp` 的 archive 页。
  ///
  /// 页面集合当前只有归档主页这一屏；详情/歌词/检索/设置仍由既有 Flutter 层
  /// （弹层与 widget 窗口）负责，不在这一帧里画——竖屏移植只改「主页长什么样」。
  static BasicHudFrame _buildPortraitFrame({
    double albumInfoScroll = 0,
    double wikiScroll = 0,
    double artistScroll = 0,
    double discoverScroll = 0,
    double resultScroll = 0,
    double providerScroll = 0,
    double pickerScroll = 0,
    required BasicViewState state,
    required BasicGlyphPorts ports,
    required double width,
    required double height,
    required bool dark,
    double? listPosition,
    double animationTime = 0,
    bool animateText = false,
    String modal = '',
    double stageScale = 0,
    double safeBottomLogical = 0,
    BasicAuxPages? aux,
    double? queueScroll,
    bool queueModesExpanded = false,
    PluginSnapshot? plugins,
    PluginManifest? pluginDetail,
    bool pluginDetailEnabled = true,
    bool pluginDetailUserInstalled = true,
    bool pluginDetailCanRollback = false,
    String pluginMessage = '',
    bool songOptionsExpanded = false,
    bool commentsAvailable = false,
    bool mvAvailable = false,
    String songOptionsDetail = '',
    String songOptionsDetailBody = '',
    List<ProviderDescriptor> providers = const <ProviderDescriptor>[],
    String providerId = '',
    String providerName = basicLibraryName,
    bool isSirenProvider = true,
    /// 当前登录会话的用户 id（Qt `uid`）：页脚会话串来自它，空串才是 `GUEST SESSION`。
    String accountUid = '',
    /// 当前平台是否本地曲库（Qt `music.isLocal()`）：本地平台页脚/发现文案不同。
    bool localPlatform = false,
    Map<String, ProviderAccount?> providerAccounts = const <String, ProviderAccount?>{},
    String providerUserName = '',
    bool localMusicEnabled = true,
    PortraitCommentsModel? comments,
    double commentsScroll = 0,
    LoginState? loginState,
    List<ProviderLoginMethod> loginMethods = const <ProviderLoginMethod>[],
    String loginProviderName = '',
    String loginScanHint = '',
    String loginDeviceNotice = '',
    String loginCooldownLabel = '',
    int loginSmsRetrySeconds = 0,
    int savedLane = 0,
    bool savedOverview = true,
    List<PortraitLikesRow> likedRows = const <PortraitLikesRow>[],
    List<PortraitPlaylistRow> playlistRows = const <PortraitPlaylistRow>[],
    String savedNotice = '',
    MvPanelModel? mv,
    double mvPositionMs = 0,
    double mvScroll = 0,
    List<(String, String, int)> pickerPlaylists =
        const <(String, String, int)>[],
    String pickerNotice = '',
    bool canCreatePlaylist = false,
    String savedProviderName = '',
    String savedUserName = '',
    List<PortraitSavedOverviewRow> savedOverviewRows = const <PortraitSavedOverviewRow>[],
    bool savedShowArtists = false,
    double savedScroll = 0,
    /// 竖屏收藏列的页头标题（= 当前列名，Qt `NativeHud.cpp:487` 的 `collectionTitle`）。
    String savedTitle = '',
    /// 竖屏封面网格页的卡片（lane 3 = 收藏歌单、lane 4 = 收藏专辑）。
    List<PortraitGalleryTile> savedGalleryTiles = const <PortraitGalleryTile>[],
    /// 竖屏收藏列封面网格页（lane≥2 的「收藏歌单 / 收藏专辑」）的滚动量（网格单位）。
    double galleryScroll = 0,
    /// 竖屏歌词页的手动滚动量（画布网格）。
    ///
    /// **null = 跟随播放行**（Qt `m_followLyrics` 为真时用 `m_lyricScroll` 把当前行
    /// 移到目标位置）。用户拖动一次后宿主写成具体值，页面按它画，直到重新进入
    /// 歌词页（Qt 在 `newScope` 里把 `m_followLyrics` 复位成真）。
    double? lyricsScroll,
    /// 相邻行封面收集器；null = 不预热。
    BasicHudPrefetch? prefetch,
    /// 发现页（`modal == 'discover'`）：tab chip、条目、状态行与「加载更多」。
    /// 发现页（`modal == 'discover'`）的一帧快照；null = 不进发现页。
    BasicDiscoverSnapshot? discover,
  }) {
    final _HudSink sink = _HudSink();
    ports.beginFrame(sink: sink, time: animationTime, ink: hudInk(dark), animate: animateText);
    final PortraitMetrics metrics = _portraitMetrics(ports);
    final double unit = portraitUnit(width, stageScale: stageScale);
    // 帧前先按这一页自己的滚动量定方向：两人一页一个 identity（模态页 + tab/lane +
    // 列数），切页/切 tab/换列数时追踪器重新落种，不会把「归零」算成反向滚动。
    final int discoverDirection = prefetch == null || modal != 'discover'
        ? 0
        : prefetch.sample(
            identity: basicDiscoverPrefetchIdentity(
              tab: (discover ?? BasicDiscoverSnapshot.empty).tab,
              columns: portraitDiscoverColumnsForWidth(
                portraitGridWidth(width, stageScale: stageScale),
              ),
            ),
            scroll: discoverScroll,
          );
    final int galleryDirection = prefetch == null || modal != 'saved' || savedLane < 3
        ? 0
        : prefetch.sample(
            identity: basicGalleryPrefetchIdentity(
              lane: savedLane,
              columns: portraitTileColumnsForWidth(
                portraitGridWidth(width, stageScale: stageScale),
              ),
            ),
            scroll: galleryScroll,
          );
    // 页面铺满舞台：网格宽度 = 舞台宽 / unit（元素按 1.3dp 缩小，页宽跟着变宽），
    // 页面里的右缘常量都读 canvas.gridWidth，不能再写死 393。
    final double gridWidth = portraitGridWidth(width, stageScale: stageScale);
    final PortraitCanvas canvas = PortraitCanvas(
      metrics: metrics,
      unit: unit,
      gridWidth: gridWidth,
      height: portraitGridHeight(height, unit),
      // 底部手势区只留真实内缩：画布高度已扣过安全区，再按设计稿留 34 会把底栏顶高。
      gestureInset: portraitGestureInsetOf(
        unit: unit,
        stageScale: stageScale,
        safeBottomLogical: safeBottomLogical,
      ),
      dark: dark,
    );
    final List<BasicListItem> items = state.currentLaneItems;
    // 索引还没就绪（worker 结果没到）：整列按下标 0 呈现，行数视为未知——
    // 行点击在这期间一律不可用（见 `_buildPortraitFrame` 的 rows 构造）。
    final int selected = !state.laneIndexReady
        ? 0
        : (state.selectedLaneIndex >= 0
            ? state.selectedLaneIndex.clamp(0, math.max(0, items.length - 1)).toInt()
            : _selectedRow(state, items));
    final player.PlayerBarState bar = _playerState(state, musicVideo: mvAvailable);
    // 空列/未接入的诚实文案：端口没接上本地集合时不能说「这里本来是空的」。
    // 索引 pending 是**暂时**没有行（worker 结果在飞），既不是空列也不是错误：
    // 说「正在更新…」而不是「暂无曲目」，滚动/行点击同时被闸住。
    final String emptyNotice = state.error.isNotEmpty
        ? state.error
        : (state.status.isNotEmpty
            ? state.status
            : (!state.laneIndexReady
                ? basicLaneIndexPendingNotice
                : basicLaneEmptyNotice(
                    state.selectedLane,
                    localCollectionsAvailable: state.localCollectionsAvailable,
                    unresolvedLikedIds: state.localUnresolvedLikedIds,
                    remote: state.searchRemote,
                  )));
    final SirenSong? song = state.song;
    final BasicDirectory? directory = state.directory;
    // `songPage = m_song && modal.isEmpty() && !lyric && !comments`：
    // 必须同样要求 `modal.isEmpty()`，否则从详情页打开的弹层会被整页盖住。
    final bool songPage = song != null &&
        modal.isEmpty &&
        (state.phase == BasicPhase.detail || state.phase == BasicPhase.lyrics);
    final PortraitPlayer portraitPlayer = PortraitPlayer(
      title: bar.title,
      artist: bar.artist,
      cover: bar.cover,
      hasTrack: bar.hasTrack,
      playing: bar.playing,
      positionMs: bar.positionMs,
      durationMs: bar.durationMs,
    );
    // 辅助页（歌手页 / 歌曲百科 / 专辑信息）：数据由宿主从 controller 装箱传进来
    // （见 [BasicAuxPages]），三页自己 finish，不经 shell。
    final BasicWikiPageModel? wikiPage = modal == 'wiki' ? aux?.wiki : null;
    final BasicAlbumInfoPageModel? albumInfoPage =
        modal == 'album-info' ? aux?.albumInfo : null;
    final BasicArtistPageModel? artistPage =
        modal.isEmpty && state.phase == BasicPhase.detail && directory?.kind == 'artist'
            ? aux?.artist
            : null;
    // Qt 的收尾对每一页都画播放条与底栏；百科/专辑信息/歌手等自有页面照此收尾，
    // 否则底部整块空白、也切不了 tab。
    final double pageContentBottom = math.max(0, canvas.height - canvas.footerHeight);
    void finishWithFooter(PortraitNav? nav) {
      canvas.ensureScale();
      paintPortraitFooter(canvas, player: portraitPlayer, nav: nav);
      canvas.finish();
    }

    if (wikiPage != null) {
      canvas.contentBottom = pageContentBottom;
      paintPortraitWikiPage(
        canvas,
        title: wikiPage.title,
        artist: wikiPage.artist,
        cover: wikiPage.cover,
        lines: wikiPage.lines,
        status: wikiPage.status,
        loading: wikiPage.loading,
        backAction: 'close-modal',
        scroll: wikiScroll,
        // 上界由页面自报：正文按真实折行量出高度，宿主按 `length / 26` 估行数
        // 在窄屏/长词条上会与实际渲染不一致。
        onLayout: (double maximum) {
          BasicHudFrame._portraitWikiMaxScroll = maximum;
        },
      );
      finishWithFooter(null);
    } else if (albumInfoPage != null) {
      canvas.contentBottom = pageContentBottom;
      paintPortraitAlbumInfoPage(
        canvas,
        title: albumInfoPage.title,
        artist: albumInfoPage.artist,
        cover: albumInfoPage.cover,
        date: albumInfoPage.date,
        description: albumInfoPage.description,
        trackCount: albumInfoPage.trackCount,
        songs: albumInfoPage.songs,
        status: albumInfoPage.status,
        loading: albumInfoPage.loading,
        selectedIndex: albumInfoPage.selectedIndex,
        backAction: 'close-modal',
        scroll: albumInfoScroll,
        // 上界由页面自报：真实视口 = 封面卡 + 简介排版之后剩下的那块，
        // 宿主写死的「一屏 = 420 网格」在矮屏/高屏上都不成立。
        onLayout: (double maximum) {
          BasicHudFrame._portraitAlbumInfoMaxScroll = maximum;
        },
      );
      finishWithFooter(null);
    } else if (artistPage != null) {
      canvas.contentBottom = pageContentBottom;
      paintPortraitArtistPage(
        canvas,
        artist: artistPage.name,
        cover: artistPage.cover,
        tab: artistPage.tab,
        tracks: artistPage.tracks,
        albums: artistPage.albums,
        status: artistPage.status,
        loading: artistPage.loading,
        selectedIndex: artistPage.selectedIndex,
        backAction: 'back',
        scroll: artistScroll,
        // 上界由页面自报：listTop 依赖封面卡与两个 tab 的真实排布，
        // 宿主按「行数 × 68 − 半屏」估出的小屏/大屏偏差都在这里消掉。
        onLayout: (double maximum) {
          BasicHudFrame._portraitArtistMaxScroll = maximum;
        },
      );
      finishWithFooter(PortraitNav.archive);
    } else if (modal == 'queue') {
      // Qt compact `queue()`（ResponsiveHudPages.cpp:468-533）：通用页头（只有返回
      // 箭头 + close-modal，没有设置齿轮）+ 内容自 158 起；播放条与底栏由 shell 画
      // （Qt 队列页的底栏 active=""，所以 nav 传 null）。
      paintPortraitShell(
        canvas,
        player: portraitPlayer,
        nav: null,
        header: (PortraitCanvas c) => c.header(
          '播放队列',
          back: true,
          backAction: 'close-modal',
          showSettings: false,
        ),
        content: (PortraitCanvas c, double pageBottom) => paintPortraitQueuePage(
          c,
          title: bar.title,
          artist: bar.artist,
          tracks: _portraitQueueRows(state),
          currentIndex: state.queueIndex,
          mode: state.queueMode,
          modesExpanded: queueModesExpanded,
          // Android/iOS 的 PlatformFeatures::ApplicationVolume 恒 false（见 _playerState）。
          applicationVolume: bar.applicationVolume,
          volume: 0,
          scroll: queueScroll,
          // Qt 布局收尾统一夹取（`m_maximum = max(0, end - c.contentBottom)`），
          // 宿主拖动用同一帧的真值，不按行数另估。
          onLayout: (double resolved, double maximum) {
            _portraitQueueScroll = resolved;
            _portraitQueueMaxScroll = maximum;
          },
        ),
      );
    } else if (songPage) {
      // Qt compact：song() / lyrics() 是两页，共用「档案 + 封面 + 进度 + 传输」骨架。
      _paintPortraitSongPage(
        canvas,
        state,
        song,
        items.length,
        selected,
        ports,
        commentsAvailable: commentsAvailable,
        lyricsScroll: lyricsScroll,
      );
    } else if (modal == 'provider') {
      // Qt compact `providerPage`（ResponsiveHudPages.cpp:612-701）：通用页头
      // （只有返回箭头 + close-modal，没有设置齿轮）+ 内容自 158 起。播放条与底栏
      // 由 shell 画（Qt 平台页的底栏 active=""，所以 nav 传 null）。
      paintPortraitShell(
        canvas,
        player: portraitPlayer,
        nav: null,
        header: (PortraitCanvas c) => c.header(
          '音乐平台',
          back: true,
          backAction: 'close-modal',
          showSettings: false,
        ),
        content: (PortraitCanvas c, double pageBottom) => paintPortraitProviderPage(
          c,
          // Qt `providerCardsState()`：`PlatformFeatures::LocalMusic` 关掉时 `local`
          // 不进列表。过滤在调用方做（页面文档明确不重复判断）。
          providers: localMusicEnabled
              ? providers
              : providers
                  .where((ProviderDescriptor d) => d.id != 'local')
                  .toList(growable: false),
          currentId: providerId,
          accounts: providerAccounts,
          scrollOffset: providerScroll.toString(),
          userName: providerUserName,
          // 上界由页面自报（`end - contentBottom`）：ACCOUNT 段随平台类型在
          // 130/100/128 三种高度之间切换，宿主按「平台数 × 64 + 固定页头」估必错。
          onLayout: (double maximum) {
            BasicHudFrame._portraitProviderMaxScroll = maximum;
          },
        ),
      );
    } else if (modal == 'comments' && comments != null) {
      // Qt compact 的评论页（ResponsiveHudLayout.cpp:186-205）：与歌词页同级，
      // 页头自己画（`c.header('歌曲评论', back: true, showSettings: false)`）+
      // 「COMMENT ARCHIVE / 评论档案」小标，内容自 158 起。
      // 与 Qt 同一分工：页面不夹取滚动，宿主把 scroll 夹在 [0, maximumScroll]
      // （Qt `ResponsiveHudLayout.cpp:238-244` 同一处夹取）。
      canvas.contentBottom = pageContentBottom;
      final PortraitCommentsLayout commentsLayout = paintPortraitCommentsPage(
        canvas,
        model: comments,
        // Qt 里评论页的返回不是 close-modal：`ResponsiveHudLayout.cpp:207-218`
        // 在 `!home && modal.isEmpty()` 时把它改写成 `music:comments-close`
        // （竖屏 commentsMode 是 m_music 上的开关，不属于 modal 栈）。
        // 宿主 `basic_app.dart:5142` 两个动作都接，但走 Qt 的动作名才能对上
        // 真值（close-modal 在评论页还会顺带跑一遍弹层收尾）。
        backAction: 'music:comments-close',
        scroll: commentsScroll,
      );
      BasicHudFrame._portraitCommentsMaxScroll = commentsLayout.maximumScroll;
      finishWithFooter(null);
    } else if (modal == 'login' && loginState != null) {
      // Qt compact 的登录页（NativeHud::loginPanel 的竖屏对应实现）：整页纸色 +
      // 通用页头（返回箭头 + close-modal），内容由 portrait_pages_login 排布。
      canvas.contentBottom = pageContentBottom;
      paintPortraitLoginPage(
        canvas,
        state: loginState,
        methods: loginMethods,
        providerName: loginProviderName,
        scanHint: loginScanHint,
        deviceNotice: loginDeviceNotice,
        cooldownLabel: loginCooldownLabel,
        smsRetrySeconds: loginSmsRetrySeconds,
      );
      finishWithFooter(null);
    } else if (modal == 'mv' && mv != null) {
      // 竖屏 MV 页（`lib/hud/portrait/portrait_pages_mv.dart`）：Qt 移动端从不进
      // MV（`Qt/src/PlatformFeatures.h:23-27` 的 `MusicVideo = !RHINE_MOBILE && …`），
      // 所以这一屏没有 Qt 版式真值，几何按竖屏 393 网格自拟（页面文件头已写明）。
      canvas.contentBottom = pageContentBottom;
      paintPortraitMvPage(
        canvas,
        model: mv,
        position: mvScroll,
        // 上界是**条目单位**（版本数 - 可视行数），与网格无关，所以直接回存。
        onLayout: (double maximum) {
          BasicHudFrame._portraitMvMaxScroll = maximum;
        },
      );
      finishWithFooter(null);
    } else if (modal == 'settings') {
      // Qt compact 的设置是「终端页」：页头（品牌/标题/编号块/校准刻度）+ 内容
      // 由一页铺到 h-144，底下播放条与底栏照旧。内容本身是真实 widget 层
      // （lib/basic/basic_settings_portrait.dart），这里只画 chrome + 页头。
      paintPortraitShell(
        canvas,
        player: portraitPlayer,
        nav: PortraitNav.settings,
        // 页头右上角那枚「我的音乐」入口（Qt `header()` 在设置页画 user 图标、
        // 路由 `saved`）；不画的话竖屏就没有进总览页的路径了。
        header: (PortraitCanvas header) => paintPortraitTerminalHeader(
          header,
          title: '设置',
          code: '03',
          identifier: 'SETTINGS / 终端配置',
          trailingIcon: 'user',
          trailingAction: 'saved',
          trailingLabel: '我的音乐',
        ),
      );
    } else if (modal == 'playlist-picker') {
      // Qt compact `music:add-to-playlist` 打开的是通用列表弹层
      // （`NativeHudMusic.cpp:483-486` + `NativeHudModal.cpp` 的列表分支），
      // 393 网格下没有独立版式，这里按同一网格拟一页（页头 + 歌单行 + 空态）。
      canvas.contentBottom = pageContentBottom;
      paintPortraitPlaylistPicker(
        canvas,
        playlists: pickerPlaylists,
        notice: pickerNotice,
        canCreate: canCreatePlaylist,
        scroll: pickerScroll,
        // 上界由页面自报：视口 = 内容底减掉「＋ 创建歌单」那条操作带，
        // 与歌单数量无关，只有页面自己知道。
        onLayout: (double maximum) {
          BasicHudFrame._portraitPickerMaxScroll = maximum;
        },
      );
      finishWithFooter(null);
    } else if (modal == 'discover') {
      // Qt compact 的发现页是终端页（`ResponsiveHudLayout.cpp:150-176` 的
      // `modal == "discover"` ⇒ `01 DISCOVER / 音乐观察`），内容按
      // `ResponsiveHudPages.cpp:376-470` 的三分支择一。
      final BasicDiscoverSnapshot page = discover ?? BasicDiscoverSnapshot.empty;
      paintPortraitShell(
        canvas,
        player: portraitPlayer,
        nav: PortraitNav.discover,
        content: (PortraitCanvas c, double bottom) => paintPortraitDiscoverPage(
          c,
          tabs: page.tabs,
          tab: page.tab,
          tools: page.tools,
          categories: page.categories,
          categoryPicker: page.categoryPicker,
          entries: page.entries,
          status: page.status,
          more: page.more,
          loadingMore: page.loadingMore,
          // 拖动时用宿主传进来的实时滚动量（快照里的 scroll 只是 Reset 初值）。
          scroll: discoverScroll,
          // 方向只由这一页自己的像素滚动量推（竖屏发现页单位是网格，与主库行号无关）。
          scrollDirection: discoverDirection,
          onPrefetchImage: prefetch?.add,
          // 上界由页面自报（页头/chip/瓦片/「加载更多」的真实高度只有页面知道）。
          onLayout: (double maximum) {
            BasicHudFrame._portraitDiscoverMaxScroll = maximum;
          },
        ),
      );
    } else if (modal == 'saved') {
      // Qt compact 的 `saved` 是**三态**（`ResponsiveHudLayout.cpp:455-464` 与
      // `ResponsiveHudPages.cpp:845-1010`）：总览（`m_savedOverview`）、喜欢列
      // （`musicCollection == 1`）、歌单列（其它）。总览由
      // `portrait_saved_overview.dart` 按 `library()` 的总览分支实现，
      // 另两列复用收藏页。
      paintPortraitShell(
        canvas,
        player: portraitPlayer,
        nav: null,
        content: (PortraitCanvas c, double bottom) {
          if (savedOverview) {
            // Qt compact `library()` 的总览分支（ResponsiveHudPages.cpp:858-892）：
            // 平台卡 + 「收藏与档案」索引行（四个收藏列 + 播放历史 + 设置 + 创建歌单）。
            final double end = paintPortraitSavedOverview(
              c,
              providerName: savedProviderName,
              userName: savedUserName,
              collectionRows: savedOverviewRows,
              showArtists: savedShowArtists,
              canCreatePlaylist: canCreatePlaylist,
              scroll: savedScroll,
            );
            // Qt 收尾夹取：`m_maximum = max(0, end - c.contentBottom)`
            // （ResponsiveHudLayout.cpp:224）。总览页没有列表内视口，直接用它。
            _portraitSavedMaxScroll = math.max(0.0, end - bottom);
          } else if (savedLane >= 3) {
            // Qt `library()` 的 gallery 分支（ResponsiveHudPages.cpp:916-941）：
            // lane≥2 且条目不是曲目时画「chip 行 + 两列封面网格」，不是行式歌单页。
            // 智能指针式硬折叠（把 3/4 都当 2）是用户报的「点收藏专辑进我的歌单」
            // 的根因：五列各有各的行投影，不能共用一页。
            paintPortraitGalleryPage(
              c,
              title: savedLane < state.laneColumns.length
                  ? state.laneColumns[savedLane]
                  : savedTitle,
              chips: _savedGalleryChips(state),
              selectedLane: savedLane,
              tiles: savedGalleryTiles,
              loading: state.loading,
              notice: savedNotice,
              scroll: galleryScroll,
              scrollDirection: galleryDirection,
              onPrefetchImage: prefetch?.add,
              onLayout: (double maximum) => _portraitSavedMaxScroll = maximum,
            );
          } else if (savedLane == 2) {
            paintPortraitPlaylistsPage(
              c,
              rows: playlistRows,
              selectedIndex: state.selectedLane == 2 ? 0 : -1,
              loading: state.loading,
              notice: savedNotice,
              canCreate: true,
              scroll: savedScroll,
              onLayout: (double maximum) => _portraitSavedMaxScroll = maximum,
            );
          } else {
            paintPortraitLikesPage(
              c,
              rows: likedRows,
              selectedIndex: state.selectedLane == 1 ? 0 : -1,
              loading: state.loading,
              notice: savedNotice,
              scroll: savedScroll,
              onLayout: (double maximum) => _portraitSavedMaxScroll = maximum,
            );
          }
        },
      );
    } else if (modal == 'search') {
      // Qt compact `library()` 的 search 分支（ResponsiveHudPages.cpp:941-990）：
      // 检索框 + 四分类 tab + 歌曲分类才有的分组条 + `01 检索结果 INDEX / N` +
      // 结果行。行数据来自 `BasicViewState.searchRows`（分类检索索引的 items，
      // 每项是 Qt `MusicData::item` 形状的 Map），已按分组视图过滤。
      paintPortraitShell(
        canvas,
        player: portraitPlayer,
        nav: PortraitNav.search,
        content: (PortraitCanvas c, double bottom) => paintPortraitSearchKindsPage(
          c,
          query: state.query,
          searchKind: state.searchKind,
          groupBy: state.searchGroup,
          activeGroup: state.searchGroupKey,
          rows: _portraitSearchRows(state),
          total: state.searchTotal,
          status: state.searchStatus.isEmpty ? emptyNotice : state.searchStatus,
          loading: state.loading,
          scroll: resultScroll,
          // 上界由页面自报：listTop 取决于检索框/tab/分组条/题头的实际占位。
          onLayout: (double maximum) {
            BasicHudFrame._portraitResultMaxScroll = maximum;
          },
        ),
      );
    } else if (modal == 'plugins' || modal == 'plugin-detail') {
      // Qt compact 插件页：通用页头（不是终端页头）+ 内容区由真实 widget 承担，
      // 播放条与底栏照旧由画布画。Qt 插件页的底栏没有高亮项（active=""），
      // 所以 nav 传 null；返回箭头在列表页关弹层（close-modal）、在详情页回列表
      // （plugin:close-detail）。
      final bool detail = modal == 'plugin-detail';
      paintPortraitShell(
        canvas,
        player: portraitPlayer,
        nav: null,
        header: (PortraitCanvas c) => c.header(
          detail ? '插件详情' : '插件管理',
          back: true,
          backAction: detail ? 'plugin:close-detail' : 'close-modal',
        ),
      );
    } else if (directory != null) {
      // Qt compact `collection()`：目录（歌单/专辑）内页。
      paintPortraitCollectionPage(
        canvas,
        title: basicLibraryTitle(state, providerName: providerName),
        subtitle: _portraitCollectionSubtitle(directory, items.length),
        // 目录封面是真实 URL（siren.mjs:209），像素由 BasicCoverImages 解码；
        // 拿不到就留空槽，不编假图。
        cover: directory.cover,
        rows: _MappedReadOnlyList<BasicListItem, (String, String, String, String)>(
          items,
          (BasicListItem item) => (item.title, item.artist, '', item.kind),
        ),
        index: selected,
        canPlayAll: items.isNotEmpty,
        emptyNotice: emptyNotice,
        // 目录内页与主页同一份滚动窗口真值（拖动中的 listPosition 优先）。
        position: listPosition ?? state.listPosition ?? selected.toDouble(),
        // Qt 每一页末尾都有播放条 + 底栏；目录内页按「资料库」高亮。
        player: portraitPlayer,
        nav: PortraitNav.archive,
      );
    } else {
      // 列名随平台走（Qt `registry.columns(provider)`）：插件 manifest 的五列是
      // 「搜索结果 / 喜欢的歌曲 / 我的歌单 / 收藏歌单 / 收藏专辑」，与塞壬不同名。
      final List<int> sourceOrder = state.laneColumns.length == basicSirenColumns.length
          ? basicSirenSourceOrder
          : <int>[for (int lane = 0; lane < state.laneColumns.length; lane++) lane];
      final List<PortraitTab> tabs = <PortraitTab>[
        for (final int lane in sourceOrder)
          if (lane >= 0 && lane < state.laneColumns.length)
            PortraitTab(label: state.laneColumns[lane], lane: lane),
      ];
      paintPortraitHome(
        canvas,
        archive: PortraitArchive(
          tabs: tabs,
          selectedLane: state.selectedLane,
          title: basicLibraryTitle(state, providerName: providerName),
          rows: _MappedReadOnlyList<BasicListItem, PortraitRow>(
            items,
            (BasicListItem item) => PortraitRow(title: item.title, kind: item.kind),
          ),
          index: selected,
          directory: false,
          canPlayAll: items.isNotEmpty,
          emptyNotice: emptyNotice,
        ),
        player: portraitPlayer,
        nav: PortraitNav.archive,
        listPosition: listPosition,
      );
    }
    // Qt `ResponsiveHudLayout.cpp:270-272`：选项面板是最后一层覆盖
    // （`if (m_songOptionsExpanded && (m_song || m_lyricsPage)) optionsSheet(c, source)`），
    // 所以它在整页画完之后叠上来，且只画 sheet 本身（遮罩不动）。
    if (songOptionsExpanded && (song != null || state.phase == BasicPhase.lyrics)) {
      // 页面 painter 以 `c.finish()` 收尾，会弹掉画布构造时的 `save + scale`；
      // 不补回来面板就按逻辑像素画成半尺寸，命中也跟着错位。
      canvas.ensureScale();
      // 整屏遮罩：Qt `ResponsiveLyrics.cpp:238` 的 `hit({0,118,393,h-118},
      // "mobile:song-options", "收起操作")` 就是"点面板外的任何地方收起"。
      // 先发遮罩命中（后发者优先，所以它必须在按钮热区之后加入？不——命中按
      // append-only 反向遍历，遮罩先加 ⇒ 按钮更晚 ⇒ 按钮优先，符合预期）。
      canvas.hit(
        Rect.fromLTWH(0, portraitSongOptionsMinTop, canvas.gridWidth,
            canvas.height - portraitSongOptionsMinTop),
        'mobile:song-options',
        '收起操作',
      );
      paintPortraitSongOptions(
        canvas,
        actions: _portraitSongOptionsActions(
          state,
          commentsAvailable: commentsAvailable,
          mvAvailable: mvAvailable,
        ),
        detail: songOptionsDetail,
        detailBody: songOptionsDetailBody,
      );
    }
    sink.commands.addAll(canvas.commands);
    sink.hits.addAll(canvas.hits);
    final Map<String, Rect> fields = <String, Rect>{...canvas.fields};
    final bool animating = ports.endFrame();
    _generation += 1;
    return BasicHudFrame(
      generation: _generation,
      commands: sink.commands,
      hits: sink.hits,
      fields: fields,
      animating: animating,
      prefetch: prefetch?.settle(),
    );
  }

  /// 竖屏页面用的字形度量端口（同一份 `ports`，竖屏与横屏重采样共用）。
  ///
  /// 与宿主 widget 层（竖屏弹层）共用同一份端口，见 [basicPortraitMetrics]。
  static PortraitMetrics _portraitMetrics(BasicGlyphPorts ports) =>
      basicPortraitMetrics(ports);

  /// 把竖屏专属页面（我的音乐 / 发现 / 加入歌单）重采样后叠进横屏帧。
  ///
  /// 这三页在 Qt 桌面端由 library 模态承载（`NativeHudLibrary.cpp` 的 saved 面板），
  /// 本仓库只实现了 compact 稿。横屏按 852 参考高度等比重采样，页面宽度跟随舞台，
  /// 右缘元素仍然贴边（painter 都读 `canvas.gridWidth`）。
  static void _paintPortraitPageInLandscape(
    _HudSink sink, {
    required BasicGlyphPorts ports,
    required BasicViewState state,
    required double width,
    required double height,
    required bool dark,
    required String modal,
    required int savedLane,
    required bool savedOverview,
    required List<PortraitLikesRow> likedRows,
    required List<PortraitPlaylistRow> playlistRows,
    required String savedNotice,
    required String savedProviderName,
    required String savedUserName,
    required List<PortraitSavedOverviewRow> savedOverviewRows,
    required bool savedShowArtists,
    required double savedScroll,
    required String savedTitle,
    required List<PortraitGalleryTile> savedGalleryTiles,
    required double galleryScroll,
    BasicDiscoverSnapshot? discover,
    List<(String, String, int)> pickerPlaylists = const <(String, String, int)>[],
    String pickerNotice = '',
    bool canCreatePlaylist = false,
    double pickerScroll = 0,
    BasicHudPrefetch? prefetch,
  }) {
    // 横屏：这些竖屏稿一律放进 Qt 桌面的模态外框（宽 min(1260, stage-100)、top 122、高 836），
    // 铺全舞台遮罩后整体平移到外框左上角，尺寸按外框高度算。
    final Rect panel = discoverModalBounds(width);
    hudFill(sink, const <Object?>[0.0, 0.0, 0.0, 0.42], 0, 0, width, height);
    hudFill(
      sink,
      dark ? const <Object?>[0.09, 0.115, 0.095, 1] : const <Object?>[0.973, 0.969, 0.933, 1],
      panel.left,
      panel.top,
      panel.width,
      panel.height,
    );
    const double referenceHeight = 852;
    final double unit = panel.height / referenceHeight;
    final PortraitCanvas canvas = PortraitCanvas(
      metrics: _portraitMetrics(ports),
      unit: unit,
      gridWidth: panel.width / unit,
      height: referenceHeight,
      dark: dark,
    );
    // 横屏帧没有迷你播放条与底栏，内容一直铺到页面底部再留一点余量。
    canvas.contentBottom = referenceHeight - 40;
    if (modal == 'discover') {
      final BasicDiscoverSnapshot page = discover ?? BasicDiscoverSnapshot.empty;
      // 方向只由这一页自己的像素滚动量推：横屏重采样用的是 `page.scroll`
      // （竖屏宿主另走 `discoverScroll`），两者单位不同，不能混用。
      final int direction = prefetch == null
          ? 0
          : prefetch.sample(
              identity: basicDiscoverPrefetchIdentity(
                tab: page.tab,
                columns: portraitDiscoverColumnsForWidth(canvas.gridWidth),
              ),
              scroll: page.scroll,
            );
      paintPortraitDiscoverPage(
        canvas,
        tabs: page.tabs,
        tab: page.tab,
        tools: page.tools,
        categories: page.categories,
        categoryPicker: page.categoryPicker,
        entries: page.entries,
        status: page.status,
        more: page.more,
        loadingMore: page.loadingMore,
        scroll: page.scroll,
        scrollDirection: direction,
        onPrefetchImage: prefetch?.add,
      );
    } else if (modal == 'playlist-picker') {
      // 横屏选择器是通用模态里的短列表（Qt `NativeHudModal` 列表分支自己滚），
      // 这里仍按竖屏稿重采样；滚动窗口由宿主传，横屏暂未接。
      paintPortraitPlaylistPicker(
        canvas,
        playlists: pickerPlaylists,
        notice: pickerNotice,
        canCreate: canCreatePlaylist,
        // 横屏选择器仍是短列表（没接拖动通道），这里传 0 保持首行贴顶；
        // 传 `pickerScroll` 会把竖屏残留的位置带过来。
        scroll: 0,
      );
    } else if (savedOverview) {
      paintPortraitSavedOverview(
        canvas,
        providerName: savedProviderName,
        userName: savedUserName,
        collectionRows: savedOverviewRows,
        showArtists: savedShowArtists,
        canCreatePlaylist: canCreatePlaylist,
        scroll: savedScroll,
      );
    } else if (savedLane >= 3) {
      // 横屏同源：lane≥3 也是封面网格（Qt gallery 分支与方向无关）。
      // 方向只由这一页自己的网格滚动量推（`galleryScroll`，与竖屏同源）。
      final int direction = prefetch == null
          ? 0
          : prefetch.sample(
              identity: basicGalleryPrefetchIdentity(
                lane: savedLane,
                columns: portraitTileColumnsForWidth(canvas.gridWidth),
              ),
              scroll: galleryScroll,
            );
      paintPortraitGalleryPage(
        canvas,
        title: savedTitle.isNotEmpty
            ? savedTitle
            : (savedLane < state.laneColumns.length
                ? state.laneColumns[savedLane]
                : ''),
        chips: _savedGalleryChips(state),
        selectedLane: savedLane,
        tiles: savedGalleryTiles,
        loading: state.loading,
        notice: savedNotice,
        scroll: galleryScroll,
        scrollDirection: direction,
        onPrefetchImage: prefetch?.add,
      );
    } else if (savedLane == 2) {
      paintPortraitPlaylistsPage(
        canvas,
        rows: playlistRows,
        selectedIndex: state.selectedLane == 2 ? 0 : -1,
        loading: state.loading,
        notice: savedNotice,
        canCreate: true,
        scroll: savedScroll,
      );
    } else {
      paintPortraitLikesPage(
        canvas,
        rows: likedRows,
        selectedIndex: state.selectedLane == 1 ? 0 : -1,
        loading: state.loading,
        notice: savedNotice,
        scroll: savedScroll,
      );
    }
    sink.shifted(panel.left, panel.top, (_HudSink target) {
      target.commands.addAll(canvas.commands);
      target.hits.addAll(canvas.hits);
    });
  }

  /// 竖屏「歌曲操作 / 歌词操作」面板的按钮表（Qt `ResponsiveLyrics.cpp:246-272`）。
  ///
  /// 歌词页固定四条（local 平台才有第五条 `歌词来源`）；详情页取 `primaryActions`
  /// 去掉播放/喜欢、再加上 `secondaryActions`，末尾按能力补 `官方客户端 ↗` 与
  /// `查看评论`。空 route 的条目 Qt 也会照画（画布会跳过它的热区）。
  static List<(String label, String action)> _portraitSongOptionsActions(
    BasicViewState state, {
    required bool commentsAvailable,
    required bool mvAvailable,
  }) {
    if (state.phase == BasicPhase.lyrics) {
      return <(String, String)>[
        ('歌词提前 0.2s', 'player:lyrics-earlier'),
        ('歌词延后 0.2s', 'player:lyrics-later'),
        ('重置歌词偏移', 'player:lyrics-reset'),
        ('重新查找歌词', 'player:lyrics-retry'),
      ];
    }
    return <(String, String)>[
      ('＋ 加入歌单', 'music:add-to-playlist'),
      ('＋ 加入队列', 'music:enqueue'),
      ('▷ 下一首播放', 'music:play-next'),
      // Qt `secondaryActions[2] = {"↗ 歌手作品","music:artist:0"}`（NativeHudDetail.cpp:180）：
      // 只有拿得到艺人才给。本仓库没有 artists[] 数组，按 artist 串拆第一段走
      // `openArtistDirectory`（无 artist id 时它自己回退按名字筛本地曲库）。
      if (_firstArtistOf(state).isNotEmpty) ('↗ 歌手作品', 'music:artist:0'),
      if (commentsAvailable) ('查看评论', 'music:comments'),
      // Qt 把百科/专辑信息画在详情正文里（`NativeHudDetail.cpp:19-40` 的 `body()`）；
      // 本仓库正文只画一段，所以给两枚入口让它们还能被打开（两页数据来自插件）。
      ('专辑信息', 'music:album-info'),
      ('歌曲百科', 'music:wiki'),
      // 动作串由 `MvAction.open`（`lib/domain/mv/mv_controller.dart:662`）定义；
      // hud 层不 import domain，所以这里写字面量并在测试里与 MvAction 对表。
      if (mvAvailable) ('关联 MV', 'mv:open'),
    ];
  }

  /// 详情页曲目的首位艺人（Qt 用 `item["artists"][0]["name"]`；塞壬负载只有
  /// `artist` 串，按 ` / ` 拆）。
  static String _firstArtistOf(BasicViewState state) {
    final SirenSong? song = state.song;
    if (song == null) {
      return '';
    }
    final String artist = song.artist.trim();
    if (artist.isEmpty) {
      return '';
    }
    final int split = artist.indexOf(' / ');
    return split <= 0 ? artist : artist.substring(0, split);
  }

  /// 竖屏详情页 / 歌词页（Qt compact `ResponsiveHudPages.cpp` 的 `song()` / `lyrics()`）。
  static void _paintPortraitSongPage(
    PortraitCanvas canvas,
    BasicViewState state,
    SirenSong song,
    int total,
    int selected,
    BasicGlyphPorts ports, {
    bool commentsAvailable = false,
    double? lyricsScroll,
  }) {
    // 详情页曲目与播放曲目是**两个身份**（Qt compact `song()` 的
    // `selectedSongIsCurrent`，ResponsiveHudPages.cpp:165）：打开另一首的详情时，
    // 控制带必须服从详情页曲目，不能把在播那首的进度/播放态/传输键搬过来。
    final SirenSong? playingTrack = state.playingTrack;
    final bool current = playingTrack != null && playingTrack.id == song.id;
    // 歌词预览：本页曲目没在播，但面板挂的是这首的歌词；无进度，位置按 0 画。
    final bool previewing = !current && state.lyricsPreviewId == song.id;
    if (state.phase == BasicPhase.lyrics) {
      // 歌词页默认画**正在播放**的那首：标题/艺人/封面取 playingTrack。
      // 取 state.song（选中行）会让从底栏进来的歌词页挂错歌名——歌词属于播放曲目，
      // 标题却属于选中行，是同一类身份串台。
      // 预览态则相反：歌词是选中曲目的，标题也必须跟着选中曲目走。
      final SirenSong shown = previewing ? song : (playingTrack ?? song);
      paintPortraitLyricsPage(
        canvas,
        title: shown.title,
        artist: shown.artist,
        cover: shown.cover,
        playing: previewing ? false : state.playing,
        positionMs: previewing ? 0 : state.positionMs,
        durationMs: previewing ? shown.durationMs : state.durationMs,
        lines: <(int, String, String)>[
          for (final BasicLyricLine line in state.lyrics)
            (line.startMs.round(), line.text, line.translation),
        ],
        activeLine: state.lyricIndex,
        // 收藏真态：Qt 用 `selectedLiked`（`NativeHud.cpp:472`），这里走同一个
        // 字形端口，详情页/歌词页/沉浸条三处不会出现两套答案。
        liked: ports.songLiked?.call((playingTrack ?? song).id) ?? false,
        scroll: lyricsScroll,
        onLayout: (double resolved, double maximum) {
          // 回存绘制真值：拖动起手与夹取都读同一份，页面自己算的视口才算数。
          // 宿主不能再按 `行数 × 行高` 估算，否则短歌词被判成可滑、长歌词被判成
          // 拖不动（Qt 统一用 `end - contentBottom`，见 ResponsiveHudLayout.cpp:224）。
          _portraitLyricsScroll = resolved;
          _portraitLyricsMaxScroll = maximum;
        },
      );
      return;
    }
    paintPortraitSongPage(
      canvas,
      title: song.title,
      artist: song.artist,
      album: song.album,
      kind: 'song',
      stamp: total <= 0 ? '' : _portraitStamp(selected, total),
      cover: song.cover,
      current: current,
      // playing/buffering 传**播放器真值**，由画布按 current 决定显不显示：
      // 非当前曲目在画布内部会显示「尚未播放」并画空进度。
      playing: state.playing,
      buffering: state.buffering,
      // 收藏状态来自本机集合（`BasicController.isLiked`），不再写死 false：
      // 竖屏详情页的心是唯一能看见「已喜欢」的地方（Qt `NativeHud.cpp:472` 的
      // `selectedLiked` 同义）。
      favourite: ports.songLiked?.call(song.id) ?? false,
      positionMs: state.positionMs,
      // 非当前曲目拿不到 native 的时长（那是播放器在报的），回落曲库里的本曲目时长；
      // 曲库阶段该值可能还是 0，画布会显示 00:00，不编造数字。
      durationMs: current ? state.durationMs : song.durationMs,
      // 预览歌词属于 `state.lyricsPreviewId` 那首，不是本页曲目时不能借它的首行来
      // 做「歌词预览」文案（否则选中 B 会看到 A 的歌词首句）。
      lyricPreview: (current || state.lyricsPreviewId == song.id)
          ? _portraitLyricPreview(state)
          : '',
      // 歌词入口常开：点了才取文本，取不到时歌词页自己画「暂无歌词」。
      lyricsAvailable: true,
      // 评论入口同理：可用性由平台能力决定，页面只负责给入口。
      commentsAvailable: commentsAvailable,
      mode: state.queueMode,
    );
  }

  /// 竖屏队列页的行投影：标题/艺人/时长 + 封面 key，与横屏面板同一份 [state.queue]。
  static List<PortraitQueueRow> _portraitQueueRows(BasicViewState state) {
    return <PortraitQueueRow>[
      for (final SirenSong song in state.queue)
        (
          title: song.title,
          artist: song.artist,
          // Qt queue() 用 MusicData::time(track)：毫秒 → mm:ss，<= 0 显示「暂无」。
          stamp: queue_modal.queueModalTime(_queueModalTrack(song)),
          image: song.cover,
        ),
    ];
  }

  /// [SirenSong] → 横屏面板条目（时长取毫秒，供 `queueModalTime` 同口径取整）。
  static queue_modal.QueueModalTrack _queueModalTrack(SirenSong song) =>
      queue_modal.QueueModalTrack(
        title: song.title,
        artist: song.artist,
        duration: song.durationMs,
      );

  /// 横屏播放队列面板：外壳（遮罩 + 836 面板底 + 返回按钮）走共享 [ModalShell]，
  /// 内容走 `queue_modal.renderQueueModal`。
  ///
  /// Qt 对应 NativeHudModal.cpp:163-186 的 `modal == "player"` 分支：全舞台遮罩 +
  /// `{left,122,width,836}` 面板底，然后 `playerPanel()` 直接画卡片，**不走标题区**。
  static void _paintQueueModal(
    _HudSink sink,
    BasicGlyphPorts ports,
    BasicViewState state,
    double width,
    double height,
    bool dark,
    int queueOffset,
  ) {
    final int count = state.queue.length;
    final int offset = queueOffset.clamp(0, queue_modal.queueModalMaximumOffset(count));
    final SirenSong? playing = state.playingTrack;
    final _QueueModalGlyphs glyphs = _QueueModalGlyphs(ports);
    // 外壳（遮罩 + 面板底 + 返回按钮）走共享 ModalShell；面板矩形由它算
    // （Qt NativeHud::modalBounds 通用分支 = 顶 122 / 高 836 / 居中 1260）。
    // 内容用真实矩形重算卡片：queue_modal 内部再按 bounds.x+53 / width-106 收缩。
    final ModalShellResult result = ModalShell(
      sink: sink,
      text: ports,
      spec: ModalShellSpec(
        modalId: kModalShellPlayerModal,
        stageWidth: width,
        stageHeight: kModalShellStageHeight,
        dark: dark,
        content: (ModalShellBody body) {
          final ModalShellBounds bounds = body.bounds;
          final queue_modal.QueueModalDrawing drawing = queue_modal.renderQueueModal(
            queue_modal.QueueModalState(
              bounds: queue_modal.QueueModalRect(
                bounds.left,
                bounds.top,
                bounds.width,
                bounds.height,
              ),
              tracks: <queue_modal.QueueModalTrack>[
                for (final SirenSong song in state.queue) _queueModalTrack(song),
              ],
              // Qt 的 current 是空对象时才显示「暂无播放歌曲」（PlaybackQueueCard.cpp:51）。
              current: playing == null ? null : _queueModalTrack(playing),
              cover: playing?.cover ?? '',
              mode: state.queueMode,
              status: state.playerStatus,
              currentIndex: state.queueIndex,
              offset: offset,
              playing: state.playing,
              dark: dark,
            ),
            glyphs,
          );
          for (final List<Object?> command in drawing.commands) {
            body.sink.op(command);
          }
          // 卡片命中是六键 map（无 fixed）：解码成 HudHit 后并入外壳的命中表，
          // 保持与 Qt hits 相同的 append 顺序。
          for (final HudHit hit in decodeHudHits(drawing.hits).hits) {
            body.hits.hit(hit);
          }
        },
      ),
    ).build();
    sink.hits.addAll(result.hits);
  }

  /// 横屏评论面板（Qt `NativeHudComments.cpp` 的 `commentsPanel(x, usable)`，
  /// 唯一调用点 `Qt/src/NativeHudDetail.cpp:45-100`：x = width*0.56、
  /// usable = width - x - 59，走 save/alpha/.../restore 自己管透明度）。
  static void _paintCommentsPanel(
    _HudSink sink,
    BasicGlyphPorts ports,
    PortraitCommentsModel model,
    double width,
    double height,
    bool dark,
    double scroll,
  ) {
    final double x = width * 0.56;
    final double usable = width - x - 59;
    // 评论态先把详情卡整块底色铺掉再画评论面板，否则文字与底下 TRACK RECORD 互相透叠。
    // Qt 的卡片本就 return，我们是叠画，所以用不透明纸色。
    final List<Object?> paper = dark
        ? <Object?>[0.08, 0.095, 0.09, 1]
        : <Object?>[0.973, 0.969, 0.933, 1];
    sink.addDrawing(<List<Object?>>[
      <Object?>['fill', paper, x - 24, 200, usable + 48, height - 200],
    ], const <Map<String, Object?>>[]);
    final comments_modal.CommentPanelDrawing drawing = comments_modal.paintCommentsPanel(
      _commentPanelModel(model, x: x, width: usable, dark: dark),
      _CommentPanelGlyphs(ports),
      scroll: comments_modal.cmtClampPanelScroll(scroll, _commentsContentBottom),
    );
    _commentsContentBottom = drawing.contentBottom;
    sink.addDrawing(drawing.commands, drawing.hits);
  }

  /// 上一帧评论内容的总高（Qt 成员 `commentsContentBottom`，每帧由面板回存，
  /// 下一帧据此夹取滚动；不存会让越滚可滚范围越小、滚轮抽搐）。
  static double _commentsContentBottom = 0;

  /// 竖屏评论页上一次画出来的滚动上界（`PortraitCommentsLayout.maximumScroll`）。
  /// 竖屏页自己算视口，宿主要用同一个值夹取，否则会拖出空白或拖不动。
  static double _portraitCommentsMaxScroll = 0;

  /// 竖屏歌词页上一帧画出来的滚动量与上界。
  ///
  /// Qt 的歌词上界是 `max(0, m_lyricContentHeight - (viewBottom - viewTop) + 60)`
  /// （`Qt/src/ResponsiveLyrics.cpp:180`），只有页面自己知道 `m_lyricContentHeight`
  /// （滚动行高随当前行放大 26/30 而变）。宿主按行数 × 行高猜必然出错：
  /// 短歌词被判成可滑（拖出空白），长歌词被判成拖不动。所以两值一律由
  /// `paintPortraitLyricsPage` 的 `onLayout` 回存，拖动只认这一份。
  static double _portraitLyricsScroll = 0;
  static double _portraitLyricsMaxScroll = 0;

  /// 竖屏「我的音乐」三态（总览 / 喜欢列 / 歌单列）上一次画出来的滚动上界。
  ///
  /// Qt 口径统一是 `m_maximum = max(0, end - c.contentBottom)`
  /// （`Qt/src/ResponsiveHudLayout.cpp:224`）：`end` 是页面 painter 的返回值。
  /// 宿主原先按「行数 × 68 − stageHeight * 0.5」估算，两个项都与真实视口无关，
  /// 才会出现小屏（视口矮）滑不动、大屏（视口高）无限滑。现在一律用页面自报值。
  static double _portraitSavedMaxScroll = 0;

  /// 竖屏「音乐平台」页上一次画出来的滚动上界。
  ///
  /// 同一套 `m_maximum = max(0, end - c.contentBottom)` 口径
  /// （`Qt/src/ResponsiveHudLayout.cpp:224`）：平台页的 ACCOUNT 段按当前平台类型
  /// 在三种高度之间切换（本地 50+58 / 塞壬 段落 / 插件 50+58+两段文案），
  /// 宿主按「平台数 × 64 + 固定页头」估出来的上界与实际渲染必然不等。
  static double _portraitProviderMaxScroll = 0;

  /// 竖屏「歌曲百科」正文上一次画出来的滚动上界。
  ///
  /// `paintPortraitWikiPage` 的正文高度来自 `c.wrappedLines(...)` 的真实折行量，
  /// 宿主原先用 `_wikiContentHeight`（按 `body.length / 26` 估每行）另算一遍，
  /// 两个口径在窄屏与长词条上必然分叉。
  static double _portraitWikiMaxScroll = 0;

  /// 竖屏「歌手页」列表上一次画出来的滚动上界。
  ///
  /// `paintPortraitArtistPage` 的 listTop 由封面卡 + 两个 tab 的真实排布决定，
  /// 宿主按「行数 × 68 − stageHeight * 0.5」估算的视口高度与实际不一致。
  static double _portraitArtistMaxScroll = 0;

  /// 竖屏「专辑信息」页同专辑曲目列表上一次画出来的滚动上界。
  ///
  /// 视口高由封面卡（120）+ 专辑名/艺人/元信息 + 简介（最多 4 行）之后剩下的
  /// 部分决定，宿主不能用固定的 420 当一屏。
  static double _portraitAlbumInfoMaxScroll = 0;

  /// 竖屏「发现页」上一次画出来的滚动上界。
  ///
  /// 宿主的 `_discoverContentHeight` 只算了「页头 130 + 190 + 瓦片总高 + 40」，
  /// 分类 chip 行、状态行与「加载更多」按钮都靠常数兜；页面自己算的 `end` 才是真值。
  static double _portraitDiscoverMaxScroll = 0;

  /// 竖屏分类检索结果列表上一次画出来的滚动上界。
  ///
  /// 宿主原先按 `searchTotal * 68 + 200 − stageHeight * 0.5` 估算：200 是「页头 +
  /// 题头」的常数，0.5 屏是估算视口，两项都与实际排版无关。
  static double _portraitResultMaxScroll = 0;

  /// 竖屏 MV 页「视频版本」列表上一次画出来的滚动上界（**条目单位**）。
  ///
  /// 可视行数取决于播放条与底部操作条之间剩下的高度，只有页面自己知道；
  /// 滚动窗口本身是条目号，所以拖动时不需要除以 unit。
  static double _portraitMvMaxScroll = 0;

  /// 竖屏「加入歌单」选择器上一次画出来的滚动上界（网格单位）。
  ///
  /// 视口 = 内容底减掉「＋ 创建歌单」那条操作带，与歌单数量无关；页面自己算的
  /// `maximum` 才是真值。
  static double _portraitPickerMaxScroll = 0;

  /// 竖屏播放队列页上一次画出来的滚动上界。
  ///
  /// Qt 口径是 `m_maximum = max(0, end - c.contentBottom)`（`ResponsiveHudLayout.cpp`
  /// 的收尾夹取）。`paintPortraitQueuePage` 的返回值就是 `end`（内容总高），所以
  /// 宿主必须用「同一帧的 end」减去内容底才算上界；自己拿行数 × 行高估算会把
  /// 长队列的上界算短，最后几首永远拖不出来。
  static double _portraitQueueMaxScroll = 0;

  /// 竖屏播放队列页上一次实际用上的滚动量（`paintPortraitQueuePage` 的
  /// `resolvedScroll`：宿主没给真值时它就是「当前行置顶」的推算值）。
  /// 拖动起手必须从这个值接续，否则按住的第一帧会跳回 0。
  static double _portraitQueueScroll = 0;

  /// 领域层的竖屏视图模型 → 横屏面板模型（字段一一同名，只是面板多了
  /// x/width/dark 三个宿主上下文）。
  static comments_modal.CommentPanelModel _commentPanelModel(
    PortraitCommentsModel model, {
    required double x,
    required double width,
    required bool dark,
  }) {
    return comments_modal.CommentPanelModel(
      x: x,
      width: width,
      dark: dark,
      status: model.status,
      message: model.message,
      sort: model.sort,
      totalLabel: model.totalLabel,
      hasMore: model.hasMore,
      loadingMore: model.loadingMore,
      sourceName: model.sourceName,
      sourceLabel: model.sourceLabel,
      providerId: model.providerId,
      items: <comments_modal.CommentPanelItem>[
        for (final PortraitCommentRow row in model.items)
          comments_modal.CommentPanelItem(
            id: row.id,
            nickname: row.nickname,
            content: row.content,
            avatarKey: row.avatarKey,
            timeLabel: row.timeLabel,
            likedLabel: row.likedLabel,
            replyCount: row.replyCount,
            expanded: row.expanded,
            inlineReplies: <comments_modal.CommentPanelReply>[
              for (final PortraitCommentReply reply in row.inlineReplies)
                _commentPanelReply(reply),
            ],
            replies: <comments_modal.CommentPanelReply>[
              for (final PortraitCommentReply reply in row.replies) _commentPanelReply(reply),
            ],
            repliesExpanded: row.repliesExpanded,
            repliesHasMore: row.repliesHasMore,
            repliesLoading: row.repliesLoading,
            repliesError: row.repliesError,
          ),
      ],
    );
  }

  static comments_modal.CommentPanelReply _commentPanelReply(PortraitCommentReply reply) =>
      comments_modal.CommentPanelReply(
        id: reply.id,
        nickname: reply.nickname,
        content: reply.content,
        replyTo: reply.replyTo,
      );

  /// 横屏 MV 弹层（Qt 移动端从不进 MV，几何按桌面 `MvWindow.qml` 的等价实现）。
  static void _paintMvModal(
    _HudSink sink,
    BasicGlyphPorts ports,
    MvPanelModel model,
    double width,
    double positionMs,
    bool dark,
  ) {
    final ModalShellResult result = mv_modal.MvModal(
      width: width,
      dark: dark,
      model: model,
      position: positionMs,
      pictureOffsetMs: positionMs.round(),
    ).build(sink, ports);
    sink.hits.addAll(result.hits);
  }

  /// 横屏检索弹层：面板外壳 + 检索条 + 分类/分组 tab + 结果行 + 页脚。
  ///
  /// 行来自 [BasicViewState.searchRows]（竖屏检索页同一份投影），因此横屏不再依赖
  /// `basicLibraryItems` 的 lane 投影——远端检索时 lane 里没有命中行，这就是之前
  /// 横屏检索列表恒空的原因。
  static void _paintSearchModal(
    _HudSink sink,
    BasicGlyphPorts ports,
    BasicViewState state,
    double width,
    bool dark,
    double scroll,
    bool localMusicEnabled,
  ) {
    final List<search_panel.SearchPanelRow> rows = _searchPanelRows(state);
    final ModalShellResult result = search_panel.SearchPanel(
      width: width,
      dark: dark,
      query: state.query,
      searchKind: state.searchKind,
      groupBy: state.searchGroup,
      status: state.searchStatus,
      total: state.searchTotal,
      rows: rows,
      localMusic: localMusicEnabled,
      // Qt `NativeHudSearch.cpp:85-88`：只有结果里含曲目才画分组 tab。
      hasSongs: state.searchRows.any((Map<String, Object?> item) =>
          (item['kind'] ?? '').toString() == 'song'),
      scroll: scroll,
    ).build(sink, ports);
    sink.hits.addAll(result.hits);
  }

  /// 横屏登录弹层（Qt `NativeHud::loginPanel`，`NativeHudLibrary.cpp:271-330`）。
  static void _paintLoginModal(
    _HudSink sink,
    BasicGlyphPorts ports,
    LoginState state,
    List<ProviderLoginMethod> methods,
    String providerName,
    String scanHint,
    String deviceNotice,
    String cooldownLabel,
    double width,
    bool dark,
  ) {
    final login_modal.LoginModalFrame frame = login_modal.LoginModal(
      textPort: ports,
      stageWidth: width,
      state: state,
      text: <String, String>{
        if (scanHint.isNotEmpty) 'scanHint': scanHint,
        if (deviceNotice.isNotEmpty) 'deviceNotice': deviceNotice,
      },
      methods: methods,
      cooldownLabel: cooldownLabel,
      title: login_modal.loginModalTitle(providerName),
      subtitle: login_modal.loginModalSubtitle(scanHint),
      dark: dark,
    ).build();
    sink.commands.addAll(frame.commands);
    sink.hits.addAll(frame.hits);
  }

  /// 横屏平台弹层（Qt `NativeHud::platformPanel`，`NativeHudModal.cpp:400-419`）。
  static void _paintProviderModal(
    _HudSink sink,
    BasicGlyphPorts ports,
    List<ProviderDescriptor> providers,
    String providerId,
    Map<String, ProviderAccount?> accounts,
    double width,
    bool dark,
    bool localMusicEnabled,
  ) {
    final provider_modal.ProviderModalFrame frame = provider_modal.ProviderModal(
      textPort: ports,
      stageWidth: width,
      dark: dark,
      opacity: 1,
      offset: 0,
      currentProvider: providerId,
      credentials: <String>{
        for (final MapEntry<String, ProviderAccount?> entry in accounts.entries)
          if (entry.value?.loggedIn ?? false) entry.key,
      },
      localMusicEnabled: localMusicEnabled,
      entries: providers.isEmpty
          ? null
          : <provider_modal.ProviderModalEntry>[
              for (final ProviderDescriptor descriptor in providers)
                if (localMusicEnabled || descriptor.id != 'local')
                  provider_modal.ProviderModalEntry(
                    id: descriptor.id,
                    name: descriptor.name,
                    label: descriptor.label,
                    detail: descriptor.detail,
                  ),
            ],
    ).build();
    sink.commands.addAll(frame.commands);
    sink.hits.addAll(frame.hits);
  }

  /// 竖屏序号（Qt 的 `pad()`：两位，超过 99 自然变三位）。
  static String _portraitStamp(int index, int total) {
    final String left = (index + 1).toString().padLeft(2, '0');
    final String right = total.toString().padLeft(2, '0');
    return '$left / $right';
  }

  static String _portraitLyricPreview(BasicViewState state) {
    final int index = state.lyricIndex;
    if (index >= 0 && index < state.lyrics.length) {
      return state.lyrics[index].text;
    }
    return state.lyrics.isEmpty ? '' : state.lyrics.first.text;
  }

  /// 封面网格页顶部的切换 chip（Qt `library()` gallery 分支的
  /// `for (index = 2; index < columns.size(); ++index) c.chip(..., "music:collection:" + index, ...)`
  /// —— 只列 lane≥2 的列，lane 0/1 不在网格页里切换）。
  static List<(String label, String action, int lane)> _savedGalleryChips(
    BasicViewState state,
  ) => <(String label, String action, int lane)>[
    for (int lane = 2; lane < state.laneColumns.length; lane += 1)
      // 字面量与本文件之外的 `basicCollectionActionPrefix`（basic_app.dart:229）同源；
      // HUD 不 import 应用层，避免反向依赖。
      (state.laneColumns[lane], 'music:collection:$lane', lane),
  ];

  /// 目录内页副标：真实曲目数 + 类型（Qt `collection()` 的 eyebrow 行语义）。
  static String _portraitCollectionSubtitle(BasicDirectory directory, int visible) {
    final int count = visible > 0 ? visible : directory.trackCount;
    final String kind = switch (directory.kind) {
      'playlist' => '歌单',
      'album' => '专辑',
      'artist' => '歌手',
      'collection' => '收藏',
      _ => '',
    };
    if (count <= 0) {
      return kind;
    }
    return kind.isEmpty ? '共 $count 首' : '共 $count 首 · $kind';
  }

  /// 选中行（空列时 0）：与横屏 `_paintLibrary` 同一份列表真值。
  static int _selectedRow(BasicViewState state, List<BasicListItem> items) {
    if (items.isEmpty) {
      return 0;
    }
    return basicSelectedItemIndex(state, items).clamp(0, items.length - 1).toInt();
  }

  static void _paintLibrary(
    _HudSink sink,
    BasicGlyphPorts ports,
    BasicViewState state,
    double width, {
    required bool portrait,
    double? listPosition,
    bool trackListMode = true,
    String providerId = sirenProvider,
    String providerName = basicLibraryName,
    bool isSirenProvider = true,
    String accountUid = '',
    bool localPlatform = false,
  }) {
    final bool sirenPlatform = basicIsSirenPlatform(isSirenProvider, providerName);
    // 横屏与竖屏共用同一份列表真值：[BasicViewState.currentLaneItems]。索引未就绪
    // 时它恒空，于是这一帧画「正在更新…」空态而不是上一代次的行。
    final List<BasicListItem> items = state.currentLaneItems;
    final int rawSelected = !state.laneIndexReady
        ? 0
        : (state.selectedLaneIndex >= 0
            ? state.selectedLaneIndex
            : basicSelectedItemIndex(state, items));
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
        libraryName: basicLibraryTitle(state, providerName: providerName),
        libraryIndex: selected,
        libraryTotal: basicLibraryTotal(state, items),
        // 真实列：Qt `selectedLane` / `sourceOrder().indexOf(selectedLane)` /
        // columns.size()（Qt/src/NativeHud.cpp:479-490 的 COLLECTION xx / 05）。
        selectedLane: state.selectedLane.clamp(0, state.laneColumns.length - 1).toInt(),
        // 列数是**平台真值**（`state.laneColumns` 由 descriptor 决定），不写死塞壬五列。
        laneCount: state.laneColumns.length,
        sourceOrderIndex: basicSourceOrderIndex(state.selectedLane),
        provider: providerId,
        isLocal: localPlatform,
        isSiren: sirenPlatform,
        directory: state.directory != null,
        directoryKind: state.directory?.kind,
        uid: accountUid,
        restoringAccount: false,
        sourceLoading: state.loading,
        // 列表形式真值由 surface 持有（Tab Mode 切换），这里只投影当前值：
        // 绘制分支（列表 / 单条面板）与 Tab 文案的粗细都读它，不再写死 true。
        trackListMode: trackListMode,
        current: ArchiveItem(
          id: currentId,
          title: currentTitle.isEmpty ? sirenUnknownTitle : currentTitle,
          artist: currentArtist,
          // 真实条目类型：专辑列（lane 4）的行是 album，不当 song 冒充。
          kind: items.isEmpty ? 'song' : items[selected].kind,
        ),
        libraryItemsEmpty: items.isEmpty,
        libraryItemsLength: items.length,
        selectedPhysicalRow: selected,
        sourceMessage: state.status,
      ),
      drawTrackList: (double _, HudArchiveState _) {},
      drawEmpty: (double _, HudArchiveState _) {},
      // Qt NativeHudController.cpp:945-948 supportsTrackList()：只有当前条目是
      // 曲目（kind == "song"）时才给 Tab Mode 按钮。原来这里恒 false，按钮因此
      // 永远不出现。
      supportsTrackList: (HudArchiveState s) => s.current?.kind == 'song',
    );

    if (items.isEmpty) {
      hudText(
        sink,
        state.error.isNotEmpty
            ? state.error
            // 空列文案按列区分（账号列不假装已加载、检索列提示输入关键词）。
            : (state.status.isEmpty
                ? basicLaneEmptyNotice(
                    state.selectedLane,
                    // 「喜欢/歌单」列的空态必须同时看端口可用性与未解析条数：
                    // 端口没接上 ≠ 收藏是空的（basic_models.dart:531-538）。
                    localCollectionsAvailable: state.localCollectionsAvailable,
                    unresolvedLikedIds: state.localUnresolvedLikedIds,
                    remote: state.searchRemote,
                  )
                : state.status),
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
    // Tab Mode 关掉列表形式、且当前条目是曲目时，右栏整块交给 archive() 的
    // 单条面板（标题 / ID / 「查看歌曲详情 →」），曲目列不再叠画——这就是
    // 「真实形式切换」。专辑/歌单等非曲目条目在 Qt 里本来就只走单条面板，
    // 曲目列照旧绘制，不因这个开关消失（否则专辑列会整块变空）。
    final bool singleItemForm = !trackListMode && items[selected].kind == 'song';
    void drawList(_HudSink target) {
      ruler.HudTrackRuler(target, ports, dark: state.dark, glyphBounds: ports).archiveTrackList(
        x: basicNavigationLeft(width),
        width: width,
        values: values,
        selected: selected,
        selectedTitle: currentTitle,
        /// 滚动窗口是连续量（条目单位）：静止时由 state.listPosition 决定
        /// （= 选中行），拖动时由手指位移临时覆盖。position 与 selected 分开传，
        /// 高亮永远跟选中走，不跟窗口走。外部状态没给窗口时跟随选中（旧行为）。
        position: listPosition ?? state.listPosition ?? selected.toDouble(),
      );
    }

    if (portrait) {
      if (!singleItemForm) sink.shifted(0, basicPortraitListShift, drawList);
    } else {
      if (!singleItemForm) drawList(sink);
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

  /// 测试入口：右栏高亮行的身份 id（与绘制/封面共用同一个函数）。
  @visibleForTesting
  static String currentIdForTest(BasicViewState state, BasicListItem item) =>
      _currentId(state, item);

  static String _currentId(BasicViewState state, BasicListItem item) {
    if (item.kind == 'album' && item.index < state.albums.length) {
      return state.albums[item.index].id;
    }
    // 歌单行的身份来自行自己（BasicListItem.id），不能拿 state.songs[item.index] 顶——
    // 「我的歌单」列里没有曲目，按下标回落到曲库会给出另一首歌的 id（132R D2）。
    if (item.kind == 'playlist') {
      return item.id;
    }
    if (item.kind == 'song' && item.index < state.songs.length) {
      return state.songs[item.index].id;
    }
    return '';
  }

  static detail.SongDetailState _detailState(
    BasicViewState state, {
    String providerId = sirenProvider,
    String providerName = basicLibraryName,
    bool isSiren = true,
    /// 「查看评论」是否可用（Qt `music.commentsAvailable()`）。
    bool commentsAvailable = false,
    /// 当前曲目是否已在本机喜欢集合里（Qt `likedIDs` / `lists[1]`）。
    bool songLiked = false,
    /// 当前平台是否允许改喜欢态（Qt `music.canMutate("/like")`）。
    bool canMutateLike = false,
  }) {
    final SirenSong? song = state.song;
    // 平台 id 可能没被宿主传下来（默认空串）：身份串必须是 `<provider>:<id>`，
    // 空 provider 会让 `item.identity`（`:s1`）与播放身份（`siren:s1`）不等，
    // 歌词页于是被判成「不是同一首歌」而不走歌词面板。
    final String identityProvider = providerId.isEmpty ? sirenProvider : providerId;
    return detail.SongDetailState(
      provider: identityProvider,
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
              wiki: state.songWiki,
              durationMs: song.durationMs,
              provider: identityProvider,
            ),
      dark: state.dark,
      lyricsMode: state.phase == BasicPhase.lyrics,
      isSiren: isSiren,
      // 横屏详情页的主按钮行：少了这两项，「加入我喜欢的音乐」没有按钮。
      canMutateLike: canMutateLike,
      likedInIds: songLiked,
      likedInList: songLiked,
      commentsAvailable: commentsAvailable,
      providerName: providerName,
      uid: '',
      detailLoading: state.songWikiLoading,
      player: detail.SongDetailPlayerState(
        currentIdentity: song == null ? null : '$identityProvider:${song.id}',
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

  static lyrics.LyricsPanelModel _lyricsModel(
    BasicViewState state,
    double x,
    double usable, {
    String providerId = sirenProvider,
  }) {
    final SirenSong? song = state.song;
    final BasicLyricsDocument document = BasicLyricsDocument(
      lines: state.lyrics,
      offsetMs: state.lyricsOffsetMs,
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
      // 偏移随模型带入：横屏「歌词偏移」浮层要用同一份快照判定
      // 「重置 / 全局应用」是按钮还是灰字（Qt `NativeHudModal.cpp:106-117`）。
      offsetMs: state.lyricsOffsetMs,
      globalOffsetMs: state.lyricsGlobalOffsetMs,
      status: state.lyricStatus,
      message: state.lyricMessage,
      seekable: state.durationMs > 0,
      provider: providerId,
      isLocal: false,
      dark: state.dark,
    );
  }

  static player.PlayerBarState _playerState(
    BasicViewState state, {
    bool musicVideo = false,
    double volume = 1.0,
    bool applicationVolume = false,
  }) {
    // 播放条只报**真正在播**的曲目（state.playingTrack），不拿选中曲目冒充：
    // 选中可以没有播放，播放条不该显示一首没在播的歌。
    final SirenSong? song = state.playingTrack;
    return player.PlayerBarState(
      title: song?.title ?? '',
      artist: song?.artist ?? '',
      album: song?.album ?? '',
      // 封面必须带上：竖屏 shell 的播放条左槽、横屏的 PlayerBar 封面都读这个字段；
      // 少传一次，整条播放条的封面就永远是空槽（Qt `PlayerBar.cpp` 的 cover 同理）。
      cover: song?.cover ?? '',

      status: state.playbackError.isNotEmpty ? state.playbackError : state.playerStatus,
      positionMs: state.positionMs,
      durationMs: state.durationMs,
      playing: state.playing,
      loading: state.buffering || state.loading,
      failed: state.playbackError.isNotEmpty,
      hasTrack: song != null,
      seekable: state.durationMs > 0,
      applicationVolume: applicationVolume,
      volume: volume,
      // 横屏播放条的 MV 按钮（Qt `PlayerBar.cpp:277-282`）：Qt 用
      // `PlatformFeatures::MusicVideo`（Android 恒假，所以主线在手机上从不画这个键），
      // 本仓库的 MV 已经原生可播（`video_player`），所以改按平台 descriptor 的
      // `capabilities.mv` 决定，与竖屏「更多 → 关联 MV」用同一个判据。
      musicVideo: musicVideo,
    );
  }
}

/// 3D 场景在 stage 坐标里的占位矩形（绘制与命中共用同一套 stage 约定）：
///  - 横屏：整窗（0,0,width,height）。Qt 的 Engine::resize 把场景按
///    `width / (height / 1080)`、1080 高舞台算投影（Qt/src/Engine.cpp:841-849），
///    也就是原 Qt 的 1728x1080 整幅；只给左栏会让 QQuickView 变成比 1 比 1 左右的
///    竖长视口，归档被压扁、详情抽出的唱片被裁。右栏文字可读性由 HudChrome 的
///    archiveMask 负责（本文件 :75 `suppressMask: false`），不是靠缩小矩形；
///    984 只是 HUD 内容带的高度（Qt/src/NativeHud.cpp:324-325 `clip(0, 0, width,
///    984)`），不是场景视口——把它当场景矩形会把 1080 高的舞台压成 984/1080 的
///    比例，再靠改 fov/eye 去"修"，那是掩盖视口错，不是修；

///  - 竖屏：上半屏（`height / 2`）。列表从同一条分割线开始
///    （[portraitListTop] = `h * .5`），3D 与列表各占一半。
///
/// 只有尺寸退化（<320）时不挂载；是否选中曲目、是否已联网都不参与判断。
Rect? basicSceneStageRect({
  required bool portrait,
  required double width,
  required double height,
}) {
  final Rect rect = portrait
      ? Rect.fromLTWH(0, 0, width, height * .5)
      : Rect.fromLTWH(0, 0, width, height);
  if (rect.width < 320 || rect.height < 320) {
    return null;
  }
  return rect;
}

/// 曲目列在 stage 坐标里的手势区域（拖动/点选只在这块参与手势竞技场）。
///
/// 常量取自 ruler 自己的裁剪窗口（`ruler.trackRulerTitleY` / `ruler.trackRulerWindowTop`
/// / `ruler.trackRulerWindowHeight`），绘制与手势共用一处，手势层不再自己拍一套坐标。
/// 竖屏窗口上沿就是带顶 [basicPortraitListOffset]（拿不到可视高度时的兜底）——与
/// [basicPortraitListShift] 同一个
/// 换算，绘制平移多少、命中就从哪里开始。
Rect basicLibraryListStageRect({
  required bool portrait,
  required double width,
  double? height,
  double stageScale = 0,
  double safeBottomLogical = 0,
}) {
  // 竖屏 compact 版：列表区就是 1:1 分割线以下的整个下半屏（到播放条上沿），
  // 不再只算四行；绘制、拖动/点选与 ownership 共用这一份高度。
  if (portrait && height != null) {
    final double unit = portraitUnit(width, stageScale: stageScale);
    final double gridHeight = portraitGridHeight(height, unit);
    final double top = portraitListTop(gridHeight);
    final double bottom = math.max(
        top,
        gridHeight -
            portraitFooterHeightOf(portraitGestureInsetOf(
              unit: unit,
              stageScale: stageScale,
              safeBottomLogical: safeBottomLogical,
            )));
    return Rect.fromLTWH(
      0,
      top * unit,
      portraitGridWidth(width, stageScale: stageScale) * unit,
      (bottom - top) * unit,
    );
  }
  final double rawLeft = basicNavigationLeft(width) - 4;
  final double left = rawLeft < 0 ? 0 : rawLeft;
  final double right = width < left ? left : width;
  return Rect.fromLTWH(
    left,
    portrait ? basicPortraitListOffset : ruler.trackRulerWindowTop,
    right - left,
    ruler.trackRulerWindowHeight,
  );
}

/// HUD 自己的触摸区域（stage 坐标，闭区间）：每个命中形状（含 android 的触控
/// 余量，口径与 [HitLayer.effectiveRect] 同一处）＋曲目列矩形。
///
/// 这是「谁消费这条指针」的唯一真值：HUD 手势层用它决定 hitTest，原生 raw
/// pointer 适配层也必须用它在 **down 时**决定 ownership（命中这里＝HUD 消费整条
/// 指针序列，不转发给 Qt；否则＝场景消费，转发 Qt 并捕获到终止事件）。
///
/// 与 [BasicHudSurface] 共用同一个 [frame]：绘制、点选、ownership 三者不会各自
/// 推导出不同的命中地图。坐标空间只有一种——舞台坐标（横屏 0..width / 0..984，
/// 竖屏 0..1080 见 [basicSceneStageRect]），不做第二次换算。
List<Rect> basicHudRegionRects(
  BasicHudFrame frame, {
  required StageGeometry geometry,
  required bool android,
  required bool portrait,
  required double width,
  double? height,
  double stageScale = 0,
  double safeBottomLogical = 0,
  Rect? directTouchStageRect,
}) {
  return <Rect>[
    ...basicHudHitStageRects(frame, geometry: geometry, android: android),
    basicLibraryListStageRect(
      portrait: portrait,
      width: width,
      height: height,
      stageScale: stageScale,
      safeBottomLogical: safeBottomLogical,
    ),
    // 资料库列表页：左侧 3D 直触区也归 HUD（整串指针由 HUD 消费，3D 层不再
    // 二次解释这条手势）。非列表阶段/尺寸退化时传 null，行为与扩展前一致。
    ?directTouchStageRect,
  ];
}

/// HUD 自己画出来的命中形状在舞台坐标里的矩形（含 android 触控余量）。
/// 与 [basicHudRegionRects] 共用同一份口径；扩展的手势域要扣掉这些控件。
List<Rect> basicHudHitStageRects(
  BasicHudFrame frame, {
  required StageGeometry geometry,
  required bool android,
}) {
  final HitLayer layer = HitLayer(geometry: geometry, android: android);
  return <Rect>[for (final HudHit hit in frame.hits) layer.effectiveRect(hit)];
}

/// 同上，但自己起一帧：给不持有 [frame] 的调用方（原生适配层的 ownership
/// 判定、测试）用。命中地图仍然只有一份来源（[BasicHudFrame.build]）。
List<Rect> basicHudOwnedStageRects({
  required BasicViewState state,
  required BasicGlyphPorts ports,
  required StageGeometry geometry,
  required double width,
  required double height,
  required bool portrait,
  bool android = false,
  double? listPosition,
  Rect? directTouchStageRect,
  bool trackListMode = true,
}) {
  final BasicHudFrame frame = BasicHudFrame.build(
    state: state,
    ports: ports,
    width: width,
    height: height,
    portrait: portrait,
    listPosition: listPosition,
    trackListMode: trackListMode,
  );
  return basicHudRegionRects(
    frame,
    geometry: geometry,
    android: android,
    portrait: portrait,
    width: width,
    directTouchStageRect: directTouchStageRect,
  );
}

/// 这条 stage 坐标的指针是否归 HUD 消费（闭区间，与 [HitLayer.containsClosed]
/// 同一约定：右/下边界也算命中）。
bool basicHudOwnsStagePoint(
  Offset stagePoint, {
  required List<Rect> regions,
}) {
  for (final Rect rect in regions) {
    if (stagePoint.dx >= rect.left &&
        stagePoint.dx <= rect.right &&
        stagePoint.dy >= rect.top &&
        stagePoint.dy <= rect.bottom) {
      return true;
    }
  }
  return false;
}

/// HUD 手势层：只在 [regions] 给的矩形内参与命中，矩形外返回 false。
///
/// 这是「不抢 Qt 触摸」的关键：Stack 命中链在返回 true 的子节点处停下，
/// 只有 HUD 自己画出的命中形状（含 16 单位触控余量）与曲目列矩形参与手势。
class _HudGestureRegion extends SingleChildRenderObjectWidget {
  const _HudGestureRegion({required this.regions, required Widget super.child});

  final List<Rect> regions;

  @override
  _RenderHudGestureRegion createRenderObject(BuildContext context) =>
      _RenderHudGestureRegion(regions);

  @override
  void updateRenderObject(BuildContext context, _RenderHudGestureRegion renderObject) {
    renderObject.regions = regions;
  }
}

class _RenderHudGestureRegion extends RenderProxyBox {
  _RenderHudGestureRegion(this.regions);

  List<Rect> regions;
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    for (final Rect rect in regions) {
      // 闭区间：与 HitLayer.containsClosed 同一约定（右/下边界也算命中）。
      if (position.dx >= rect.left &&
          position.dx <= rect.right &&
          position.dy >= rect.top &&
          position.dy <= rect.bottom) {
        return super.hitTest(result, position: position);
      }
    }
    return false;
  }
}

/// 只允许从曲目列开始的竖直拖动（其它位置不参与竞技场，也就不会跟 Qt 抢手势）。
class _LibraryDragRecognizer extends VerticalDragGestureRecognizer {
  _LibraryDragRecognizer({super.debugOwner}) : allows = null;

  bool Function(Offset local)? allows;

  /// 抬手事件的毫秒时间戳。DragEndDetails 不带时间，而 Qt 的 releaseVelocity 要用
  /// 它判断「抬手前是否已经停手 >80ms」（停手再抬手不该起惯性）。
  Duration? releaseStamp;

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent) {
      releaseStamp = event.timeStamp;
    }
    super.handleEvent(event);
  }

  @override
  bool isPointerAllowed(PointerEvent event) {
    final bool Function(Offset local)? check = allows;
    if (check != null && !check(event.localPosition)) {
      return false;
    }
    return super.isPointerAllowed(event);
  }
}

/// 命中/绘制共用外壳：CustomPaint 只重放本帧命令，手势层只解析命中。
class BasicHudSurface extends StatefulWidget {
  const BasicHudSurface({
    super.key,
    required this.state,
    required this.ports,
    required this.onAction,
    this.onFieldTap,
    this.onFields,
    this.onLibraryScroll,
    this.onLibraryScrollUpdate,
    this.onQueueOffsetChanged,
    this.onQueueScrollChanged,
    this.onCommentsScrollChanged,
    this.albumInfoScroll = 0,
    this.onAlbumInfoScrollChanged,
    this.wikiScroll = 0,
    this.onWikiScrollChanged,
    this.artistScroll = 0,
    this.onArtistScrollChanged,
    this.discoverScroll = 0,
    this.onDiscoverScrollChanged,
    this.resultScroll = 0,
    this.providerScroll = 0,
    this.pickerScroll = 0,
    this.onResultScrollChanged,
    this.onProviderScrollChanged,
    this.onMvScrollChanged,
    this.onPickerScrollChanged,
    this.onSavedScrollChanged,
    this.lyricsScroll,
    this.onLyricsScrollChanged,
    this.geometry,
    this.stage,
    this.sceneKey,
    this.archiveMaskStrength = 0, // = HudChrome.defaultArchiveMaskStrength
    this.trackListMode = true,
    this.onTrackListModeChanged,
    this.sceneSettings,
    this.onSceneCreated,
    this.modal = '',
    this.queueOffset = 0,
    this.queueScroll,
    this.queueModesExpanded = false,
    this.plugins,
    this.pluginDetail,
    this.pluginDetailEnabled = true,
    this.pluginDetailUserInstalled = true,
    this.pluginDetailCanRollback = false,
    this.pluginMessage = '',
    this.songOptionsExpanded = false,
    this.commentsAvailable = false,
    this.mvAvailable = false,
    this.songOptionsDetail = '',
    this.songOptionsDetailBody = '',
    this.providers = const <ProviderDescriptor>[],
    this.providerId = '',
    this.providerName = '',
    this.isSirenProvider = true,
    this.accountUid = '',
    this.localPlatform = false,
    this.providerAccounts = const <String, ProviderAccount?>{},
    this.providerUserName = '',
    this.localMusicEnabled = true,
    this.comments,
    this.commentsScroll = 0,
    this.loginState,
    this.loginMethods = const <ProviderLoginMethod>[],
    this.loginProviderName = '',
    this.loginScanHint = '',
    this.loginDeviceNotice = '',
    this.loginCooldownLabel = '',
    this.loginSmsRetrySeconds = 0,
    this.savedLane = 0,
    this.aux,
    this.savedOverview = true,
    this.likedRows = const <PortraitLikesRow>[],
    this.playlistRows = const <PortraitPlaylistRow>[],
    this.pickerPlaylists = const <(String, String, int)>[],
    this.pickerNotice = '',
    this.canCreatePlaylist = false,
    this.savedProviderName = '',
    this.savedUserName = '',
    this.savedOverviewRows = const <PortraitSavedOverviewRow>[],
    this.savedShowArtists = false,
    this.savedScroll = 0,
    this.savedTitle = '',
    this.savedGalleryTiles = const <PortraitGalleryTile>[],
    this.galleryScroll = 0,
    this.onGalleryScrollChanged,
    this.discover,
    this.savedNotice = '',
    this.mv,
    this.mvPositionMs = 0,
    this.mvScroll = 0,
    this.lyricsOffsetOpen = false,
    this.safeBottomLogical = 0,
  });

  /// 横屏「歌词偏移」浮层是否打开（Qt `modal == "lyrics-offset"`）。
  /// 竖屏不消费：竖屏把提前/延后/重置放进「歌曲操作」面板。
  final bool lyricsOffsetOpen;

  /// 竖屏窗口底部安全区（逻辑像素）。画布用它把「设计稿 34 网格手势区」换成
  /// 真实内缩，避免播放条/底栏被顶高一个导航栏。
  final double safeBottomLogical;

  final BasicViewState state;
  /// 当前平台显示名与「是否内置塞壬」：竖屏/横屏页头、详情页 provider 字段都读它。
  final String providerName;
  final bool isSirenProvider;

  /// 当前登录用户 id（空 = 未登录）。
  final String accountUid;

  /// 当前平台是否本地曲库。
  final bool localPlatform;
  final BasicGlyphPorts ports;
  final ValueChanged<String> onAction;

  /// 点中 HUD 画出来的输入框时回调字段名（`field(name, rect)` 的 name）。
  final ValueChanged<String>? onFieldTap;

  /// 每帧把输入框矩形（舞台单位）交给宿主：登录页的手机号/验证码框要按
  /// 画出来的位置摆输入层，否则输入层按横屏 QML 常量摆，竖屏里根本看不见。
  final ValueChanged<Map<String, Rect>>? onFields;

  /// 列表拖动结束的落点（条目单位，可含小数）；由 basic_app 接到
  /// BasicController.commitLibraryScroll。null = 只支持点选，不支持拖动。
  final ValueChanged<double>? onLibraryScroll;

  /// 拖动中的连续窗口位置（条目单位，可含小数）。Q3 双向跟随契约：
  /// 抬手前必须多次回调（每次指针 move 一次），供宿主把列表窗口实时投影到
  /// 3D 层（BasicApp -> controller.listPosition -> Qt 场景）。只读位置：
  /// 不播放、不换队列、不改选中之外的任何状态；抬手落点仍走 [onLibraryScroll]。
  final ValueChanged<double>? onLibraryScrollUpdate;

  /// 横屏队列面板拖动一行时回给宿主的新行号（Qt `queueOffset`）。
  final ValueChanged<int>? onQueueOffsetChanged;

  /// 竖屏播放队列页的滚动量（画布网格）回写（Qt compact 的 `m_scroll`）。
  final ValueChanged<double>? onQueueScrollChanged;

  /// 评论面板拖动时回给宿主的像素滚动量（Qt `commentsScroll`）。
  final ValueChanged<double>? onCommentsScrollChanged;

  /// 竖屏「专辑信息」页同专辑曲目列表的滚动量（网格单位）。
  final double albumInfoScroll;

  /// 拖动专辑信息页列表时回写滚动量（与评论面板一样按像素换算）。
  final ValueChanged<double>? onAlbumInfoScrollChanged;

  /// 竖屏「歌曲百科」正文的滚动量（网格单位）。
  final double wikiScroll;

  /// 拖动百科正文时回写滚动量。
  final ValueChanged<double>? onWikiScrollChanged;

  /// 竖屏「歌手页」列表的滚动量（网格单位）。
  final double artistScroll;

  /// 拖动歌手页列表时回写滚动量。
  final ValueChanged<double>? onArtistScrollChanged;

  /// 竖屏「发现页」的滚动量（网格单位）。
  final double discoverScroll;

  /// 拖动发现页时回写滚动量。
  final ValueChanged<double>? onDiscoverScrollChanged;

  /// 拖动收藏页（喜欢/歌单）时回写滚动量。
  final ValueChanged<double>? onSavedScrollChanged;

  /// 竖屏歌词页的滚动量（网格单位）。null = 还在跟随播放行。
  final double? lyricsScroll;

  /// 拖动歌词页时回写滚动量（一旦回写就不再跟随）。
  final ValueChanged<double>? onLyricsScrollChanged;

  /// 竖屏分类检索结果列表的滚动量（网格单位）。
  final double resultScroll;

  /// 拖动检索结果列表时回写滚动量。
  final ValueChanged<double>? onResultScrollChanged;

  /// 竖屏「音乐平台」页的滚动量（网格单位）。
  final double providerScroll;

  /// 拖动音乐平台页时回写滚动量。
  final ValueChanged<double>? onProviderScrollChanged;


  /// 横屏由调用方按逻辑尺寸构造；竖屏用 PortraitStage 注入的 scope。
  final StageGeometry? geometry;
  final HudStage? stage;

  /// 右栏遮罩强度（0..100）：设置页“右侧画面遮罩”的唯一真值来源；
  /// 未接入设置页时为 [HudChrome.defaultArchiveMaskStrength]。
  final double archiveMaskStrength;

  /// 资料库列表页的「列表形式」初始值（Qt `NativeHud::trackListMode`，默认开）。
  /// 只在 surface 内部因 'archive:tab-mode' 翻转；宿主想持久化就传初值并接
  /// [onTrackListModeChanged]，不传则每次重建回到这里给的值。
  final bool trackListMode;

  /// 列表形式翻转后的通知（宿主可存进自己的设置）；null = 只在本 surface 内生效。
  /// 不播放、不改队列、不改选中：Tab Mode 只影响右栏画列表还是画单条面板。
  final ValueChanged<bool>? onTrackListModeChanged;

  /// 原生渲染参数（设置面板的真实值，见 [BasicSceneSettings]）：随快照下发，
  /// 只影响 Qt 渲染，不构成第二份真值。null = 不下发，Qt 用自己的默认。
  final BasicSceneSettings? sceneSettings;

  /// 场景平台视图建成（Qt `main()` 已跑完、首个快照已下发）。宿主用来自证
  /// 「这一轮带着当前渲染设置跑起来了」，不参与绘制与命中。
  final ValueChanged<int>? onSceneCreated;

  /// 宿主当前的弹层（'' / 'search' / 'settings' / 'plugins' / 'plugin-detail' / 'queue'）：
  /// 竖屏用它决定画哪一页；横屏只有 'queue' 会额外叠一层播放队列面板。
  final String modal;

  /// 横屏队列面板的首行下标（Qt `queueOffset`，行单位；面板自己 clamp）。
  final int queueOffset;

  /// 竖屏队列页的滚动量（网格单位）；null = 页面按 Qt 规则用当前行置顶。
  final double? queueScroll;

  /// 竖屏队列页的模式 chip 是否展开（Qt `m_queueModesExpanded`）。
  final bool queueModesExpanded;

  /// 插件管理页的数据（[PluginManager.snapshot]）；null = 还没初始化完，页面画空态。
  final PluginSnapshot? plugins;

  /// 竖屏「歌曲操作」面板是否展开（Qt `m_songOptionsExpanded`）。
  final bool songOptionsExpanded;

  /// 「查看评论」入口是否可用（Qt `commentsAvailable`）。
  final bool commentsAvailable;

  /// 「关联 MV」入口是否可用（平台 descriptor 声明 MV 能力）。
  final bool mvAvailable;

  /// 选项面板末尾的「专辑 / 时长」摘要与详情正文。
  final String songOptionsDetail;
  final String songOptionsDetailBody;

  /// 音乐平台页的数据真值（`modal == 'provider'` 时用），见
  /// [BasicHudFrame.build] 的同名参数。
  final List<ProviderDescriptor> providers;
  final String providerId;
  final Map<String, ProviderAccount?> providerAccounts;
  final String providerUserName;
  final bool localMusicEnabled;

  /// 评论页数据（`modal == 'comments'`）；null = 该来源没有评论能力。
  final PortraitCommentsModel? comments;

  /// 评论页滚动位置。
  final double commentsScroll;

  /// 登录页状态（`modal == 'login'`）；null = 尚未装载平台。
  final LoginState? loginState;

  /// 登录方式表。
  final List<ProviderLoginMethod> loginMethods;

  /// 登录页平台名。
  final String loginProviderName;

  /// 平台 `strings.scanHint`。
  final String loginScanHint;

  /// 平台 `strings.deviceNotice`。
  final String loginDeviceNotice;

  /// 冷却文案。
  final String loginCooldownLabel;

  /// 短信重发剩余秒数。
  final int loginSmsRetrySeconds;

  /// 收藏列要画哪一列（1 = 喜欢、2 = 歌单；其它 = 总览退化进喜欢列）。
  final int savedLane;

  /// 歌手页 / 歌曲百科 / 专辑信息的数据包（见 [BasicAuxPages]）。
  final BasicAuxPages? aux;

  /// 收藏列是否停在「我的音乐」总览（Qt `m_savedOverview`）。
  final bool savedOverview;

  /// 喜欢曲目行。
  final List<PortraitLikesRow> likedRows;

  /// 本机歌单行。
  final List<PortraitPlaylistRow> playlistRows;

  /// 「加入歌单」选择器（Qt compact `playlist-picker`）的可选歌单。
  final List<(String, String, int)> pickerPlaylists;

  /// 选择器的状态行（空串 = 不画）。
  final String pickerNotice;

  /// 是否给「＋ 创建歌单」入口（Qt `canCreatePlaylist`）。
  final bool canCreatePlaylist;

  /// 「我的音乐」总览的平台名 / 用户名 / 索引行（Qt `providerName`、`userName`）。
  final String savedProviderName;
  final String savedUserName;
  final List<PortraitSavedOverviewRow> savedOverviewRows;

  /// 是否给「收藏歌手」行（Qt 只在 `discoverTabs` 含 `artists` 时才给）。
  final bool savedShowArtists;

  /// 总览页的滚动偏移（Qt `m_scroll`）。
  final double savedScroll;

  /// 收藏列的页头标题（= 当前列名，Qt `NativeHud.cpp:487` 的 `collectionTitle`）。
  final String savedTitle;

  /// 收藏列封面网格的卡片（lane 3 = 收藏歌单、lane 4 = 收藏专辑）。
  final List<PortraitGalleryTile> savedGalleryTiles;

  /// 封面网格页的滚动偏移（网格单位）。
  final double galleryScroll;

  /// 封面网格页拖动后的滚动位置回写（页面自报上界，宿主只夹取）。
  final ValueChanged<double>? onGalleryScrollChanged;

  /// 发现页的一帧快照（`modal == 'discover'` 时由宿主算好）。
  final BasicDiscoverSnapshot? discover;

  /// 收藏页状态文案。
  final String savedNotice;

  /// MV 面板数据（`modal == 'mv'`）；null = 没有可展示的 MV 态。
  final MvPanelModel? mv;

  /// MV 面板播放位置（毫秒）。
  final double mvPositionMs;

  /// 竖屏 MV 页版本列表的滚动窗口（条目单位）。
  final double mvScroll;

  /// 拖动 MV 版本列表时回写窗口位置。
  final ValueChanged<double>? onMvScrollChanged;

  /// 竖屏「加入歌单」选择器列表的滚动量（网格单位）。
  final double pickerScroll;

  /// 拖动歌单选择器时回写滚动量。
  final ValueChanged<double>? onPickerScrollChanged;

  /// 插件详情页的 manifest（modal == 'plugin-detail' 时用）。
  final PluginManifest? pluginDetail;
  final bool pluginDetailEnabled;
  final bool pluginDetailUserInstalled;
  final bool pluginDetailCanRollback;
  final String pluginMessage;

  /// 场景层（Qt platform view）的身份键：横竖屏切换时由上层传入**同一个** key，
  /// 让 PlatformView 的 element 被移动（reparent）而不是销毁重建——否则旋转会
  /// 重新创建 QQuickView 并重启场景/Node，播放与相机都会断。
  final Key? sceneKey;

  @override
  State<BasicHudSurface> createState() => _BasicHudSurfaceState();
}

class _BasicHudSurfaceState extends State<BasicHudSurface>
    with SingleTickerProviderStateMixin {
  /// 拖动/惯性中的临时滚动位置（条目单位）；null = 跟随 state.listPosition。
  double? _dragPosition;

  /// 弹层拖拽的临时像素累计（横屏队列面板 / 评论面板）：这两层不参与资料库
  /// 的条目窗口，拖拽只换算成「行数 / 像素滚动量」回给宿主。
  double _modalDragPixels = 0;
  int _modalDragStartOffset = 0;
  double _modalDragStartScroll = 0;

  /// 横屏检索面板的行级滚动偏移（舞台像素）。与资料库的 [_dragPosition]
  /// 分开存：检索列表的滚动绝不能改到库表窗口。
  double _searchScroll = 0;

  /// 播放条音量滑轨的本地位置（0..1）。宿主快照里没有音量（`BasicViewState` 只投影
  /// 播放位置/状态），所以横屏输出模块的滑轨位置由 surface 记账：点击/拖动命中
  /// `player:volume-fraction:<f>` 时先更新这里再转发宿主，滑轨才会跟着手指走。
  double _volume = 1.0;

  // ---- 松手惯性（与 Qt/src/SceneDrag.cpp 的 ArchiveDrag / ArchiveMomentum 同构）----
  //
  // 只服务 HUD 自己拥有的列表行拖动：抬手时用最近一段毫秒采样估行速度，够快就按
  // Qt 的一维 archive 物理（摩擦 2.4、收尾 0.6 进入吸行、临界阻尼率 10）继续滑行
  // 再吸到整行；整个过程仍然只走 fractional 的 onLibraryScrollUpdate，落定才用
  // onLibraryScroll 提交一次最近行。
  final List<_ScrollSample> _scrollSamples = <_ScrollSample>[];
  double _scrollVelocity = 0;
  double _scrollTarget = 0;
  bool _scrollCoasting = false;
  bool _scrollAnimating = false;

  // ---- 弹层页的松手惯性 ----
  // 这些页面的滚动量是各自的一维标量（网格 / 舞台 px / 队列行号），动量另存一套：
  // 与资料库同一套物理，只是不吸整行、没有 count 上界。
  bool _modalDragActive = false;
  double _modalScrollValue = 0;
  double _modalScrollMax = 0;
  double _modalTarget = 0;
  double _modalVelocity = 0;
  bool _modalAnimating = false;
  bool _modalCoasting = false;
  final List<_ScrollSample> _modalSamples = <_ScrollSample>[];
  double _modalLastMotionMs = -1e100;
  double _modalLastDelta = 0;

  /// Qt `m_lastMotion` / `m_motionDirection`：最后一次真实位移的毫秒时间戳与指针
  /// 位移方向。抬手时距最后一次位移 >80ms 视为已停手（速度 0）；反向移动重置采样
  /// 窗口，让释放速度按最后一段方向估计。
  double _scrollLastMotionMs = -1e100;
  double _scrollLastDelta = 0;

  /// 采样口径（Qt `ArchiveDrag::move` / `releaseVelocity`）：最近 120ms 的窗口、
  /// 跨度 <8ms 采不到速度、最多 32 个采样。
  static const double _scrollSampleWindowMs = 120;
  static const double _scrollMotionGapMs = 80;
  static const double _scrollMinSampleSpanMs = 8;
  static const int _scrollSampleLimit = 32;

  /// 物理常量（Qt `ArchiveMomentum::step` 与 `Spring::damp`）：摩擦 2.4、抬手阈值
  /// 0.75、滑行收尾 0.6、吸行阻尼率 10、收尾容差 1e-4 / 5e-3。
  static const double _scrollFriction = 2.4;
  static const double _scrollCoastStart = 0.75;
  static const double _scrollCoastStop = 0.6;
  static const double _scrollSnapRate = 10;
  static const double _scrollPositionEpsilon = 0.0001;
  static const double _scrollVelocityEpsilon = 0.005;

  /// 资料库列表页的列表形式真值（Qt `trackListMode`）：命中 'archive:tab-mode'
  /// 时翻转。只决定右栏画曲目列还是画当前条目的单条面板——选中、滚动窗口、
  /// 播放与队列都不受它影响。
  late bool _trackListMode;

  /// ruler 相邻两项的中心距（lib/hud/widgets/track_ruler.dart 的 88/52 布局，
  /// 相邻为 88）；拖动换算用同一常量，避免手感与绘制不一致。
  static const double _rowStep = 88;

  /// 最近一帧的舞台尺寸（stage 单位）：竖屏拖动的行高换算需要它。
  Size _stageSize = Size.zero;

  /// 共享滚动文字的帧时钟（秒）。只由 [_rollingTicker] 单调推进，不跟触摸绑定：
  /// 初始/暂停/不触摸时标签也会走到可见终态（见 lib/hud/text/rolling_text.dart）。
  double _animationTime = 0;

  /// ticker 的单调累加基准：Ticker.start() 会把 elapsed 归零重来，直接当时间用会
  /// 让字符槽"倒放"，所以只在两次 tick 之间取增量再累加。
  Duration? _tickerBase;
  Ticker? _rollingTicker;
  bool _rollingAnimating = false;

  /// 相邻行封面预热：帧内收集 key、帧尾结算成一次请求，再跨到 post-frame 派发。
  ///
  /// 只在真的动了的那一帧才排回调（[BasicHudPrefetch.settle] 静止返回 null），
  /// 静止画面不会每帧排一次空任务。
  final BasicHudPrefetch _prefetch = BasicHudPrefetch();

  /// 已派出但还没执行的那次预热：页面身份 + 固化下来的 key。
  ///
  /// 回调执行时先复核「还是同一身份、还没被切页替掉」，避免 dispose/切页后把
  /// 上一页的相邻行任务排进封面队列。
  _PendingPrefetch? _pendingPrefetch;

  @override
  void initState() {
    super.initState();
    _trackListMode = widget.trackListMode;
    // 端口里的 RollingLabel 可能比本 State 活得久（端口随 resources 复用），
    // 它们的动画曲线记的是旧时钟；新 State 若从 0 起算，旧曲线会被当成"仍在动"
    // 而空转 ticker。接上端口的当前帧时钟，保证同一时间基准。
    _animationTime = widget.ports.rollingText.time;
    _rollingTicker = createTicker(_onRollingTick);
  }

  @override
  void didUpdateWidget(BasicHudSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 宿主改了初值（例如设置页写回）就跟随；本 State 自己翻转时不回头覆盖宿主，
    // 两边都以「最新一次显式写入」为准。
    if (oldWidget.trackListMode != widget.trackListMode) {
      _trackListMode = widget.trackListMode;
    }
    // 资料库列表换了代次：本地的拖动窗口（[_dragPosition]）属于**旧**的一列，
    // 继续画它就是拿旧行号冒充新列。两个触发点都要清：
    //   1. 就绪 → pending（worker 结果在飞，行数未知）；
    //   2. pending/就绪 → 就绪但 generation 变了（新一批行已到）。
    // 只清资料库这条动量，弹层（[_modalDragActive]）与检索像素滚动不受影响。
    final BasicViewState before = oldWidget.state;
    final BasicViewState now = widget.state;
    final bool laneGenerationChanged = now.laneIndexReady &&
        before.laneIndexReady &&
        now.laneItemsGeneration != before.laneItemsGeneration;
    final bool laneWentPending = before.laneIndexReady && !now.laneIndexReady;
    if (!_modalDragActive && (laneWentPending || laneGenerationChanged)) {
      _dragPosition = null;
      _scrollSamples.clear();
      _scrollAnimating = false;
      _scrollCoasting = false;
      _scrollVelocity = 0;
      _scrollTarget = 0;
      _scrollLastMotionMs = -1e100;
      _scrollLastDelta = 0;
    }
  }

  /// Tab Mode：翻转右栏形式。Qt 侧等价的守卫是 supportsTrackList()（当前条目
  /// 必须是曲目），命中矩形只在满足它时才画出来，这里再判一次防外来回调穿透。
  void _toggleTrackListMode() {
    // 行命中路径只读语义 lane（pending 时恒空 = 按钮此时也不该有），
    // 不在这里重建整列投影。
    final BasicViewState state = widget.state;
    if (!state.laneIndexReady) {
      return;
    }
    final List<BasicListItem> items = state.currentLaneItems;
    if (items.isEmpty) {
      return;
    }
    final int index = state.selectedLaneIndex >= 0
        ? state.selectedLaneIndex.clamp(0, items.length - 1).toInt()
        : basicSelectedItemIndex(state, items);
    if (items[index].kind != 'song') {
      return;
    }
    final bool next = !_trackListMode;
    setState(() => _trackListMode = next);
    widget.onTrackListModeChanged?.call(next);
  }

  @override
  void dispose() {
    // 释放 ticker 并解绑：避免已卸载的 state 继续 setState，也保证外部
    // state.listPosition 不会被残留的 _dragPosition 遮住。
    _rollingTicker?.dispose();
    _rollingTicker = null;
    _dragPosition = null;
    // 惯性也一起收干净：卸载后不能再推进位置、也不能再提交落行。
    _scrollAnimating = false;
    _scrollCoasting = false;
    _scrollVelocity = 0;
    _scrollSamples.clear();
    _modalAnimating = false;
    _modalCoasting = false;
    _modalVelocity = 0;
    _modalDragActive = false;
    _modalSamples.clear();
    super.dispose();
  }

  void _onRollingTick(Duration elapsed) {
    final Duration? base = _tickerBase;
    _tickerBase = elapsed;
    if (base == null || !mounted) {
      return;
    }
    final double delta =
        (elapsed - base).inMicroseconds / Duration.microsecondsPerSecond;
    if (delta <= 0) {
      return;
    }
    setState(() => _animationTime += delta);
    // 松手惯性挂在同一个 ticker 上（SingleTickerProvider 只给一个），各自推进：
    // 文字时钟照旧累加，列表动量按同一帧间隔独立积分。
    if (_scrollAnimating) {
      _stepScroll(delta);
    }
    if (_modalAnimating) {
      _stepModal(delta);
    }
  }

  /// 本帧结束后是否继续 ticker。在 build 里不能直接 start/stop，post-frame 生效。
  void _scheduleRollingTicker(bool animating) {
    if (animating == _rollingAnimating &&
        (!animating || (_rollingTicker?.isActive ?? false))) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (!mounted) {
        return;
      }
      if (animating) {
        if (!(_rollingTicker?.isActive ?? false)) {
          _tickerBase = null;
          _rollingTicker?.start();
        }
      } else {
        _rollingTicker?.stop();
      }
      _rollingAnimating = animating;
    });
  }

  /// 把这一帧结算出的相邻行预热排到帧尾。
  ///
  /// 只在有请求时排回调：静止画面（settle() == null）什么都不做，避免每次 build
  /// 都往 post-frame 队列里塞一个空任务。同一次排队的旧请求会被新的替掉——以最新
  /// 一帧的页面与 key 为准。
  void _schedulePrefetch(BasicHudPrefetchRequest? request) {
    if (request == null) {
      return;
    }
    final _PendingPrefetch pending =
        _PendingPrefetch(identity: request.identity, keys: request.keys);
    _pendingPrefetch = pending;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (!mounted) {
        return;
      }
      // 期间已经排了更新的一帧：这次请求属于上一页，直接丢（不动更新的那次）。
      if (!identical(_pendingPrefetch, pending)) {
        return;
      }
      _pendingPrefetch = null;
      final String? current = _currentPrefetchIdentity();
      if (current == null || current != pending.identity) {
        return;
      }
      widget.ports.primeImages(pending.keys);
    });
  }

  /// 当前 widget 还站在哪一页的预热身份上；null = 这一页不需要预热。
  ///
  /// 与 [BasicHudFrame] 里合成请求时用的是同一套 identity 规则，所以「切页 /
  /// 切 tab / 换 lane / 换列数」之后这里算出来的串就不同了，上一页的回调自己
  /// 失效——不需要额外的取消逻辑。
  String? _currentPrefetchIdentity() {
    final StageGeometry geometry =
        widget.geometry ?? StageGeometryScope.of(context);
    final HudStage stage = widget.stage ?? HudStageScope.of(context);
    final bool portrait = widget.geometry == null;
    if (widget.modal == 'discover') {
      final BasicDiscoverSnapshot page =
          widget.discover ?? BasicDiscoverSnapshot.empty;
      if (!portrait) {
        return basicDiscoverPrefetchIdentity(
          tab: page.tab,
          columns: archiveColumns,
        );
      }
      return basicDiscoverPrefetchIdentity(
        tab: page.tab,
        columns: portraitDiscoverColumnsForWidth(
          portraitGridWidth(stage.width, stageScale: geometry.stageScale),
        ),
      );
    }
    if (widget.modal == 'saved' && widget.savedLane >= 3) {
      if (!portrait) {
        // 横屏重采样：页面宽度由模态外框与 852 参考高决定，列数必须与 painter
        // 现算的那一套一致，否则切页后身份比对会假阳性。
        final Rect panel = discoverModalBounds(stage.width);
        final double unit = panel.height / 852;
        return basicGalleryPrefetchIdentity(
          lane: widget.savedLane,
          columns: portraitTileColumnsForWidth(panel.width / unit),
        );
      }
      return basicGalleryPrefetchIdentity(
        lane: widget.savedLane,
        columns: portraitTileColumnsForWidth(
          portraitGridWidth(stage.width, stageScale: geometry.stageScale),
        ),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final StageGeometry geometry = widget.geometry ?? StageGeometryScope.of(context);
    final HudStage stage = widget.stage ?? HudStageScope.of(context);
    final bool portrait = widget.geometry == null;
    final BasicViewState state = widget.state;
    final BasicHudFrame frame = BasicHudFrame.build(
      state: state,
      ports: widget.ports,
      prefetch: _prefetch,
      width: stage.width,
      height: stage.height,
      portrait: portrait,
      listPosition: _dragPosition,
      searchScroll: _searchScroll,
      volume: _volume,
      animationTime: _animationTime,
      animateText: true,
      archiveMaskStrength: widget.archiveMaskStrength,
      trackListMode: _trackListMode,
      modal: widget.modal,
      queueOffset: widget.queueOffset,
      queueScroll: widget.queueScroll,
      albumInfoScroll: widget.albumInfoScroll,
      wikiScroll: widget.wikiScroll,
      artistScroll: widget.artistScroll,
      discoverScroll: widget.discoverScroll,
      resultScroll: widget.resultScroll,
      providerScroll: widget.providerScroll,
      queueModesExpanded: widget.queueModesExpanded,
      stageScale: geometry.stageScale,
      plugins: widget.plugins,
      pluginDetail: widget.pluginDetail,
      pluginDetailEnabled: widget.pluginDetailEnabled,
      pluginDetailUserInstalled: widget.pluginDetailUserInstalled,
      pluginDetailCanRollback: widget.pluginDetailCanRollback,
      pluginMessage: widget.pluginMessage,
      songOptionsExpanded: widget.songOptionsExpanded,
      commentsAvailable: widget.commentsAvailable,
      mvAvailable: widget.mvAvailable,
      songOptionsDetail: widget.songOptionsDetail,
      songOptionsDetailBody: widget.songOptionsDetailBody,
      providers: widget.providers,
      providerId: widget.providerId,
      providerAccounts: widget.providerAccounts,
      providerUserName: widget.providerUserName,
      localMusicEnabled: widget.localMusicEnabled,
      // 平台显示名与「是否内置塞壬」必须透到帧里，否则页头仍画「＋ 塞壬曲库」。
      providerName: widget.providerName,
      isSirenProvider: widget.isSirenProvider,
      accountUid: widget.accountUid,
      localPlatform: widget.localPlatform,
      comments: widget.comments,
      commentsScroll: widget.commentsScroll,
      loginState: widget.loginState,
      loginMethods: widget.loginMethods,
      loginProviderName: widget.loginProviderName,
      loginScanHint: widget.loginScanHint,
      loginDeviceNotice: widget.loginDeviceNotice,
      loginCooldownLabel: widget.loginCooldownLabel,
      loginSmsRetrySeconds: widget.loginSmsRetrySeconds,
      savedLane: widget.savedLane,
      savedTitle: widget.savedTitle,
      savedGalleryTiles: widget.savedGalleryTiles,
      galleryScroll: widget.galleryScroll,
      aux: widget.aux,
      savedOverview: widget.savedOverview,
      likedRows: widget.likedRows,
      playlistRows: widget.playlistRows,
      savedNotice: widget.savedNotice,
      pickerPlaylists: widget.pickerPlaylists,
      pickerNotice: widget.pickerNotice,
      canCreatePlaylist: widget.canCreatePlaylist,
      pickerScroll: widget.pickerScroll,
      savedProviderName: widget.savedProviderName,
      savedUserName: widget.savedUserName,
      savedOverviewRows: widget.savedOverviewRows,
      savedShowArtists: widget.savedShowArtists,
      savedScroll: widget.savedScroll,
      lyricsScroll: widget.lyricsScroll,
      discover: widget.discover,
      mv: widget.mv,
      mvPositionMs: widget.mvPositionMs,
      mvScroll: widget.mvScroll,
      lyricsOffsetOpen: widget.lyricsOffsetOpen,
      safeBottomLogical: widget.safeBottomLogical,
    );
    // 相邻行预热：这一帧真的动了才排一次 post-frame（静止帧 settle() 返回 null）。
    _schedulePrefetch(frame.prefetch);
    // 输入框矩形回传宿主：登录页手机号/验证码框要按画出来的位置摆输入层。
    widget.onFields?.call(frame.fields);
    // 共享滚动文字有字符槽还在 kReelDuration 内 -> 续帧；静止后停 ticker。
    // 松手惯性期间也必须续帧（同一个 ticker 兼职推进列表动量）。
    _scheduleRollingTicker(frame.animating || _scrollAnimating || _modalAnimating);
    final HudFrameEnvelope envelope = HudFrameEnvelope.decode(<String, Object?>{
      'generation': frame.generation,
      'frame': <String, Object?>{},
      'commands': frame.commands,
      'hits': <Object?>[for (final HudHit hit in frame.hits) hit.toJson()],
      'state': <String, Object?>{},
    });
    final Rect? sceneRect = basicSceneStageRect(
      portrait: portrait,
      width: stage.width,
      height: stage.height,
    );
    final Widget? scene = sceneRect == null
        ? null
        : _scene(state, geometry, sceneRect, portrait: portrait);
    // 场景矩形已换算到本层坐标（竖屏在 stage 单位里、横屏在逻辑坐标里），
    // 原始指针搬运层要用它把设备坐标归一成 1080 高的舞台坐标。
    final Rect? rawSceneRect =
        sceneRect == null ? null : (portrait ? sceneRect : geometry.rectToLogical(sceneRect));

    _stageSize = Size(stage.width, stage.height);
    final Rect listStageRect = basicLibraryListStageRect(
      portrait: portrait,
      width: stage.width,
      height: stage.height,
      stageScale: geometry.stageScale,
      safeBottomLogical: widget.safeBottomLogical,
    );
    // 资料库列表页：把列表拖动的手势域从「仅右侧曲目列」扩到「右侧曲目列 ∪ 左侧
    // 3D 直触区」。只在列表阶段扩展——详情/歌词页的 3D 操作
    // （抽唱片、搜索等）保持原样，不受这条规则影响。
    //
    // 3D 直触区就是场景自己的矩形：横屏是整窗（Qt Engine 的 1080 高舞台铺满），
    // 竖屏是上半屏（高的一半，3D 与列表 1:1）。尺寸退化时
    // basicSceneStageRect 返回 null，此时不扩展、不拦截，回到旧行为。
    final Rect? directTouchStageRect = state.phase == BasicPhase.library
        ? basicSceneStageRect(
            portrait: portrait,
            width: stage.width,
            height: stage.height,
          )
        : null;
    final Rect listRect = portrait ? listStageRect : geometry.rectToLogical(listStageRect);
    final Rect? directTouchRect = directTouchStageRect == null
        ? null
        : (portrait ? directTouchStageRect : geometry.rectToLogical(directTouchStageRect));
    // 拖动判据（本层坐标）：曲目列随便起手；3D 直触区要扣掉已有控件与播放条，
    // 不跟按钮/设置/弹层/播放器抢手势。
    final List<Rect> controlStageRects = basicHudHitStageRects(
      frame,
      geometry: geometry,
      android: defaultTargetPlatform == TargetPlatform.android,
    );
    final List<Rect> controlRects = portrait
        ? controlStageRects
        : <Rect>[for (final Rect rect in controlStageRects) geometry.rectToLogical(rect)];
    // 竖屏 compact 版：播放条 + 底栏整块从列表底开始（参考图里它们是一体纸色），
    // 所以排除区从 contentBottom 到底边；横屏仍是右下 96 高的播放条行。
    final Rect playerBarStageRect = portrait
        ? Rect.fromLTWH(
            0,
            listStageRect.bottom,
            stage.width,
            stage.height - listStageRect.bottom,
          )
        : Rect.fromLTWH(
            0,
            stage.height - player.playerBarRowHeight,
            stage.width,
            player.playerBarRowHeight,
          );
    // 横屏检索弹层：面板内的结果列表自己滚（Qt 的 search 列表是独立滚动区，
    // 归 NativeHudSearch 而不是资料库列），所以手势域临时换成那块矩形。
    final bool searchModal = widget.modal == 'search' && !portrait;
    final search_panel.SearchPanelGeometry searchGeometry =
        search_panel.searchPanelGeometry(stage.width);
    final Rect searchListRect = geometry.rectToLogical(
      Rect.fromLTWH(
        searchGeometry.bounds.left + kModalShellHeaderInset,
        searchGeometry.listTop,
        searchGeometry.bounds.width - kModalShellHeaderInset * 2,
        searchGeometry.listBottom - searchGeometry.listTop,
      ),
    );
    // 弹层面板的可拖区：队列/评论面板不在资料库列表里，但在上面上下滑就是要滚它。
    // 竖屏手势层工作在舞台单位，这些矩形必须保持 stage 单位；横屏才转逻辑像素。
    Rect stageOrLogical(double left, double top, double width, double height) {
      final Rect rect = Rect.fromLTWH(left, top, width, height);
      return portrait ? rect : geometry.rectToLogical(rect);
    }

    Rect? modalListRect;
    if (widget.modal == 'queue') {
      if (portrait) {
        // 竖屏队列页是**整页滚动**（Qt compact `y = contentTop - m_scroll`，当前歌曲
        // 卡与模式区都跟着走），所以可拖区是「页头之下、播放条之上」的整段，
        // 而不是横屏面板内部那一条列表带（`modalShellBounds` 是 1080×1920 横屏舞台
        // 的几何，套到竖屏会把可拖区压到屏幕中间一小条，用户拖不动）。
        modalListRect = Rect.fromLTWH(
          0,
          stage.height * 0.18,
          stage.width,
          stage.height * 0.66,
        );
      } else {
        final ModalShellBounds bounds = modal_shell.modalShellBounds(
          modalId: modal_shell.kModalShellPlayerModal,
          stageWidth: stage.width,
        );
        modalListRect = stageOrLogical(
            bounds.left, bounds.top + 340, bounds.width, bounds.height - 340);
      }
    } else if (widget.modal == 'discover') {
      // 发现页内容区从 130 起（`portraitDiscoverContentTop`）。
      modalListRect = stageOrLogical(
          0, stage.height * 0.14, stage.width, stage.height * 0.86);
    } else if (widget.modal == 'wiki') {
      // 百科正文自 236 起；上半是封面/标题卡，拖它没有意义。
      modalListRect = stageOrLogical(
          0, stage.height * 0.32, stage.width, stage.height * 0.68);
    } else if (widget.modal == 'album-info') {
      // 专辑信息页的列表起点约在 55% 高处（封面+简介吃上半屏），下沿到内容底。
      modalListRect = stageOrLogical(
          0, stage.height * 0.52, stage.width, stage.height * 0.48);
    } else if (widget.modal == 'search' && portrait) {
      // 竖屏分类检索页：只让结果列表滚（页头检索框/tab 不参与拖动）。
      modalListRect = Rect.fromLTWH(
        0,
        stage.height * 0.42,
        stage.width,
        stage.height * 0.58,
      );
    } else if (widget.modal == 'provider') {
      // 音乐平台页整页滚动：内容自 158 起到播放条上沿（页头之下都算）。
      // Qt compact 的 `providerPage` 是 `y = 158 - m_scroll`，没有独立滚动区，
      // 所以可拖区取「页头之下整段」。
      modalListRect = stageOrLogical(
          0, stage.height * 0.148, stage.width, stage.height * 0.80);
    } else if (widget.modal == 'saved') {
      // 收藏列（喜欢/歌单）也是长列表，列表区从卡片下沿起。
      if (portrait) {
        // 竖屏收藏页利益（总览 / 喜欢列 / 封面网格）全是**整页滚动**：Qt 没有
        // 独立滚动区，内容自 158 网格起（`y = 158 - m_scroll`）。原先按「卡片
        // 下沿 42%」切可拖区，封面网格的 chip 行与第一排卡片整个落在区外，
        // 用户从上半屏按住往下划毫无反应（实机复现：只有从 42% 以下起手才动）。
        modalListRect = Rect.fromLTWH(
            0, stage.height * 0.16, stage.width, stage.height * 0.84);
      } else {
        modalListRect = stageOrLogical(
            0, stage.height * 0.42, stage.width, stage.height * 0.58);
      }
    } else if (widget.modal == 'comments') {
      if (portrait) {
        // 竖屏评论页是**整页滚动**（`portrait_pages_comments.dart` 的 y 走
        // `portraitCommentsContentTop - scroll`），内容自 158 网格起。
        // 原先这里直接套横屏面板的 `cmtListTop = 452` / 右半幅几何，那是
        // 1080×1920 横屏面板的像素常数，落到竖屏只剩右半边一小条，
        // x 落在左半屏的手指完全拖不动（实机复现：满屏评论划不动）。
        modalListRect = Rect.fromLTWH(
          0,
          stage.height * 0.17,
          stage.width,
          stage.height * 0.55,
        );
      } else {
        modalListRect = stageOrLogical(
          stage.width * 0.56,
          comments_modal.cmtListTop,
          stage.width * 0.44 - 59,
          comments_modal.cmtListBottom - comments_modal.cmtListTop,
        );
      }
    } else if (widget.modal == 'playlist-picker') {
      // 歌单选择器：页头 + 提示之后就是列表，整段可拖（底部操作带由页面让出）。
      modalListRect = stageOrLogical(
          0, stage.height * 0.20, stage.width, stage.height * 0.70);
    } else if (widget.modal == 'mv') {
      // 竖屏 MV 页只有一个列表可滚：版本行（页面自拟版式，见
      // `portrait_pages_mv.dart` 文件头）。页头 + 状态 + 版本附注吃上半屏，
      // 底部是播放条与操作条，所以可拖区取中段。
      modalListRect = Rect.fromLTWH(
        0,
        stage.height * 0.42,
        stage.width,
        stage.height * 0.40,
      );
    }
    // 竖屏歌词页：阅读区（页头之下、沉浸条之上）整段可拖。Qt 没有单独的歌词
    // 可拖矩形，歌词正文本身就是 `c.beginContent(viewTop)` 到 `c.contentBottom`
    // 的那一块（ResponsiveLyrics.cpp 的 lyrics()，viewTop = 158）。
    if (portrait && widget.modal.isEmpty && state.phase == BasicPhase.lyrics) {
      modalListRect = Rect.fromLTWH(
        0,
        stage.height * 0.14,
        stage.width,
        stage.height * 0.62,
      );
    }
    // 歌手页不是弹层（modal 为空，靠 directory.kind 判定），单独一条通道；
    // 它同样是一屏放不下的长列表，必须能拖（之前只能看到前十来行）。
    final bool artistPage = widget.modal.isEmpty && (widget.aux?.artist != null);
    if (artistPage && modalListRect == null) {
      modalListRect = stageOrLogical(
          0, stage.height * 0.42, stage.width, stage.height * 0.58);
    }
    final bool panelModal = modalListRect != null;
    final LibraryDragDomain dragDomain = LibraryDragDomain(
      listRect: panelModal ? modalListRect : (searchModal ? searchListRect : listRect),
      directTouchRect: (searchModal || panelModal) ? null : directTouchRect,
      controlRects: (searchModal || panelModal) ? const <Rect>[] : controlRects,
      // 播放条整行排除：它内部有大量间隙，只扣命中矩形会漏出一条「拖动即滚列表」
      // 的窄带。竖屏时播放条在本层底边，与顶部 1080 的直触区不相交。
      excludedRects: (searchModal || panelModal)
          ? const <Rect>[]
          : <Rect>[
              portrait ? playerBarStageRect : geometry.rectToLogical(playerBarStageRect),
            ],
    );
    // 命中矩形（stage 单位，已含触控余量）+ 曲目列 + 3D 直触区；竖屏本层就在
    // stage 单位里，横屏本层是逻辑像素，统一在这里换算一次（HitLayer 内部同理
    // 只换一次）。区域集合由 [basicHudRegionRects] 给出：手势层与原生 ownership
    // 判定同源。
    //
    // 直触区只在「扣掉控件后还剩可拖部分」时才并入拦截图：万一将来某个控件把
    // 整块直触区吃掉（hasDirectTouchArea == false），就退回旧行为，不空拦场景。
    final Rect? interceptStageRect =
        dragDomain.hasDirectTouchArea ? directTouchStageRect : null;
    final List<Rect> stageRegions = basicHudRegionRects(
      frame,
      geometry: geometry,
      android: defaultTargetPlatform == TargetPlatform.android,
      portrait: portrait,
      width: stage.width,
      height: stage.height,
      directTouchStageRect: interceptStageRect,
    );
    // 竖屏弹层页（评论/队列/发现/百科/收藏列/选择器/MV…）的可拖区必须并入**归属
    // 区域**：`basicHudRegionRects` 只给「HUD 自己画出来的命中」＋资料库曲目列，
    // 而竖屏曲目列只覆盖下半屏（`portraitListTop` ≈ 0.64 屏高）。评论页的正文从
    // 0.17 就开始，手指落在上半屏时整串指针判给 Qt ⇒ HUD 收不到 drag，
    // 实机表现为「满屏评论怎么划都不动」。这里把 modalListRect 一并登记。
    // 竖屏全屏画布页（弹层 + 歌词页 + 歌手页）整屏都归 HUD：这些页面铺满舞台、
    // 底下没有可交互的 3D 场景，指针再判给 Qt 只会「拖不动」。资料库页不在此列
    // —— 它的上半屏是唱片场景，必须留给 Qt 的直触手势。
    final bool wholeStagePage = portrait &&
        (panelModal ||
            (widget.modal.isEmpty &&
                (widget.state.phase == BasicPhase.lyrics ||
                    widget.aux?.artist != null)));
    final List<Rect> regions = portrait
        ? <Rect>[
            if (wholeStagePage) Rect.fromLTWH(0, 0, stage.width, stage.height),
            ...stageRegions,
            ?modalListRect,
          ]
        : <Rect>[for (final Rect rect in stageRegions) geometry.rectToLogical(rect)];
    return Stack(
      children: <Widget>[
        ?scene,
        Positioned.fill(
          child: CustomPaint(
            painter: HudStagePainter(
              envelope: envelope,
              ports: HudPainterPorts(
                text: widget.ports.draw,
                path: widget.ports.pathFor,
                image: widget.ports.imageFor,
              ),
              stage: stage,
            ),
          ),
        ),
        Positioned.fill(
          // 唯一一条指针消费路径：外层 [QtSceneRawPointerLayer] 在 down 时用 HUD
          // 自己的区域图（[basicHudRegionRects]，含列表行、android 触控余量与
          // 资料库列表页的 3D 直触区）定归属，内层 [_HudGestureRegion] 用同一份
          // regions 决定谁参与命中。于是每一条指针序列只有一个消费者：落在 HUD
          // 上＝整串归 HUD（场景不跟着动），落在别处＝整串归 Qt（HUD 不抢），
          // 中途不翻转。
          //
          // 资料库列表页的 3D 直触区归 HUD 之后，Qt 不再收到那里的直达 touch：
          // archive 的翻动由本页 _LibraryDragRecognizer 统一解释（竖直＝列表
          // 窗口，不切换所属列、不播放、不改队列），不再由 Qt 原生 pan 另解释。
          child: rawSceneRect == null
              ? _hudGestureLayer(frame, geometry, portrait, regions, dragDomain)
              : QtSceneRawPointerLayer(
                  sceneRect: rawSceneRect,
                  forwardAt: (Offset local) =>
                      !basicHudOwnsStagePoint(local, regions: regions),
                  child: _hudGestureLayer(frame, geometry, portrait, regions, dragDomain),
                ),
        ),
      ],
    );
  }

  /// HUD 的手势层：点选解析 + 曲目列拖动，只在 [regions] 内参与命中。
  ///
  /// 为什么不再用 `Positioned.fill` + translucent 的 GestureDetector：那会恒返回
  /// true，Qt 的 PlatformView 永远收不到 touch（唱片左右拖不动的机制原因）。
  ///
  /// [dragDomain] 决定「能否从这里起手拖动」：默认判据就是曲目列矩形；资料库
  /// 列表页由 build() 换成「曲目列 ∪ 3D 直触区（扣掉已有控件与播放条）」。拖动
  /// 识别器本身不动——条目单位、fractional update、结束 commit 全部复用。
  Widget _hudGestureLayer(
    BasicHudFrame frame,
    StageGeometry geometry,
    bool portrait,
    List<Rect> regions,
    LibraryDragDomain dragDomain,
  ) {
    return _HudGestureRegion(
      regions: regions,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // 竖屏手势层在 PortraitStage 的 Transform.scale 里，localPosition 已经是
        // 舞台坐标；而 HitLayer/StageGeometry 的入口约定是窗口逻辑坐标（唯一换算
        // 收在 geometry.toStage 里）。这里先 toLogical 再交给 _dispatch，横屏的
        // Stack 本来就是逻辑坐标，原样传入。92 少这一步，竖屏命中被除了两次 scale。
        onTapUp: (TapUpDetails details) => _dispatch(
          geometry,
          frame,
          portrait ? geometry.toLogical(details.localPosition) : details.localPosition,
          portrait: portrait,
        ),
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: <Type, GestureRecognizerFactory>{
            _LibraryDragRecognizer:
                GestureRecognizerFactoryWithHandlers<_LibraryDragRecognizer>(
              () => _LibraryDragRecognizer(debugOwner: this),
              (_LibraryDragRecognizer recognizer) {
                // 起手位置判据（只在 down 时问一次，随后整串手势归本识别器）：
                // 资料库列表页 = 曲目列 ∪ 3D 直触区（扣掉已有控件与播放条）。
                // 其它页面 = dragDomain 只有 listRect，与旧行为一致。
                recognizer.allows = (Offset local) => dragDomain.allows(local);
                recognizer.onStart = (DragStartDetails details) =>
                    _dragStarted(widget.state, details, portrait);
                recognizer.onUpdate = (DragUpdateDetails details) =>
                    _dragUpdated(geometry, portrait, details);
                recognizer.onEnd = (DragEndDetails details) =>
                    _dragEnded(details, recognizer.releaseStamp);
                // 被系统打断（onCancel）绝不起惯性：只落回最近一行。
                recognizer.onCancel = () => _dragEnded();
              },
            ),
          },
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  /// 这个弹层页的拖动是否走「弹层滚动」通道（`_modalDragStartScroll` + 动量），
  /// 而不是资料库的条目窗口（[_dragPosition]）。竖屏检索页是弹层滚动；
  /// **横屏检索页必须是条目/像素滚动**，否则 `_dragStarted` 只记
  /// `_modalDragStartScroll` 而不初始化 `_dragPosition`，横屏检索条根本拖不动。
  bool _modalScrolls(BasicViewState state, bool portrait) {
    // 竖屏歌词页：modal 为空、靠 phase 判定，不是弹层，但它是一整页可滚歌词
    // （Qt `ResponsiveLyrics.cpp` 的 `lyrics()` 分支）。漏掉这条会让歌词页
    // 落进资料库条目窗口通道，拖不动且会误改列表位置。
    if (portrait && widget.modal.isEmpty && state.phase == BasicPhase.lyrics) {
      return true;
    }
    final bool artistPage = widget.modal.isEmpty && (widget.aux?.artist != null);
    if (artistPage) {
      return true;
    }
    switch (widget.modal) {
      case 'comments':
      case 'album-info':
      case 'wiki':
      case 'discover':
      case 'saved':
      case 'provider':
        return true;
      // MV 版本表 / 歌单选择器：只有竖屏接了页面自报上界（见 `_portraitMvMaxScroll`
      // 与 `_portraitPickerMaxScroll`）；横屏仍走通用模态列表，不在此通道。
      case 'mv':
      case 'playlist-picker':
        return portrait;
      case 'search':
        return portrait;
      default:
        return false;
    }
  }

  void _dragStarted(BasicViewState state, DragStartDetails details, bool portrait) {
    if (widget.modal == 'queue') {
      // 竖屏队列页按**画布网格**滚动（Qt compact 的 `m_scroll`），起手接续上一帧
      // 实际用上的滚动量；横屏面板按整行滚动（Qt `queueOffset` 是行号），起手
      // 记住当前行号，位移在 [_dragUpdated] 里折算成行数回给宿主。
      if (portrait) {
        final double start = math.max(0.0, BasicHudFrame._portraitQueueScroll);
        setState(() {
          _abortScrollMomentum();
          _abortModalMomentum();
          _modalDragActive = true;
          _modalDragPixels = 0;
          _modalDragStartScroll = start;
          _modalScrollValue = start;
        });
        _seedModalSamples(start, details.sourceTimeStamp);
        return;
      }
      setState(() {
        _abortScrollMomentum();
        _abortModalMomentum();
        _modalDragActive = true;
          _modalDragPixels = 0;
        _modalDragStartOffset = widget.queueOffset;
        _modalScrollValue = widget.queueOffset.toDouble();
        _modalScrollMax = queue_modal
            .queueModalMaximumOffset(widget.state.queue.length)
            .toDouble();
      });
      _seedModalSamples(_modalScrollValue, details.sourceTimeStamp);
      return;
    }
    if (_modalScrolls(state, portrait)) {
      // 竖屏歌词页的起手值来自页面回存的**实际绘制位置**，不是 `widget.lyricsScroll`：
      // 跟随播放时那个值是 null，按 0 起手会让第一次按下就跳回开头
      // （Qt 的 `m_scroll = m_lyricScroll` 接管当前动画位置，见
      // ResponsiveHudLayout.cpp:436-441）。
      final bool lyricsPage =
          portrait && widget.modal.isEmpty && state.phase == BasicPhase.lyrics;
      final double start = lyricsPage
          ? math.max(0.0, BasicHudFrame._portraitLyricsScroll)
          : switch (widget.modal) {
              'album-info' => widget.albumInfoScroll,
              'wiki' => widget.wikiScroll,
              'discover' => widget.discoverScroll,
              // saved 页有三套几何（总览 / 喜欢列 / 歌单列 / lane≥2 的封面网格），
              // 封面网格的滚动量单独记账（`galleryScroll`），不能与行式列共用。
              'saved' => widget.savedLane >= 3 ? widget.galleryScroll : widget.savedScroll,
              'search' => widget.resultScroll,
              'provider' => widget.providerScroll,
              'mv' => widget.mvScroll,
              'playlist-picker' => widget.pickerScroll,
              _ => widget.modal.isEmpty && (widget.aux?.artist != null)
                  ? widget.artistScroll
                  : widget.commentsScroll,
            };
      setState(() {
        _abortScrollMomentum();
        _abortModalMomentum();
        _modalDragActive = true;
        _modalDragPixels = 0;
        _modalDragStartScroll = start;
        _modalScrollValue = start;
      });
      _seedModalSamples(start, details.sourceTimeStamp);
      return;
    }
    if (widget.modal == 'search') {
      // 横屏检索面板：从当前滚动量起手，不碰资料库窗口（[_dragPosition] 只是本次
      // 手势的临时像素位置，抬手即写回 [_searchScroll] 并清空）。
      setState(() {
        _abortScrollMomentum();
        _dragPosition = _searchScroll;
      });
      return;
    }
    // 索引 pending（worker 结果还没到）时整条资料库列表不可交互：起手位置没有
    // 语义（[BasicViewState.currentLaneItems] 恒空），起点回调会把 3D/原生层按
    // 旧代次的行号推一下。这里既不建窗口也不发起点位置——只把还在跑的动量停掉，
    // 手势随后被 `allows`/move/抬手三道闸全部吞掉。
    if (!state.laneIndexReady) {
      setState(_abortScrollMomentum);
      _dragPosition = null;
      return;
    }
    // 新手势立即接管：正在跑的滑行/吸行当场停下，并从**当前显示位置**起手（
    // 中途按住不会再跳回 state.listPosition）。
    final double start = _dragPosition ?? _windowOf(state);
    setState(() {
      _abortScrollMomentum();
      _dragPosition = start;
    });
    // Qt ArchiveDrag::start：只留一个起点采样，lastMotion 清空（还没位移）。
    _scrollSamples
      ..clear()
      ..add(_ScrollSample(_scrollMs(details.sourceTimeStamp), start));
    _scrollLastMotionMs = -1e100;
    _scrollLastDelta = 0;
    // 起点也发一次：3D/原生层从当前窗口接上，第一次 move 之前就不会跳。
    widget.onLibraryScrollUpdate?.call(start);
  }

  /// 当前滚动窗口（条目单位）：显式位置优先，其次跟随选中，与 painter 同一规则。
  static double _windowOf(BasicViewState state) {
    final double? explicit = state.listPosition;
    if (explicit != null) {
      return explicit;
    }
    // 窗口跟随语义 lane 的选中行（`selectedLaneIndex` 是 O(1) 身份索引的结果，
    // 只有 legacy 状态才回落扫描）。
    final List<BasicListItem> items = state.currentLaneItems;
    if (items.isEmpty) {
      return 0;
    }
    final int selected = !state.laneIndexReady
        ? 0
        : (state.selectedLaneIndex >= 0
            ? state.selectedLaneIndex.clamp(0, items.length - 1).toInt()
            : basicSelectedItemIndex(state, items));
    return selected.toDouble();
  }

  /// 竖屏发现页的内容总高（网格单位，估算）：拖动上界与绘制用同一套排法。
  ///
  /// 绘制侧（`paintPortraitDiscoverPage`）是 `tileRows * tileStride`，其中
  /// `tileStride = coverSize + 52`、`coverSize = max(72, cardWidth - 25)`、
  /// `cardWidth = (w - 40)/columns - 15`。这里按同一公式推一遍，避免上界与画面对不上
  /// （列数变了以后写死「196/两列」会把可拖范围高估一倍，拖出大片空白）。
  double _discoverContentHeight(StageGeometry geometry, bool portrait) {
    final int entries = widget.discover?.entries.length ?? 0;
    if (entries <= 0) {
      return 0;
    }
    final double gridWidth = portrait
        ? portraitGridWidth(
            _stageSize.width <= 0 ? 1080 : _stageSize.width,
            stageScale: geometry.stageScale <= 0 ? 1 : geometry.stageScale,
          )
        : _stageSize.width;
    final int columns = portraitDiscoverColumnsForWidth(gridWidth);
    final double tileStep = (gridWidth - 40) / columns;
    final double coverSize = math.max(72.0, tileStep - 15 - 25);
    final double tileStride = coverSize + 52;
    final double tileRows = (entries - 1 + columns - 1) / columns;
    // 页头 130 + 标题/标签 + 一排分类 chip，再叠瓦片总高；末尾留一点余量。
    return 130 + 190 + math.max(0.0, tileRows * tileStride) + 40;
  }

  /// 竖直页面里「1 个内容单位」等于多少个手势像素。
  ///
  /// 横屏：手势层在逻辑 dp 里，除以 `stageScale`。
  /// 竖屏：手势层已在 `Transform.scale` 内，delta 就是舞台 px，只除以 `unit`。
  double _stageUnitsPerGrid(StageGeometry geometry, bool portrait) {
    if (!portrait) {
      return geometry.stageScale <= 0 ? 1 : geometry.stageScale;
    }
    final double stage = geometry.stageScale <= 0 ? 0 : geometry.stageScale;
    return portraitUnit(
      _stageSize.width <= 0 ? 1080 : _stageSize.width,
      stageScale: stage,
    );
  }

  void _dragUpdated(
    StageGeometry geometry,
    bool portrait,
    DragUpdateDetails details,
  ) {
    // 竖屏歌词页：滚动量是画布网格，上界由页面回存（跟随态下也是真值），
    // 拖动即接管（宿主把非 null 的滚动量喂回页面，页面就不再自动居中）。
    if (portrait &&
        widget.modal.isEmpty &&
        widget.state.phase == BasicPhase.lyrics) {
      final double perGrid = _stageUnitsPerGrid(geometry, true);
      _modalDragPixels += details.delta.dy;
      final double max = math.max(0.0, BasicHudFrame._portraitLyricsMaxScroll);
      final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
          .clamp(0.0, max);
      _trackModal(next, max, details);
      widget.onLyricsScrollChanged?.call(next);
      return;
    }
    // 横屏发现页：面板内滚动量是**舞台 px**（`DiscoverCard` 的 scroll 直接用来
    // `translate(0, -scroll)`），所以这里 1:1 跟着手指走，不折网格。
    if (widget.modal == 'discover' && !portrait) {
      _modalDragPixels += details.delta.dy;
      final BasicDiscoverSnapshot page = widget.discover ?? BasicDiscoverSnapshot.empty;
      final DiscoverLayout panel = DiscoverCard.layout(
        discoverModalBounds(_stageSize.width <= 0 ? 1080 : _stageSize.width),
        page.entries.length,
      );
      final double max = panel.maximumScroll;
      final double next = (_modalDragStartScroll - _modalDragPixels).clamp(0.0, max);
      _trackModal(next, max, details);
      widget.onDiscoverScrollChanged?.call(next);
      return;
    }
    if (widget.modal == 'queue') {
      // 竖屏队列页的滚动量是**画布网格**（`portrait_pages_queue.dart` 的
      // `y = contentTop - resolvedScroll`），上界与起手都用页面自己回存的真值
      // （Qt `m_scroll` / `m_maximum`）。原先这里只认横屏的行号，竖屏长队列
      // 只能靠「当前行置顶」被动滚，用户拖不动。
      if (portrait) {
        final double perGrid = _stageUnitsPerGrid(geometry, true);
        _modalDragPixels += details.delta.dy;
        final double max = math.max(0.0, BasicHudFrame._portraitQueueMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onQueueScrollChanged?.call(next);
        return;
      }
      final double scale = geometry.stageScale <= 0 ? 1 : geometry.stageScale;
      // 行高 56 是舞台单位（queue_modal.dart:367 的 `y + 358 + row * 56`）。
      final double rowStage = 56.0 * scale;
      _modalDragPixels += details.delta.dy;
      // 队列的单位是**行号**：先把场内位置换成行（含小数），动量停稳时再四舍五入。
      final int maxRows = queue_modal.queueModalMaximumOffset(widget.state.queue.length);
      final double nextRows =
          (_modalDragStartOffset - _modalDragPixels / rowStage).clamp(0.0, maxRows.toDouble());
      _trackModal(nextRows, maxRows.toDouble(), details);
      final int rows = nextRows.round();
      if (rows != widget.queueOffset) {
        widget.onQueueOffsetChanged?.call(rows);
      }
      return;
    }
    if (widget.modal == 'comments') {
      final double scale = geometry.stageScale <= 0 ? 1 : geometry.stageScale;
      _modalDragPixels += details.delta.dy;
      if (portrait) {
        // 竖屏评论页的滚动量是**画布网格**（`portrait_pages_comments.dart` 的 y 走
        // `portraitCommentsContentTop - scroll`），上界用页面自己回存的
        // `PortraitCommentsLayout.maximumScroll`；拖动像素是舞台 px，只除以 unit。
        final double perGrid = _stageUnitsPerGrid(geometry, true);
        final double max = math.max(0.0, BasicHudFrame._portraitCommentsMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onCommentsScrollChanged?.call(next);
        return;
      }
      // 上界用上一帧画出来的内容总高现算（`cmtClampPanelScroll` 传无穷大即得上限），
      // 免得把「一屏放得下」的面板也拖出空白。
      final double max = math.max(
        0.0,
        comments_modal.cmtClampPanelScroll(
          double.infinity,
          BasicHudFrame._commentsContentBottom,
        ),
      );
      final double next =
          (_modalDragStartScroll - _modalDragPixels / scale).clamp(0.0, max);
      _trackModal(next, max, details);
      widget.onCommentsScrollChanged?.call(next);
      return;
    }
    if (widget.modal == 'album-info') {
      final double perGrid = _stageUnitsPerGrid(geometry, portrait);
      _modalDragPixels += details.delta.dy;
      // 竖屏用页面自报上界（见 `_portraitAlbumInfoMaxScroll`）：真实视口取决于
      // 封面卡 + 简介排完后的剩余高度。横屏仍用旧估法，横屏画布单位不同源。
      final int rows = widget.aux?.albumInfo?.songs.length ?? 0;
      final double max = portrait
          ? math.max(0.0, BasicHudFrame._portraitAlbumInfoMaxScroll)
          : math.max(0.0, rows * 68.0 - 420.0);
      final double next = (_modalDragStartScroll - _modalDragPixels / perGrid).clamp(0.0, max);
      _trackModal(next, max, details);
      widget.onAlbumInfoScrollChanged?.call(next);
      return;
    }
    final bool artistPage = widget.modal.isEmpty && (widget.aux?.artist != null);
    if (widget.modal == 'wiki' ||
        widget.modal == 'discover' ||
        widget.modal == 'saved' ||
        widget.modal == 'provider' ||
        // MV 版本表与歌单选择器只有竖屏稿接了「页面自报上界」；横屏这两个弹层
        // 走的是 Qt 桌面模态的通用列表分支，暂不接管，保持原来的行为。
        (widget.modal == 'mv' && portrait) ||
        (widget.modal == 'playlist-picker' && portrait) ||
        (widget.modal == 'search' && portrait) ||
        artistPage) {
      // 这些页面的滚动量以「画布网格」为单位（发现页 196 一卡、收藏/检索 68 一行、
      // 歌手页 68 一行），所以拖动像素要先折成网格：网格→舞台 px 走 unit，舞台 px→
      // 逻辑走 stageScale。原实现只除 stageScale，竖屏下滚动量被放大了 unit 倍
      final double perGrid = _stageUnitsPerGrid(geometry, portrait);
      _modalDragPixels += details.delta.dy;
      if (portrait && widget.modal == 'saved') {
        // 竖屏「我的音乐」三态（总览 / 喜欢列 / 歌单列）一律用页面自己回存的
        // 上界（`m_maximum = max(0, end - contentBottom)`，ResponsiveHudLayout.cpp:224）。
        // 原先这里按「行数 × 68 − stageHeight * 0.5」估：视口矮的小屏会算出 0
        // 而拖不动，视口高的大屏会算出远超内容的值而无限滑。
        final double max = math.max(0.0, BasicHudFrame._portraitSavedMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        // lane≥2 的封面网格有自己的滚动量（`galleryScroll`），写回不同的回调，
        // 否则切回行式列时会把网格的偏移当成行偏移。
        if (widget.savedLane >= 3) {
          widget.onGalleryScrollChanged?.call(next);
        } else {
          widget.onSavedScrollChanged?.call(next);
        }
        return;
      }
      if (portrait && widget.modal == 'playlist-picker') {
        // 歌单选择器是网格单位的长列表：上界由页面自报（视口要扣掉底部
        // 「＋ 创建歌单」操作带）。
        final double max = math.max(0.0, BasicHudFrame._portraitPickerMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onPickerScrollChanged?.call(next);
        return;
      }
      if (portrait && widget.modal == 'mv') {
        // MV 版本列表的滚动窗口是**条目号**（不是网格），所以像素要先按一行的
        // 舞台高度折成条目，再夹到页面自报的上界。
        final double rowStage = 68 * _stageUnitsPerGrid(geometry, true);
        final double max = math.max(0.0, BasicHudFrame._portraitMvMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / rowStage)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onMvScrollChanged?.call(next);
        return;
      }
      if (portrait && widget.modal == 'search') {
        // 竖屏检索页只滚结果列表（页头检索框/tab 不参与拖动），上界用页面自报值。
        final double max = math.max(0.0, BasicHudFrame._portraitResultMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onResultScrollChanged?.call(next);
        return;
      }
      if (portrait && widget.modal == 'discover') {
        // 发现页同样用页面自报上界（见 `_portraitDiscoverMaxScroll`）。
        final double max = math.max(0.0, BasicHudFrame._portraitDiscoverMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onDiscoverScrollChanged?.call(next);
        return;
      }
      if (portrait && artistPage) {
        // 歌手页同样用页面自报上界（见 `_portraitArtistMaxScroll`）。
        final double max = math.max(0.0, BasicHudFrame._portraitArtistMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onArtistScrollChanged?.call(next);
        return;
      }
      if (portrait && widget.modal == 'wiki') {
        // 百科正文上界用页面自报值（见 `_portraitWikiMaxScroll` 的注释）。
        final double max = math.max(0.0, BasicHudFrame._portraitWikiMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onWikiScrollChanged?.call(next);
        return;
      }
      if (portrait && widget.modal == 'provider') {
        // 竖屏音乐平台页同样用页面自报上界：ACCOUNT 段的高度取决于当前平台类型
        // （本地/塞壬/插件三种），按「平台数 × 64」估算会与真实渲染不符。
        final double max = math.max(0.0, BasicHudFrame._portraitProviderMaxScroll);
        final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
            .clamp(0.0, max);
        _trackModal(next, max, details);
        widget.onProviderScrollChanged?.call(next);
        return;
      }
      // 上界：内容总高 - 一屏（一屏按舞台高的 0.6/0.5 估，宁多给一点空白，
      // 也不要把最末一行永远锁在裁剪线外）。一屏是舞台 px，上界要折成网格。
      final double viewport = _stageSize.height * (widget.modal == 'wiki' ? 0.60 : 0.50);
      final double content = switch (widget.modal) {
        'wiki' => BasicHudFrame._wikiContentHeight(widget.aux?.wiki),
        // 拖动上界只是估法：一卡 196 高一排 + 页头 260，列数按当前页宽现算。
        'discover' => _discoverContentHeight(geometry, portrait),
        'search' => widget.state.searchTotal * 68.0 + 200.0,
        // 平台页只有竖屏排版（横屏没有 provider 弹层），竖屏已在上方提前返回；
        // 这里给 0 只为了让 switch 保持穷尽，不会产生滚动。
        'provider' => 0.0,
        // 横屏「我的音乐」仍沿用旧估法：横屏画布的单位是 `panel.height / 852`，
        // 与 `_stageUnitsPerGrid(geometry, false)` 的舞台折算不同源，页面回存的
        // 网格上界不能直接在这里用；竖屏已在上面分支提前返回。
        'saved' => widget.state.selectedLane == 2
            ? widget.state.localPlaylists.length * 68.0 + 120.0
            : widget.state.songs.length * 68.0 + 320.0,
        _ => (widget.aux?.artist?.tracks.length ?? 0) * 68.0,
      };
      // 一屏是舞台 px：竖屏折成网格（除以 unit）后再和网格内容高相减；横屏沿用旧口径。
      final double max = portrait
          ? math.max(0.0, content - viewport / perGrid)
          : math.max(0.0, content - viewport) / perGrid;
      final double next = (_modalDragStartScroll - _modalDragPixels / perGrid)
          .clamp(0.0, max);
      _trackModal(next, max, details);
      _emitModalScroll(next);
      return;
    }
    final double? current = _dragPosition;
    if (current == null) {
      return;
    }
    if (widget.modal == 'search') {
      final int rows = BasicHudFrame._portraitSearchRows(widget.state).length;
      final double scale = geometry.stageScale <= 0 ? 1 : geometry.stageScale;
      final double max = search_panel.searchPanelMaxScroll(_stageSize.width, rows);
      // 手指向下 = 内容下移 = 滚动量回退；像素单位（舞台），与绘制同源。
      final double next = current - details.delta.dy / scale;
      setState(() => _dragPosition = next < 0 ? 0 : (next > max ? max : next));
      return;
    }
    // 拖动途中索引翻代次（pending）：当场取消这条手势——清窗口、停动量、不发位置。
    // 之后同一串指针的 move 与抬手都走这道闸，绝不会补交落点。
    if (!widget.state.laneIndexReady) {
      if (_dragPosition != null) {
        setState(() {
          _abortScrollMomentum();
          _dragPosition = null;
        });
        _scrollSamples.clear();
      }
      return;
    }
    final int count = widget.state.currentLaneItems.length;
    if (count == 0) {
      return;
    }
    // 手指向下 = 内容下移 = 窗口回退到更小的条目号（Qt ruler 的 position 语义）。
    // 竖屏 compact 版行高是 48 网格单位（× unit 换成舞台单位）；横屏仍是 88。
    final double unit = portrait
        ? portraitRowHeight * portraitUnit(_stageSize.width <= 0 ? 1080 : _stageSize.width)
        : _rowStep * geometry.stageScale;
    final double next = current - details.delta.dy / unit;
    final double max = (count - 1).toDouble();
    final double clamped = next < 0 ? 0 : (next > max ? max : next);
    setState(() => _dragPosition = clamped);
    // 抬手速度采样：与 Qt ArchiveDrag::move 同一口径（事件毫秒时间戳、120ms 窗口、
    // 反向只留最后一个采样、最多 32 个）。测试里不给 timeStamp 时全部落在 0ms，
    // 跨度 <8ms 采不到速度 -> 保持「抬手即提交」的旧行为。
    _recordScrollSample(clamped, details.delta, details.sourceTimeStamp);
    // Q3 双向连续跟随：抬手前每个 move 都发一次连续条目位置。宿主把它投影到
    // 3D/原生层，并按 Qt observe 语义当帧进入最近一行（不进播放器、不改队列、
    // 不播报已选中）；落定与播报仍由 _dragEnded 的 onLibraryScroll 提交。
    widget.onLibraryScrollUpdate?.call(clamped);
  }

  /// 抬手（[details] 非空）或被系统打断（[details] 为空）后的收尾。
  ///
  /// 速度快于 [_scrollCoastStart] 才起惯性（滑行 + 吸行，落定提交一次整数行）；
  /// 低速或取消仍走既有语义——立刻提交抬手位置，由宿主四舍五入到最近一行。
  void _dragEnded([DragEndDetails? details, Duration? releaseStamp]) {
    // 弹层页：抬手后按采样速度起惯性（脱手逐渐减速停下），不是立刻停在原位。
    // 被系统打断（[details] 为空）不起惯性，只停在当前值。
    if (_modalDragActive) {
      final double velocity =
          details == null ? 0 : _modalVelocityAtRelease(releaseStamp);
      _modalDragPixels = 0;
      _modalDragActive = false;
      _modalLastMotionMs = -1e100;
      _modalLastDelta = 0;
      if (velocity.abs() < _scrollCoastStart) {
        _samplesClearModal();
        _emitModalScroll(_modalScrollValue);
        return;
      }
      _startModalMomentum(velocity);
      return;
    }
    final double? ended = _dragPosition;
    if (ended == null) {
      return;
    }
    if (widget.modal == 'search') {
      // 横屏检索列表只滚不选：不提交选中、不起惯性（Qt 的 search 列表没有吸行语义）。
      setState(() {
        _searchScroll = ended;
        _dragPosition = null;
      });
      _scrollSamples.clear();
      return;
    }
    // 计数源是语义 lane（[BasicViewState.currentLaneItems]）：pending 时为 0，
    // 于是这条收尾路径不会把一个旧代次的行号提交出去。
    final int count = widget.state.currentLaneItems.length;
    final double velocity =
        details == null ? 0 : _scrollVelocityAtRelease(releaseStamp);
    _scrollSamples.clear();
    _scrollLastMotionMs = -1e100;
    _scrollLastDelta = 0;
    if (!widget.state.laneIndexReady) {
      // 索引代次在拖动途中翻掉：当场收尾（清窗口、不发连续位置、不提交）。
      setState(() => _abortScrollMomentum());
      return;
    }
    if (count == 0 || velocity.abs() < _scrollCoastStart) {
      setState(() => _dragPosition = null);
      // 落点只**选中**：不播放、不换队列（Qt 的 archive 选中无播放副作用）。
      widget.onLibraryScroll?.call(ended);
      return;
    }
    _startScrollMomentum(ended, velocity, count);
  }

  static double _scrollMs(Duration? stamp) =>
      (stamp?.inMicroseconds ?? 0) / 1000;

  /// 弹层页动量：记录一次位移采样（与资料库同一窗口口径），并记住当前值/上界。
  void _trackModal(double value, double max, DragUpdateDetails details) {
    _modalScrollValue = value;
    _modalScrollMax = max;
    _recordModalSample(value, details.delta.dy, details.sourceTimeStamp);
  }

  /// 弹层页动量：把当前值按所属页面派发出去（wiki/discover/saved/search/歌手）。
  void _emitModalScroll(double value) {
    if (widget.geometry == null &&
        widget.modal.isEmpty &&
        widget.state.phase == BasicPhase.lyrics) {
      widget.onLyricsScrollChanged?.call(value);
      return;
    }
    switch (widget.modal) {
      case 'wiki':
        widget.onWikiScrollChanged?.call(value);
      case 'discover':
        widget.onDiscoverScrollChanged?.call(value);
      case 'saved':
        if (widget.savedLane >= 3) {
          widget.onGalleryScrollChanged?.call(value);
        } else {
          widget.onSavedScrollChanged?.call(value);
        }
      case 'search':
        widget.onResultScrollChanged?.call(value);
      case 'queue':
        // 竖屏是画布网格（页面自报真值），横屏面板才是行号（Qt `queueOffset`）。
        if (widget.geometry == null) {
          widget.onQueueScrollChanged?.call(value);
        } else {
          final int rows = value.round();
          if (rows != widget.queueOffset) {
            widget.onQueueOffsetChanged?.call(rows);
          }
        }
      case 'comments':
        widget.onCommentsScrollChanged?.call(value);
      case 'album-info':
        widget.onAlbumInfoScrollChanged?.call(value);
      case 'provider':
        widget.onProviderScrollChanged?.call(value);
      case 'mv':
        widget.onMvScrollChanged?.call(value);
      case 'playlist-picker':
        widget.onPickerScrollChanged?.call(value);
      default:
        if (widget.modal.isEmpty && widget.aux?.artist != null) {
          widget.onArtistScrollChanged?.call(value);
        }
    }
  }

  void _samplesClearModal() {
    _modalSamples.clear();
    _modalLastMotionMs = -1e100;
    _modalLastDelta = 0;
  }

  void _seedModalSamples(double value, Duration? stamp) {
    _modalSamples
      ..clear()
      ..add(_ScrollSample(_scrollMs(stamp), value));
    _modalLastMotionMs = -1e100;
    _modalLastDelta = 0;
  }

  void _recordModalSample(double value, double deltaDy, Duration? stamp) {
    final double now = _scrollMs(stamp);
    if (deltaDy != 0) {
      if (_modalLastDelta * deltaDy < 0 && _modalSamples.length > 1) {
        _modalSamples.removeRange(0, _modalSamples.length - 1);
      }
      _modalLastDelta = deltaDy;
      _modalLastMotionMs = now;
    }
    if (_modalSamples.isNotEmpty && _modalSamples.last.time == now) {
      _modalSamples[_modalSamples.length - 1] = _ScrollSample(now, value);
    } else {
      _modalSamples.add(_ScrollSample(now, value));
    }
    _modalSamples.removeWhere(
      (_ScrollSample sample) => now - sample.time > _scrollSampleWindowMs,
    );
    if (_modalSamples.length > _scrollSampleLimit) {
      _modalSamples.removeRange(0, _modalSamples.length - _scrollSampleLimit);
    }
  }

  double _modalVelocityAtRelease(Duration? stamp) {
    if (_modalSamples.isEmpty) {
      return 0;
    }
    final double now = _scrollMs(stamp);
    if (now - _modalLastMotionMs > _scrollMotionGapMs) {
      return 0;
    }
    final _ScrollSample first = _modalSamples.first;
    final _ScrollSample last = _modalSamples.last;
    final double span = last.time - first.time;
    if (span < _scrollMinSampleSpanMs) {
      return 0;
    }
    return (last.value - first.value) * (1000 / span);
  }

  /// 弹层页的松手惯性：够快才起滑行，慢速直接停在抬手位置。
  void _startModalMomentum(double velocity) {
    final double target =
        (_modalScrollValue + velocity / _scrollFriction)
            .clamp(0.0, math.max(0.0, _modalScrollMax));
    setState(() {
      _modalVelocity = velocity;
      _modalTarget = target;
      _modalCoasting = true;
      _modalAnimating = true;
    });
  }

  void _abortModalMomentum() {
    _modalAnimating = false;
    _modalCoasting = false;
    _modalVelocity = 0;
    _modalSamples.clear();
  }

  /// 一帧的弹层动量积分：与资料库同一套摩擦/吸行物理，但目标是连续标量（不吸整行）。
  void _stepModal(double dt) {
    double position = _modalScrollValue;
    double velocity = _modalVelocity;
    final double max = math.max(0.0, _modalScrollMax);
    bool settled = false;
    if (_modalCoasting) {
      final double decay = math.exp(-_scrollFriction * dt);
      position += velocity * (1 - decay) / _scrollFriction;
      velocity *= decay;
      if (velocity.abs() < _scrollCoastStop) {
        _modalTarget = (position + velocity / _scrollFriction)
            .clamp(0.0, max);
        _modalCoasting = false;
      }
    } else {
      final double delta = position - _modalTarget;
      final double impulse = velocity + _scrollSnapRate * delta;
      final double decay = math.exp(-_scrollSnapRate * dt);
      position = _modalTarget + (delta + impulse * dt) * decay;
      velocity = (velocity - _scrollSnapRate * impulse * dt) * decay;
      settled = (position - _modalTarget).abs() < _scrollPositionEpsilon &&
          velocity.abs() < _scrollVelocityEpsilon;
    }
    position = position < 0 ? 0 : (position > max ? max : position);
    _modalVelocity = velocity;
    _modalScrollValue = position;
    if (settled) {
      _finishModal();
      return;
    }
    setState(() {});
    _emitModalScroll(position);
  }

  void _finishModal() {
    final double position = _modalScrollValue;
    setState(() {
      _modalAnimating = false;
      _modalCoasting = false;
      _modalVelocity = 0;
    });
    _emitModalScroll(position);
    _modalSamples.clear();
  }


  /// Qt `ArchiveDrag::move` 的采样部分：毫秒时间戳 + 条目位置。
  void _recordScrollSample(double value, Offset delta, Duration? stamp) {
    final double now = _scrollMs(stamp);
    if (delta.dy != 0) {
      if (_scrollLastDelta * delta.dy < 0 && _scrollSamples.length > 1) {
        // 反向：丢掉旧窗口，只留最后一个采样重新估计释放速度。
        _scrollSamples.removeRange(0, _scrollSamples.length - 1);
      }
      _scrollLastDelta = delta.dy;
      _scrollLastMotionMs = now;
    }
    if (_scrollSamples.isNotEmpty && _scrollSamples.last.time == now) {
      _scrollSamples[_scrollSamples.length - 1] = _ScrollSample(now, value);
    } else {
      _scrollSamples.add(_ScrollSample(now, value));
    }
    _scrollSamples.removeWhere(
      (_ScrollSample sample) => now - sample.time > _scrollSampleWindowMs,
    );
    if (_scrollSamples.length > _scrollSampleLimit) {
      _scrollSamples.removeRange(0, _scrollSamples.length - _scrollSampleLimit);
    }
  }

  /// Qt `ArchiveDrag::releaseVelocity` 的行分量（行/秒）：抬手时已停手 >80ms 或者
  /// 采样跨度 <8ms 都算 0（采不到速度）。
  double _scrollVelocityAtRelease(Duration? stamp) {
    if (_scrollSamples.isEmpty) {
      return 0;
    }
    final double now = _scrollMs(stamp);
    if (now - _scrollLastMotionMs > _scrollMotionGapMs) {
      return 0;
    }
    final _ScrollSample first = _scrollSamples.first;
    final _ScrollSample last = _scrollSamples.last;
    final double span = last.time - first.time;
    if (span < _scrollMinSampleSpanMs) {
      return 0;
    }
    return (last.value - first.value) * (1000 / span);
  }

  /// Qt `ArchiveMomentum` 构造：目标 = floor(position + velocity/friction + 0.5)，
  /// 夹在 [0, count-1]；然后进入滑行（Coasting）阶段。
  void _startScrollMomentum(double position, double velocity, int count) {
    final double max = (count - 1).toDouble();
    double target =
        (position + velocity / _scrollFriction + 0.5).floorToDouble();
    target = target < 0 ? 0 : (target > max ? max : target);
    setState(() {
      _dragPosition = position;
      _scrollVelocity = velocity;
      _scrollTarget = target;
      _scrollCoasting = true;
      _scrollAnimating = true;
    });
  }

  /// 一帧的动量积分（Qt `ArchiveMomentum::step`）：滑行阶段按摩擦 2.4 衰减，速度跌
  /// 到 0.6 以下就用当时的预测位置定目标并转入吸行；吸行阶段用临界阻尼率为 10 的
  /// 弹簧逼近目标，位置与速度都进容差才停稳。全程只发 fractional 位置，停稳才提交。
  void _stepScroll(double dt) {
    // 惯性途中索引翻代次（pending）：滑行/吸行当场停下，且**不提交**落行——
    // pending 里的行号属于旧代次，提交出去会让 3D 跳到不存在的行。
    if (!widget.state.laneIndexReady) {
      _finishScroll(commit: false);
      return;
    }
    final int count = widget.state.currentLaneItems.length;
    if (count == 0) {
      // 条目被清空/消息窗口退化：直接收尾，不提交一个不存在的行。
      _finishScroll(commit: false);
      return;
    }
    final double max = (count - 1).toDouble();
    double position = _dragPosition ?? _scrollTarget;
    double velocity = _scrollVelocity;
    double target =
        _scrollTarget < 0 ? 0 : (_scrollTarget > max ? max : _scrollTarget);
    bool settled = false;
    if (_scrollCoasting) {
      final double decay = math.exp(-_scrollFriction * dt);
      position += velocity * (1 - decay) / _scrollFriction;
      velocity *= decay;
      if (velocity.abs() < _scrollCoastStop) {
        target = (position + velocity / _scrollFriction + 0.5).floorToDouble();
        target = target < 0 ? 0 : (target > max ? max : target);
        _scrollCoasting = false;
      }
    } else {
      // Qt SceneMotion::Spring::damp(target, 10, seconds) 的闭式解。
      final double delta = position - target;
      final double impulse = velocity + _scrollSnapRate * delta;
      final double decay = math.exp(-_scrollSnapRate * dt);
      position = target + (delta + impulse * dt) * decay;
      velocity = (velocity - _scrollSnapRate * impulse * dt) * decay;
      settled = (position - target).abs() < _scrollPositionEpsilon &&
          velocity.abs() < _scrollVelocityEpsilon;
    }
    position = position < 0 ? 0 : (position > max ? max : position);
    _scrollVelocity = velocity;
    _scrollTarget = target;
    if (settled) {
      _finishScroll();
      return;
    }
    if (position != _dragPosition) {
      setState(() => _dragPosition = position);
      widget.onLibraryScrollUpdate?.call(position);
    }
  }

  /// 停稳：清掉临时位置（重新跟随 state.listPosition）并只提交一次吸附行。
  void _finishScroll({bool commit = true}) {
    final double target = _scrollTarget;
    final bool hadPosition = _dragPosition != null;
    setState(() {
      _dragPosition = null;
      _scrollAnimating = false;
      _scrollCoasting = false;
      _scrollVelocity = 0;
    });
    _scrollSamples.clear();
    if (commit && hadPosition) {
      // 与 _dragEnded 同一条提交语义：只选中、不播放、不换队列。
      widget.onLibraryScroll?.call(target);
    }
  }

  /// 停掉在跑的动量（新手势接管时用）：保留 [_dragPosition] 作为新起手位置。
  void _abortScrollMomentum() {
    _scrollAnimating = false;
    _scrollCoasting = false;
    _scrollVelocity = 0;
  }

  /// Qt 左侧是 3D 容器区；这里挂的是 Qt 自己的场景层（同进程 QQuickView，
  /// platform view），非 Android 平台由 [QtSceneView] 自己给出可见说明。
  ///
  /// 挂载不以网络、选中 id 或歌词页为前提：首页（刚启动的空曲库）同样有场景。
  /// 曲库、播放与相机仍由 Qt 的 Engine 与场景层自己持有；这里只把**同一份**
  /// [BasicViewState] 与 HUD 的动作回调交给场景层（132R 的 QtSceneView 契约），
  /// 不另起第二套状态、也不用 song-key 重建视图。
  Widget _scene(
    BasicViewState state,
    StageGeometry geometry,
    Rect stageRect, {
    required bool portrait,
  }) {
    // 竖屏的 Stack 已在 stage 单位内（PortraitStage 的 Transform.scale）；
    // 横屏的 Stack 是逻辑像素：同一条 stage 矩形只换算一次，绝不双 scale。
    final Rect rect = portrait ? stageRect : geometry.rectToLogical(stageRect);
    return Positioned.fromRect(
      rect: rect,
      child: QtSceneView(
        key: widget.sceneKey,
        state: state,
        settings: widget.sceneSettings,
        onAction: widget.onAction,
        onCreated: widget.onSceneCreated,
      ),
    );
  }

  /// 横屏播放条「歌词 / 点击进入详情」的兜底（见 [BasicHudFrame] 调用点注释）。
  ///
  /// 宿主已支持的动作：`player:lyrics`（打开歌词页）、`player:lyrics-follow`
  /// （回到当前句）、`music:index:%3Ci%3E`（只选中当前行并进详情）。这里不改动作词表、
  /// 不自己开页面，只保证每一次点击都有宿主认得的落点。
  void _dispatchLandscapeLyrics() {
    final BasicViewState state = widget.state;
    if (state.phase == BasicPhase.lyrics) {
      // 已经在歌词页：相位没有再可切的，改发「回到当前句」，点下去看得见滚动。
      widget.onAction('player:lyrics-follow');
      return;
    }
    if (state.song == null) {
      final int row = _playingRowIndex(state);
      if (row >= 0) {
        // `music:index:<i>` 是宿主的"只选中 + 进详情"（basic_app `_selectAt` →
        // `controller.selectLibraryRow`，整条路径同步，返回时 `_song` 已写好），
        // 所以同一帧里随后发 `player:lyrics` 不会再被 `_song == null` 挡掉。
        widget.onAction('music:index:$row');
      }
    }
    widget.onAction('player:lyrics');
  }

  /// 在播曲目在当前可见列表里的行下标（落不到就 -1：远端检索行不在本地 lane 里）。
  int _playingRowIndex(BasicViewState state) {
    final SirenSong? track = state.playingTrack;
    if (track == null) {
      return -1;
    }
    // 在播行必须在**当前代次**的 lane 里找：pending 时整列不可见，返回 -1
    // 让调用方走「先选中再发动作」的分支，而不是命中一个旧代次的行号。
    final List<BasicListItem> items = state.currentLaneItems;
    for (int index = 0; index < items.length; index++) {
      if (items[index].kind == 'song' && items[index].id == track.id) {
        return index;
      }
    }
    return -1;
  }

  void _dispatch(
    StageGeometry geometry,
    BasicHudFrame frame,
    Offset logical, {
    required bool portrait,
  }) {
    final HitLayer layer = HitLayer(
      geometry: geometry,
      android: defaultTargetPlatform == TargetPlatform.android,
    );
    // 输入框优先：HUD 的框与输入层命中面不一定重合，点框里弹不出键盘时由宿主兜底。
    final Offset stagePoint = geometry.toStage(logical);
    // 只有文本输入框才由这条路径抢走命中：`fields` 里还登记着 `playerBounds`
    // （整条播放条的指针归属矩形）之类非文本框，一起吞会让底栏、播放条全部失灵。
    for (final MapEntry<String, Rect> field in frame.fields.entries) {
      if (!_textFieldNames.contains(field.key) || !field.value.contains(stagePoint)) {
        continue;
      }
      widget.onFieldTap?.call(field.key);
      return;
    }
    final HudHit? hit = layer.hitAt(frame.hits, logical);
    if (hit == null) {
      return;
    }
    // Tab Mode 由 surface 自己持有（Qt 里是 NativeHud::trackListMode 的成员，
    // 不是控制器动作）：在这里翻转并消费掉，不再向上转发给 basic_app——
    // 否则宿主没有这个动作的处理器，Tab 键/按钮就是空点。
    if (hit.action == 'archive:tab-mode') {
      _toggleTrackListMode();
      return;
    }
    // 横屏播放条的「歌词」与「点击进入详情」两个热区都发 `player:lyrics`
    // （Qt `PlayerBar.cpp:167-169` 的歌名区命中与 `:201-206` 的词键，
    // Qt 桌面端没有 `player:detail`——那个动作只在竖屏 `ResponsiveHudLayout.cpp:340`），
    // 所以要修的不是动作串，而是宿主 `openLyrics` 的两个**静默前提**：
    //   1. controller 必须有当前曲目（`siren_controller.dart:1948` `_song == null` 直接
    //      返回）。横屏在资料库里把选中行落到专辑/文件夹列时 controller 会清掉 `_song`
    //      （`siren_controller.dart:1916`），纵使还有曲目在播，点歌词也是空点；
    //   2. 相位已经是歌词页时 `openLyrics` 同样什么都不做，再点一次没有任何反馈。
    // 这里补 HUD 侧的兜底，只用宿主已支持的动作：
    //   * `_song` 为空时先把在播曲目落成当前行（`music:index:i` = 只选中 + 进详情，
    //     宿主 `_selectAt` → `controller.selectLibraryRow` 同步写完状态），
    //     紧随其后的 `player:lyrics` 就一定能拿到曲目；
    //   * 已经在歌词页时改发 `player:lyrics-follow`（Qt 歌词面板的「回到当前句」），
    //     让这一下点击有看得见的结果（列表滚回当前句）。
    if (!portrait && hit.action == 'player:lyrics') {
      _dispatchLandscapeLyrics();
      return;
    }
    final bool seek = hit.action.startsWith('player:seek-fraction:');
    final bool volume = hit.action.startsWith('player:volume-fraction:');
    if (seek || volume) {
      final String? action = HitLayer.playerFractionAction(
        control: seek ? 'seek' : 'volume',
        x: stagePoint.dx - hit.x,
        width: hit.width,
      );
      if (action != null) {
        if (volume) {
          // 滑轨位置落到本地状态：宿主那侧同时会收到同一个 fraction
          // （`player:volume-fraction:<f>` → controller.setVolumeFraction）。
          final double? fraction =
              double.tryParse(action.substring('player:volume-fraction:'.length));
          if (fraction != null && fraction.isFinite) {
            setState(() => _volume = fraction.clamp(0.0, 1.0));
          }
        }
        widget.onAction(action);
        return;
      }
    }
    widget.onAction(hit.action);
  }
}

/// HUD 里会登记成文本输入框的 `field` 名字（`PortraitCanvas.field`）。
const Set<String> _textFieldNames = <String>{
  'search',
  'input',
  'account',
  'phone',
  'captcha',
  'code',
  'settingEdit',
  'setting-edit',
};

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

/// 已排到 post-frame、还没执行的一次相邻行预热。
///
/// 回调借用的是**这一帧**的 key 快照与页面身份；执行时只有「还是同一页」才派发，
/// 切页/dispose 之后直接丢弃，旧任务不会污染新页面的封面队列。
class _PendingPrefetch {
  const _PendingPrefetch({required this.identity, required this.keys});

  /// 发起这一帧的页面身份（页 + tab/lane + 列数）。
  final String identity;

  /// 这一帧固化下来的相邻行封面 key。
  final Set<String> keys;
}

/// 列表行拖动的一次速度采样（Qt `SceneMotion::ArchiveDrag::Sample`）：毫秒时间戳
/// 与条目单位的滚动位置。只用于抬手速度估计，不参与绘制、命中或选择。
class _ScrollSample {
  const _ScrollSample(this.time, this.value);

  final double time;
  final double value;
}

/// 横屏发现页弹层（Qt `NativeHudDiscover` + `NativeHudModal`）。
///
/// 只做两件事：全舞台遮罩（Qt `NativeHudModal.cpp:163` 非检索弹层先铺一层暗罩），
/// 以及把 [BasicDiscoverSnapshot] 折成 [DiscoverModel] 交给 [DiscoverCard] 画。
/// 面板内的几何、配色、截断、命中全部由 `discover_card.dart` 负责，本函数不复制。
void _paintDiscoverPanel(
  _HudSink sink,
  BasicGlyphPorts ports,
  double width,
  double height,
  bool dark,
  BasicDiscoverSnapshot? snapshot,
  double scroll, {
  /// 相邻行预热方向（-1/0/1）；0 = 不动，不报任何 key。
  int scrollDirection = 0,
  /// 收集相邻行封面 key 的回调；null = 不预热。
  void Function(String key)? onPrefetchImage,
}) {
  final BasicDiscoverSnapshot page = snapshot ?? BasicDiscoverSnapshot.empty;
  final Rect bounds = discoverModalBounds(width);
  // 遮罩：Qt 桌面端 0.42 黑，横屏点「发现音乐」后底下的资料库仍在原处。
  hudFill(sink, const <Object?>[0.0, 0.0, 0.0, 0.42], 0, 0, width, height);
  final int total = page.entries.length;
  final DiscoverLayout geometry = DiscoverCard.layout(bounds, total);
  final double offset = scroll.clamp(0.0, geometry.maximumScroll).toDouble();
  final List<DiscoverEntry> entries = <DiscoverEntry>[];
  for (final int index in DiscoverCard.visibleIndices(bounds, total, offset)) {
    if (index < 0 || index >= total) {
      continue;
    }
    final PortraitDiscoverEntry entry = page.entries[index];
    entries.add(DiscoverEntry(
      title: entry.title,
      artist: entry.artist,
      kind: entry.kind,
      image: entry.image,
      index: index,
    ));
  }
  DiscoverCard.paint(
    DiscoverModel(
      bounds: bounds,
      dark: dark,
      tab: page.tab,
      status: page.status,
      loading: page.loadingMore,
      more: page.more,
      tabs: _discoverChoices(page.tabs),
      tools: _discoverChoices(page.tools),
      categories: _discoverChoices(page.categories),
      entries: entries,
      scroll: offset,
      categoryPicker: page.categoryPicker,
      loadedCount: total,
    ),
    _DiscoverCanvas(sink, ports, dark),
  );
  // 相邻行预热：横屏面板的分页几何（特殊卡 + 五列常规行）由 DiscoverCard 自己算，
  // 这里只把「可见行之外的那一行」的封面 key 报给宿主，不画、不发命令。
  if (scrollDirection != 0 && onPrefetchImage != null) {
    final Set<String> seen = <String>{};
    for (final int index
        in DiscoverCard.adjacentIndices(bounds, total, offset, scrollDirection)) {
      if (index < 0 || index >= total) {
        continue;
      }
      final String key = page.entries[index].image;
      if (key.isNotEmpty && seen.add(key)) {
        onPrefetchImage(key);
      }
    }
  }
}

List<DiscoverChoice> _discoverChoices(List<PortraitDiscoverChip> chips) {
  return <DiscoverChoice>[
    for (final PortraitDiscoverChip chip in chips)
      DiscoverChoice(label: chip.label, action: chip.action, selected: chip.selected),
  ];
}

/// 把 [DiscoverCanvas] 接到 HUD 命令流：所有几何原样落 op，命中原样落 hit，
/// 所以绘制与点击共用同一份坐标（Qt 的 `NativeHud::fill/text/hit/op` 语义）。
class _DiscoverCanvas implements DiscoverCanvas {
  _DiscoverCanvas(this.sink, this.ports, this.dark);

  final _HudSink sink;
  final BasicGlyphPorts ports;
  final bool dark;

  List<Object?> _color(List<double> value) => <Object?>[for (final double v in value) v];

  @override
  void fill(double x, double y, double width, double height, List<double> color) =>
      hudFill(sink, _color(color), x, y, width, height, dark: dark);

  @override
  void text(String value, double x, double y, double size, String weight, List<double> color) =>
      hudText(sink, value, x, y, size, weight: weight, color: _color(color), dark: dark);

  @override
  String fit(String value, double size, double available, String weight) =>
      ports.fit(value, size, available, weight);

  @override
  List<String> wrap(String value, double width, double size, String weight) =>
      ports.wrap(value, width, size, weight);

  @override
  void hit(double x, double y, double width, double height, String action, String label) =>
      hudHitRegion(sink, x, y, width, height, action, label);

  @override
  void image(String key, double x, double y, double width, double height) {
    if (key.isEmpty) {
      return;
    }
    sink.op(<Object?>['image', key, x, y, width, height]);
  }

  @override
  void circle(double cx, double cy, double radius, List<double> color) =>
      sink.op(<Object?>['ellipse', _color(color), cx - radius, cy - radius, radius * 2, radius * 2]);

  @override
  double measure(String value, double size, String weight) => ports.glyphWidth(value, size, weight);

  @override
  void command(List<Object?> command) => sink.op(command);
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

/// `queue_modal.QueueModalGlyphs` 适配：队列卡片只量宽度（Qt Canvas::fit）。
class _CommentPanelGlyphs implements comments_modal.CommentPanelGlyphs {
  const _CommentPanelGlyphs(this.ports);

  final BasicGlyphPorts ports;

  @override
  double width(String value, double size, String weight) => ports.width(value, size, weight);

  @override
  List<String> wrap(String value, double limit, double size, String weight) =>
      ports.wrap(value, limit, size, weight);
}

class _QueueModalGlyphs implements queue_modal.QueueModalGlyphs {
  const _QueueModalGlyphs(this.ports);

  final BasicGlyphPorts ports;

  @override
  double width(String value, double size, String weight) =>
      ports.width(value, size, weight);
}
