/// BASIC-89 lane A：Siren 基本版的唯一业务 authority（导航 / 播放队列 / 歌词跟随）。
///
/// 分工（冻结契约 v1）：
///  - 本文件是**唯一**持有播放队列与当前曲的地方；UI 只读 [state]、只调这里的方法。
///  - 播放进度**只**来自 lane B 的 BasicAudioPort（android.media.MediaPlayer 的真实读数）：
///    经由 MusicPlayer.state 的 position/duration 进入 [state]；本文件从不 position += dt。
///  - 播放传输状态机复用 lib/domain/player/music_player.dart（MusicPlayer::tick 的移植），
///    这里只提供三个端口实现：MediaHostPort / PreferencePort / PlaybackEnginePort。
///  - 歌词复用 lib/domain/lyrics/lyrics_controller.dart 的 index 语义（upper_bound + offset），
///    位置同样只吃 native 读数。
///  - seekToFraction 只有两步：把比例命令下发 native（MusicPlayer.seek → mediaControl('seek')），
///    再用「native 已报的真实时长 × 比例」调一次 lyrics.sync 立即重算活动行；
///    绝不在本地先把 position 改成目标值，进度只认 native 回报（BASIC-89 协调者 seq5 裁决 3b）。
///  - ticker 只在 boot() 启动一次（Timer.periodic 100ms），dispose() 必 cancel；
///    _pump 在 _lyrics 尚未创建时（LyricsController.create 是异步的）只跑 MusicPlayer.tick，
///    不碰歌词控制器，因此不会空引用（裁决 3a）。
///
/// 真值来源（只读）：
///  - Qt/src/MusicSiren.cpp:36-88（曲库读取 / 失败文案 / generation）、:100-124（本地搜索匹配）、
///    :181-183（'找到 N 条结果' / '没有匹配的音乐'）、:195（'塞壬唱片曲库尚未加载'）、
///    :242（'已打开：…'）。
///  - Qt/src/MusicLibrary.cpp:339（'读取失败：'）。
///  - Qt/src/MusicPlayer.cpp:289（'正在准备：'）、:429（'正在播放：'）、:591-613（playbackStarted）、
///    :617-628（fail）。
///  - Qt/src/AudioPlayer.cpp:430-443（mediaState 键集，position/duration 为毫秒）。
///  - MusicBridge/client/siren.mjs:482-495（播放前 fresh 读直链 / '塞壬唱片未提供可播放音源'）、
///    :497-513（歌词文本与 1e6 上限）。
///  - Qt/src/LyricsController.cpp:281（'暂无歌词'）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/lyrics/lyrics_controller.dart';
import '../domain/player/music_player.dart';
import 'basic_models.dart';
import 'platform_playback.dart';
import 'siren_repository.dart';

/// 曲库读取中的状态文案（Qt/src/MusicSiren.cpp:50）。
const String sirenCatalogLoadingStatus = '正在读取塞壬唱片曲库…';

/// 曲库读取失败的前缀（Qt/src/MusicSiren.cpp:63）。
const String sirenCatalogFailurePrefix = '塞壬唱片曲库读取失败：';

/// 曲库已加载的状态文案前缀（Qt/src/MusicSiren.cpp:78-79）。
const String sirenCatalogLoadedPrefix = '已加载塞壬唱片曲库：';

/// 曲库尚未加载的状态文案（Qt/src/MusicSiren.cpp:195）。
const String sirenLibraryUnloadedStatus = '塞壬唱片曲库尚未加载';

/// 详情读取失败的前缀（Qt/src/MusicLibrary.cpp:339）。
const String sirenDetailFailurePrefix = '读取失败：';

/// 详情读取中的状态文案（Qt/src/MusicLibrary.cpp:138 的 '正在读取…请稍候…' 模板，列名取'专辑'）。
const String sirenAlbumLoadingStatus = '正在读取专辑，请稍候…';

/// 上游没有可播放音源时的文案（MusicBridge/client/siren.mjs:485）。
const String sirenNoSourceMessage = '塞壬唱片未提供可播放音源';

/// 无歌词时的文案（Qt/src/LyricsController.cpp:281）。
const String sirenEmptyLyricsMessage = '暂无歌词';

/// 歌词时间轴最多接受的行数（lib/domain/lyrics/lyrics_timeline.dart 的
/// validLyricsDocument 上限 5000；超出部分不参与时间轴）。
const int sirenMaxLyricLines = 5000;

/// 「全部歌曲」虚拟目录的 id / key / 标题（Qt/src/MusicSiren.cpp:211-218）。
const String sirenAllSongsId = 'siren-all';
const String sirenAllSongsKey = 'siren:playlist:all';
const String sirenAllSongsTitle = '全部歌曲';

/// 「全部歌曲」目录的描述（Qt/src/MusicSiren.cpp:218）。
const String sirenAllSongsDescription = '塞壬唱片全部歌曲';

/// 打开目录/详情后的状态文案前缀（Qt/src/MusicSiren.cpp:242、MusicDirectory.cpp:445）。
const String sirenOpenedPrefix = '已打开：';

/// 返回上一级的状态文案前缀（Qt/src/MusicDirectory.cpp:447）。
const String sirenReturnedPrefix = '已返回：';

/// provider 的显示名（Qt/src/MusicApi.cpp:16-17 的 providerName()：siren → '塞壬唱片'）。
const String sirenProviderLabel = '塞壬唱片';

/// Siren 基本版的单一 authority。
///
/// 构造注入 lane B 的 [BasicAudioPort]；[repository] 可注入（测试/替换 baseUri），
/// [dark] 只影响 [state].dark（基础版不做主题切换）。
class BasicController extends ChangeNotifier {
  BasicController({
    required BasicAudioPort audio,
    SirenRepository? repository,
    bool dark = true,
  })  : _audio = audio,
        _repository = repository ?? SirenRepository(),
        _ownsRepository = repository == null,
        _dark = dark {
    _state = BasicViewState(dark: dark);
    _player = MusicPlayer(
      media: _BasicMediaHost(this),
      preferences: _MemoryPreferences(),
      engine: _BasicPlaybackEngine(this),
      provider: _providerName,
    );
    _player.addListener(_onPlayerChanged);
    _audio.addListener(_onAudioStateChanged);
  }

  static String _providerName() => sirenProvider;

  final BasicAudioPort _audio;
  final SirenRepository _repository;
  final bool _ownsRepository;
  final bool _dark;

  late final MusicPlayer _player;
  late BasicViewState _state;

  Future<LyricsController>? _lyricsFuture;
  LyricsController? _lyrics;
  BasicLyricsDocument _lyricDoc = BasicLyricsDocument.empty;

  /// [_lyricDoc] 所属曲目的键（LyricsController.trackKey 原文；空串 = 当前没有
  /// 可以当作「正在播放曲目的歌词」发布的文档）。
  String _lyricTrackKey = '';

  /// 上一次 [_alignLyricsToPlayer] 观察到的 MusicPlayer::current 键（唯一写者
  /// _alignLyricsToPlayer，唯一读者也在那里）：播放器换曲的同步回调里用它判定
  /// 上一首的歌词文档必须立刻失效（Qt MusicPlayer::play 在 emit 之前同步
  /// lyrics.clear()，Qt/src/MusicPlayer.cpp:282-290）。
  ///
  /// 它只跟随 MusicPlayer::current 的跳变；play 先改队列（队列变更经
  /// queue.addListener(_emit) 同步发布）再换 current，所以那几次「current 还没变、
  /// 投影标题已经变」的发布它看不见——那种窗口由 _publish 的投影身份条件兜住。
  String _playerTrackKey = '';

  Timer? _ticker;
  final Stopwatch _clock = Stopwatch();

  List<SirenSong> _catalogSongs = const <SirenSong>[];
  List<SirenAlbum> _catalogAlbums = const <SirenAlbum>[];
  Map<String, SirenSong> _songById = <String, SirenSong>{};

  BasicPhase _phase = BasicPhase.boot;
  bool _loading = false;
  String _error = '';
  String _status = sirenCatalogLoadingStatus;
  String _query = '';
  SirenAlbum? _album;

  /// 已打开的虚拟目录（null = 资料库根；Qt MusicLibrary::directory 的收窄投影）。
  BasicDirectory? _directory;

  /// 目录资料卡是否在显示（Qt MusicDirectory 的 directoryInfo）。
  bool _directoryInfo = false;
  SirenSong? _song;
  BasicPhase? _phaseBeforeLyrics;
  bool _catalogLoaded = false;
  bool _booted = false;
  bool _disposed = false;

  /// 曲库 / 详情 / 播放三类异步的世代号；迟到响应整份丢弃
  /// （Qt 用 MusicApi::send 的 valid(generation) 做同一件事，Qt/src/MusicApi.cpp:98-100）。
  /// 选曲不在这三类里：selectSong 不发任何请求，也就没有可迟到的选择回包（见下）。
  int _catalogGeneration = 0;
  int _detailGeneration = 0;
  int _activeGeneration = 0;

  // 这里原本有一个只在 8 处自增、无人读取的 _songGeneration（116 报告的缺陷 2）。
  // 它对应 Qt 的 m_selectionGeneration：choose() 先自增、发起网络详情，迟到回包
  // 再用 alive(token, &m_selectionGeneration)（Qt/src/MusicLibrary.cpp:326-328）
  // 决定要不要把 current = value（:365）。本 lane 的 selectSong 不发起详情请求
  // （只有身份登记 + 目录高亮，见下面的 selectSong），没有「可迟到的选择回包」可
  // 丢弃，所以不设选择世代号：详情只能按 id 落到它自己那一行（_rememberDetail 里的
  // `_song?.id == detail.id`），播放链路的迟到回包由 _activeGeneration 丢弃
  // （_startPlayback 开头与详情 await 之后的两次检查）。别再引入只增不读的计数器。

  /// 播放器当前曲目 id 的上次观测值。选曲与播放是两条状态（Qt 的
  /// MusicLibrary::current vs MusicPlayer::current）：只有播放器真的换了曲目
  /// 才把选择跟随过去，普通 tick/暂停/seek 不会覆盖用户刚选中的歌。
  String _playingSongId = '';

  /// native 的 completed 上升沿计数（Qt AudioPlayer 的 ended 序号语义）。
  int _endedSerial = 0;
  bool _completedSeen = false;

  /// 界面唯一可读的状态快照。
  BasicViewState get state => _state;

  /// 启动：加载真实曲库并开始 0.1s 轮询（Qt 的 poll 等价物）。
  Future<void> boot() async {
    if (_booted || _disposed) {
      return;
    }
    _booted = true;
    _phase = BasicPhase.boot;
    _loading = true;
    _error = '';
    _status = sirenCatalogLoadingStatus;
    _publish();
    _startTicker();
    // 预热歌词偏好（异步端口），失败不影响曲库。
    unawaited(_ensureLyrics());
    await _loadCatalog();
  }

  /// 失败重试：曲库没加载过就重读曲库；否则重开当前详情页（Qt 的 retry 语义）。
  Future<void> retry() async {
    if (_disposed) {
      return;
    }
    if (!_catalogLoaded) {
      _phase = BasicPhase.boot;
      await _loadCatalog();
      return;
    }
    if (_phase == BasicPhase.detail) {
      final SirenAlbum? album = _album;
      if (album != null) {
        await openAlbum(album);
        return;
      }
      final SirenSong? song = _song;
      if (song != null) {
        await openSong(song);
        return;
      }
    }
    await _loadCatalog();
  }

  /// 曲库页搜索（Qt/src/MusicSiren.cpp:100-124 的匹配字段、:181-183 的结果文案）。
  Future<void> setQuery(String value) async {
    if (_disposed) {
      return;
    }
    if (_directory != null) {
      // Qt/src/MusicSiren.cpp:184-188：每次搜索结束都 showSource(0) → leaveDirectory(false)
      // （Qt MusicLibrary.cpp:556-570 无条件离目录）。目录打开时先回资料库根，关键词再作用于
      // 完整曲库（目录本身不参与过滤）；即使关键词没变也不能留在目录里——否则下面的
      // '已加载…N 首 / M 张专辑' 文案会与仍在显示的目录列表自相矛盾。
      _leaveDirectory(restore: false);
    }
    _query = value;
    _error = '';
    if (!_catalogLoaded) {
      if (!_loading) {
        _status = sirenLibraryUnloadedStatus;
      }
      _publish();
      return;
    }
    final int count = _visibleSongs().length + _visibleAlbums().length;
    if (value.trim().isEmpty) {
      _status = _catalogLoadedStatus();
    } else if (count == 0) {
      _status = '没有匹配的音乐';
    } else {
      _status = '找到 $count 条结果';
    }
    _publish();
  }

  /// 打开专辑详情：GET /api/album/<id>/detail（siren.mjs:298-307）。
  Future<void> openAlbum(SirenAlbum album) async {
    if (_disposed) {
      return;
    }
    final int generation = ++_detailGeneration;
    _album = album;
    // 打开专辑即离开目录资料卡：否则 back() 会先按 directoryInfo 回目录，而不是回资料库。
    _directoryInfo = false;
    _phase = BasicPhase.detail;
    _loading = true;
    _error = '';
    _status = sirenAlbumLoadingStatus;
    _publish();
    try {
      final SirenAlbum detailed = await _repository.albumDetail(album);
      if (generation != _detailGeneration) {
        // 迟到的专辑详情：整份丢弃，loading 保持（Qt 的 valid 失败分支根本不进 callback）。
        return;
      }
      _album = detailed;
      for (final SirenSong song in detailed.songs) {
        _songById[song.id] = song;
      }
      _loading = false;
      _status = '已打开：${detailed.name}';
    } on Object catch (error) {
      if (generation != _detailGeneration) {
        return;
      }
      _loading = false;
      _error = _messageOf(error);
      _status = sirenDetailFailurePrefix + _error;
    }
    _publish();
  }

  /// 选中一首歌（Qt/src/MusicLibrary.cpp:282-394 `choose()`）：只登记身份、
  /// 进入详情并同步目录高亮，**不播放**。
  ///
  /// 与 Qt 一致：choose 不碰播放器——不取直链、不 prepare、不替换队列、
  /// 不调用 play。Qt 的 choose 只在详情读取成功且原 status 为“正在读取链接…”时
  /// 改写为“已读取：标题”，详情失败时改写为“读取失败：错误”
  /// （Qt/src/MusicLibrary.cpp:339 / :373-374）；基础版 selectSong 不发起详情读取，
  /// 因此这两种文案都不会出现，状态栏保持原样。
  /// 正在播放的歌继续播放；选择身份由 [_song] 独占，播放器换曲才跟随
  /// （[_syncSongFromPlayer] 只在曲目 id 真的变化时生效）。
  Future<void> selectSong(SirenSong song) async {
    if (_disposed) {
      return;
    }
    _song = song;
    _syncDirectoryIndex(song);
    // 任何显式选择都离开目录资料卡（Qt 只有 selectDirectory 会显式清 directoryInfo；
    // 基础版把卡片当一层临时详情页，选择/播放必须回到自己的目标页）。
    _directoryInfo = false;
    _phase = BasicPhase.detail;
    _loading = false;
    _error = '';
    _publish();
  }

  /// 显式播放一首歌（Qt/src/MusicLibrary.cpp:943-957 `play(byUser=true)`）：
  /// 用当前上下文队列替换播放队列，再由 [_startPlayback] fresh 读详情后 prepare/play。
  ///
  /// 不在这里缓存 sourceUrl（带时效签名，siren.mjs:293-296）：每次播放都走一次
  /// /api/song/<id>，与 Qt MusicPlayer::prepare 的行为一致。
  Future<void> playSong(SirenSong song) async {
    if (_disposed) {
      return;
    }
    _song = song;
    _syncDirectoryIndex(song);
    _directoryInfo = false;
    _phase = BasicPhase.detail;
    _loading = false;
    _error = '';
    _status = '正在准备：${song.title}';
    final List<SirenSong> source = _queueFor(song);
    final int index = source.indexWhere((SirenSong item) => item.id == song.id);
    _publish();
    _player.play(
      song.toTrack(),
      source: <Map<String, Object?>>[for (final SirenSong item in source) item.toTrack()],
      queueIndex: index < 0 ? null : index,
    );
  }

  /// 历史入口：等同于 [playSong]（选择 + 播放）。列表点选请改用 [selectSong]，
  /// 只有真实的播放动作（播放键/双击/显式播放命令）才走这里。
  Future<void> openSong(SirenSong song) => playSong(song);

  /// 返回：歌词页回上一页；详情页回曲库；目录内回上一级
  /// （Qt/src/MusicDirectory.cpp:417-452 leaveDirectory(true)）；正在播放的歌不中断。
  Future<void> back() async {
    if (_disposed) {
      return;
    }
    if (_phase == BasicPhase.lyrics) {
      await closeLyrics();
      return;
    }
    if (_directoryInfo) {
      // 资料卡不是单曲详情：返回 = 回目录列表并用 directory->index 重新选中
      // （Qt MusicDirectory.cpp:400-414 returnToDirectory）。
      await returnToDirectory();
      return;
    }
    if (_phase == BasicPhase.detail) {
      ++_detailGeneration;
      _album = null;
      _phase = BasicPhase.library;
      _loading = false;
      _error = '';
      _status = _libraryStatus();
      _publish();
      return;
    }
    if (_phase == BasicPhase.library && _directory != null) {
      final BasicDirectory? parent = _leaveDirectory(restore: true);
      _loading = false;
      _error = '';
      _status = parent != null
          ? '$sirenReturnedPrefix${parent.title}'
          : '$sirenReturnedPrefix$sirenProviderLabel';
      _publish();
    }
  }

  /// 在资料库中打开当前 Siren 目录（archive 页的 'music:open-all-siren'，
  /// Qt MusicSiren 的“在资料库中打开”入口）：退出歌词/详情层、清空检索词、
  /// 回到完整曲库；正在播放的歌与队列不中断（队列权威始终是 [_player]）。
  ///
  /// 92 的 _onAction 没有这个 case：首页那枚『在资料库中打开 →』点了没反应。
  Future<void> openSirenLibrary() async {
    if (_disposed) {
      return;
    }
    _phaseBeforeLyrics = null;
    ++_detailGeneration;
    _album = null;
    _directory = null;
    _directoryInfo = false;
    _query = '';
    _phase = BasicPhase.library;
    _loading = false;
    _error = '';
    _status = _catalogLoaded ? _catalogLoadedStatus() : sirenLibraryUnloadedStatus;
    _publish();
  }

  /// 打开 Siren 的「全部歌曲」虚拟目录（Qt/src/MusicSiren.cpp:193-246
  /// MusicLibrary::openSirenAllSongs 的移植）。
  ///
  /// 与 Qt 一致的三点：
  ///  - 只**选中**第一首（Qt :244-245 `next->index = 0; choose(next->songs.first())`），
  ///    不替换播放队列、不开始播放：真正播放要用户再点 '播放全部 →'
  ///    （basic_app 的 'music:play-loaded' → 首行 playSong），Qt 的 play() 也只在
  ///    用户按下播放时才 replaceQueue（Qt/src/MusicLibrary.cpp:943-957）。
  ///  - 目录 item 逐字照抄 Qt :205-218：provider / kind 'playlist' / virtual /
  ///    id 'siren-all' / key 'siren:playlist:all' / title '全部歌曲' /
  ///    description / trackCount / songs = lists[3] / ids / cursor=ids.size() / index 0。
  ///  - 曲库没加载成功时只上屏 '塞壬唱片曲库尚未加载'，不造空目录（Qt :194-197）。
  Future<void> openAllSirenSongs() async {
    if (_disposed) {
      return;
    }
    if (!_catalogLoaded || _catalogSongs.isEmpty) {
      _status = sirenLibraryUnloadedStatus;
      _publish();
      return;
    }
    _openAllSirenDirectory();
    _publish();
  }

  /// 显示目录资料卡（Qt/src/MusicDirectory.cpp:379-397 `showDirectoryInfo`）。
  ///
  /// Qt 原文：没有目录就直接 return；有目录时 ++selectionGeneration（在途的旧选择/详情
  /// 回调必须作废）、directoryInfo=true、current 换成目录 item、清空封面键、
  /// 请求 identity/封面、modeRequested("detail")。这里只做同一件事的收窄投影：
  ///  - 不伪造账号/订阅状态（Qt 的 !isLocal() loadSubscriptionStatus 属在线域，暂停）；
  ///  - 目录 item 的元数据（title/description/trackCount/songs/ids）已经是真实值，
  ///    直接给 HUD 的 collection-detail 端口，不重新发请求、不碰播放；
  ///  - 不播放：不取直链、不 prepare、不替换队列、不调用 play。
  Future<void> showDirectoryInfo() async {
    if (_disposed) {
      return;
    }
    final BasicDirectory? directory = _directory;
    if (directory == null) {
      // Qt :380-381：没有目录时什么都不做（详情页不受影响）。
      return;
    }
    ++_detailGeneration;
    _directoryInfo = true;
    // Qt :385-386 current = directory->item：资料卡不是单曲详情，清掉滞留的专辑详情。
    _album = null;
    if (directory.songs.isNotEmpty) {
      final int index =
          directory.index < 0 || directory.index >= directory.songs.length
              ? 0
              : directory.index;
      if (index != directory.index) {
        // 越界 index 只可能来自防御路径；归一化后 returnToDirectory 的
        // selectDirectory(directory->index) 才不会命中 selectDirectoryIndex 的 range guard。
        _directory = directory.copyWith(index: index);
      }
      _song = directory.songs[index];
    } else {
      // 目录为空时 Qt 的 current 是目录 item 本身，不是某一首歌：不冒用旧选中曲的身份。
      _song = null;
    }
    _phase = BasicPhase.detail;
    _loading = false;
    _error = '';
    _publish();
  }

  /// 从目录资料卡回到目录列表（Qt/src/MusicDirectory.cpp:400-414 `returnToDirectory`）。
  ///
  /// Qt：目录为空就 leaveDirectory() 回资料库；否则 directoryInfo 时用
  /// selectDirectory(directory->index) 重新选中原来那一行（高亮/物理选择恢复），
  /// 非 directoryInfo 时只把模式切回 archive。
  Future<void> returnToDirectory() async {
    if (_disposed) {
      return;
    }
    final BasicDirectory? directory = _directory;
    if (directory == null) {
      return;
    }
    if (directory.songs.isEmpty) {
      // Qt :403 是 leaveDirectory()（默认 restore=true）：有父目录就回父目录，
      // status 报返回后的目录标题；没有父目录时回资料库根，报根页标题。
      _leaveDirectory(restore: true);
      _phase = BasicPhase.library;
      _loading = false;
      _error = '';
      _status = '$sirenReturnedPrefix${_directory?.title ?? sirenProviderLabel}';
      _publish();
      return;
    }
    if (!_directoryInfo) {
      // 已经是目录列表：只保证模式回到 archive，不重新 choose。
      if (_phase != BasicPhase.library) {
        _phase = BasicPhase.library;
        _publish();
      }
      return;
    }
    // Qt :407-411：directoryInfo 分支 = selectDirectory(directory->index)（archive 模式）。
    await selectDirectoryIndex(directory.index);
  }

  /// 选中目录里的第 [index] 行（Qt/src/MusicDirectory.cpp:302-319 `selectDirectory`）。
  ///
  /// 先写 directory->index 再 choose(orderedSongs.at(index), mode == "detail")：
  /// 只改选中身份与高亮位置，**不播放**。目录内列表行用 [detail] = false
  /// 留在 archive 模式（Qt 'index' 分支默认 selectDirectory(last)）；资料卡的曲目行
  /// 用 [detail] = true 打开该曲的单曲详情（Qt 'track' 分支 selectDirectory(last, "detail")）。
  Future<void> selectDirectoryIndex(int index, {bool detail = false}) async {
    if (_disposed) {
      return;
    }
    final BasicDirectory? directory = _directory;
    if (directory == null || index < 0 || index >= directory.songs.length) {
      return;
    }
    _directoryInfo = false;
    if (directory.index != index) {
      _directory = directory.copyWith(index: index);
    }
    final SirenSong song = directory.songs[index];
    _song = song;
    _phase = detail ? BasicPhase.detail : BasicPhase.library;
    _loading = false;
    _error = '';
    _publish();
  }

  /// 打开歌词页（Qt/src/NativeHudController.cpp:310-318 的歌词动作）。
  ///
  /// Qt 的门是 `!player.current.isEmpty()`（同文件 :311）：没有真实播放时这个动作
  /// 什么都不做。有播放时它先 `music.followPlayback(player.current)`（:314）把选中
  /// 带到播放曲目，然后 `m_scene.mode("detail")`（:316）——歌词面板背后是播放曲目的
  /// 详情，不是浏览选区。
  ///
  /// 旧实现只要求 _song 非空，于是「选中 B、仍在播 A」时面板会以 B 的标题打开 A 的
  /// 歌词（titleB / lyricsA）。现在歌词页只跟着真实播放走：选中项先被
  /// [_followPlayback] 对齐，再把阶段切到 lyrics。
  Future<void> openLyrics() async {
    if (_disposed || _player.current.isEmpty) {
      return;
    }
    if (_phase == BasicPhase.lyrics) {
      return;
    }
    _followPlayback();
    if (_phase != BasicPhase.detail) {
      // Qt :316：歌词面板背后的页面是播放曲目的详情。
      _phase = BasicPhase.detail;
      _loading = false;
      _error = '';
    }
    _phaseBeforeLyrics = _phase;
    _phase = BasicPhase.lyrics;
    _publish();
  }

  /// 关闭歌词页，回到打开前的页面。
  Future<void> closeLyrics() async {
    if (_disposed || _phase != BasicPhase.lyrics) {
      return;
    }
    _phase = _phaseBeforeLyrics ?? BasicPhase.library;
    _phaseBeforeLyrics = null;
    _publish();
  }

  /// 播放/暂停；没有播放中的曲目时从当前选中的歌开始。
  Future<void> togglePlay() async {
    if (_disposed) {
      return;
    }
    if (_player.current.isEmpty) {
      final SirenSong? song = _song;
      if (song == null) {
        return;
      }
      await openSong(song);
      return;
    }
    _player.toggle();
    _publish();
  }

  /// 按比例定位（0..1）：命令下发给 native，位置由 native 回报，绝不在这里推算。
  Future<void> seekToFraction(double fraction) async {
    if (_disposed || _player.current.isEmpty) {
      return;
    }
    final double clamped = fraction.isNaN ? 0 : fraction.clamp(0.0, 1.0).toDouble();
    final double duration = _number(_player.state['duration']);
    final bool seekable = _player.state['seekable'] == true;
    _player.seek(clamped);
    final LyricsController? lyrics = _lyrics;
    if (seekable && duration > 0 && lyrics != null) {
      // seek 后立即按目标位置重算活动行；目标位置来自 native 报的真实时长。
      lyrics.sync(clamped * duration);
    }
    _publish();
  }

  /// 下一首（队列由 MusicPlayer::next 推进，音源由引擎 fresh 读取）。
  Future<void> next() async {
    if (_disposed) {
      return;
    }
    _player.next(1);
    _publish();
  }

  /// 上一首。
  Future<void> previous() async {
    if (_disposed) {
      return;
    }
    _player.next(-1);
    _publish();
  }

  /// 测试钩子：注入一拍时间，走 Timer.periodic 完全相同的链路。
  ///
  /// 生产 ticker 是 100ms 的真实 Timer；测试里 Timer 不会自己走，所以留这一个入口。
  /// 它只调用 MusicPlayer.tick / LyricsController.tick，不产生任何进度。
  @visibleForTesting
  void pumpForTest(double seconds) => _pump(seconds);

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _ticker?.cancel();
    _ticker = null;
    _clock.stop();
    _player.removeListener(_onPlayerChanged);
    _lyrics?.removeListener(_onLyricsChanged);
    _audio.removeListener(_onAudioStateChanged);
    if (_ownsRepository) {
      _repository.close();
    }
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 曲库
  // ---------------------------------------------------------------------------

  Future<void> _loadCatalog() async {
    final int generation = ++_catalogGeneration;
    _catalogLoaded = false;
    _loading = true;
    _error = '';
    _status = sirenCatalogLoadingStatus;
    _phase = BasicPhase.boot;
    _publish();
    try {
      final SirenCatalog catalog = await _repository.loadCatalog();
      if (generation != _catalogGeneration) {
        // 迟到的曲库：整份丢弃，且不改 loading——Qt 的回调只在 valid 通过时才把
        // sirenCatalogLoading 复位（Qt/src/MusicSiren.cpp:52-56）。
        return;
      }
      _catalogSongs = catalog.songs;
      _catalogAlbums = catalog.albums;
      _songById = <String, SirenSong>{
        for (final SirenSong song in catalog.songs) song.id: song,
      };
      _catalogLoaded = true;
      _loading = false;
      _error = '';
      _status = _catalogLoadedStatus();
      _phase = BasicPhase.library;
    } on Object catch (error) {
      if (generation != _catalogGeneration) {
        return;
      }
      _loading = false;
      _catalogLoaded = false;
      _error = _messageOf(error);
      _status = sirenCatalogFailurePrefix + _error;
      _phase = BasicPhase.library;
    }
    _publish();
  }

  String _catalogLoadedStatus() {
    return '$sirenCatalogLoadedPrefix${_catalogSongs.length} 首 / ${_catalogAlbums.length} 张专辑';
  }

  /// 资料库层的状态文案：目录打开时是目录标题（Qt MusicLibrary::libraryName()，
  /// Qt/src/MusicLibrary.cpp:189-194），否则是曲库加载结果。
  String _libraryStatus() {
    final BasicDirectory? directory = _directory;
    if (directory != null) {
      return '$sirenOpenedPrefix${directory.title}';
    }
    return _catalogLoaded ? _catalogLoadedStatus() : sirenLibraryUnloadedStatus;
  }

  /// 「全部歌曲」目录的 state 投影（Qt/src/MusicSiren.cpp:205-246）。
  ///
  /// Qt 用 lists[3]（全部已加载曲目）填 songs，ids 是同一份顺序；
  /// parent 记下打开前的目录，供 leaveDirectory(true) 逐级返回（Qt :221-223）。
  void _openAllSirenDirectory() {
    ++_detailGeneration;
    final List<SirenSong> songs = _catalogSongs;
    _directory = BasicDirectory(
      provider: sirenProvider,
      kind: 'playlist',
      id: sirenAllSongsId,
      key: sirenAllSongsKey,
      title: sirenAllSongsTitle,
      artist: sirenProviderLabel,
      cover: songs.first.cover,
      description: sirenAllSongsDescription,
      trackCount: songs.length,
      virtual: true,
      songs: songs,
      ids: <String>[for (final SirenSong song in songs) song.id],
      cursor: songs.length,
      index: 0,
      parent: _directory,
    );
    _album = null;
    _directoryInfo = false;
    _phase = BasicPhase.library;
    _loading = false;
    _error = '';
    _status = '$sirenOpenedPrefix$sirenAllSongsTitle';
    // Qt :243-245：current 清空后 choose(lists[3].first())——只选中，不播放。
    _song = songs.first;
  }

  /// 退出目录（Qt/src/MusicDirectory.cpp:417-452 leaveDirectory）：restore=true 回父目录并
  /// 用父目录记录的 index 重新选中（Qt :449 selectDirectory(parent->index)），
  /// restore=false 直接回资料库根（搜索结束时的 showSource(0)）。
  BasicDirectory? _leaveDirectory({required bool restore}) {
    final BasicDirectory? leaving = _directory;
    ++_detailGeneration;
    // Qt MusicDirectory.cpp:417-452：离开目录同时清 directoryInfo。
    _directoryInfo = false;
    if (!restore) {
      _directory = null;
      return null;
    }
    final BasicDirectory? parent = leaving?.parent;
    _directory = parent;
    if (parent != null && parent.songs.isNotEmpty) {
      final int index =
          parent.index < 0 || parent.index >= parent.songs.length ? 0 : parent.index;
      _song = parent.songs[index];
    }
    return parent;
  }

  /// 目录内选曲时同步高亮位置（Qt/src/MusicDirectory.cpp:302-319 selectDirectory：
  /// 先把 directory->index 写成被点行，再 choose 该项）。
  void _syncDirectoryIndex(SirenSong song) {
    final BasicDirectory? directory = _directory;
    if (directory == null) {
      return;
    }
    final int index =
        directory.songs.indexWhere((SirenSong item) => item.id == song.id);
    if (index < 0 || index == directory.index) {
      return;
    }
    _directory = directory.copyWith(index: index);
  }

  /// 让「选中」跟随真实播放（Qt/src/MusicDirectory.cpp:455-503 followPlayback）。
  ///
  /// Qt 的顺序是：current 与选中项同 key 同 id 时直接返回（:456-458）。本移植只比
  /// id：SirenSong.key 是 'siren:song:<id>'（basic_models.dart:71），歌词/队列的
  /// identity 是 '<provider>:<id>'（lyrics_controller.dart:154-164），两串本就不可比，
  /// id 才是同一份身份。若不是同一首，就在
  /// 当前目录里找这个 id（:463-465），找不到就按 :466-488 另建「播放队列」目录
  /// （kind='playlist'、key='playback:queue'、id=''、title='播放队列'、
  /// songs=player.queue.items()、ids 同序、cursor=队列长度、index=队列内下标，
  /// parent 记下打开前的目录），再在 :492-495 用 fresh 详情替换那一行、:496-499
  /// selectDirectory(index, 'detail')。队列里也没有这个 id 时 :489-491 直接返回，
  /// 不造任何选区。
  ///
  /// 基础版的「选中」就是 _song：本方法只写 _song/_directory/_phase/_directoryInfo，
  /// 不碰播放器，也不发任何网络请求。
  void _followPlayback() {
    final Map<String, Object?> current = _player.current;
    final String id = _text(current['id']);
    if (id.isEmpty) {
      return;
    }
    if (_song?.id == id) {
      // Qt :456-458：已经是这首，不动目录（也不重排高亮）。
      return;
    }
    final SirenSong playing = _songById[id] ?? _songFromTrack(current);
    final BasicDirectory? directory = _directory;
    int index = directory == null
        ? -1
        : directory.songs.indexWhere((SirenSong song) => song.id == id);
    if (index < 0) {
      final List<SirenSong> queueSongs = <SirenSong>[
        for (final Map<String, Object?> track in _player.queue.items)
          _songFromTrack(track),
      ];
      index = queueSongs.indexWhere((SirenSong song) => song.id == id);
      if (index < 0) {
        // Qt :489-491：播放曲目不在队列里（current 与队列脱节）时不建立选区。
        return;
      }
      // Qt :466-467 建立新目录时只自增 m_directoryGeneration：任何在飞的目录详情
      // 就此作废，迟到的 current = value 不许盖上来（目录世代的守卫见
      // Qt/src/MusicDirectory.cpp:233、:376 的 valid(m_directoryGeneration, ...)；
      // 选择世代是另一条通道：Qt/src/MusicLibrary.cpp:328 valid(token, &m_selectionGeneration)）。本移植
      // 把 openAlbum 的 _detailGeneration 当作同一个粗粒度通道（与 :404/:459/:723/:757
      // 的失效点同型），所以这里显式自增：走本分支时 pending 的专辑详情会落到
      // openAlbum 的丢弃分支，不在歌词页里换掉 _album/_status。基础版没有独立的目录
      // 详情请求，故不另设目录世代号。
      //
      // 边界：选中项本来就是播放曲目时，_followPlayback 在上面 :810-813 提前返回，
      // 走不到这里，于是那个组合（播放 s1 + 选中 s1 -> openAlbum -> openLyrics）里
      // 迟到的专辑详情仍会落地。Qt 同样在 :456-458 提前返回、同样不自增，这是对齐
      // 行为而不是遗漏：歌词身份由 _publish 的三重门控保证，与 _album 无关。
      ++_detailGeneration;
      _directory = BasicDirectory(
        provider: sirenProvider,
        kind: 'playlist',
        id: '',
        key: 'playback:queue',
        title: '播放队列',
        artist: sirenProviderLabel,
        cover: playing.cover,
        description: '正在播放的队列',
        trackCount: queueSongs.length,
        virtual: true,
        songs: queueSongs,
        ids: <String>[for (final SirenSong song in queueSongs) song.id],
        cursor: queueSongs.length,
        index: index,
        parent: directory,
      );
      // Qt :468 建立新目录时同步清 directoryLoading；基础版的资料卡也随之关闭。
      _directoryInfo = false;
    }
    final BasicDirectory folder = _directory!;
    final int row = folder.songs.indexWhere((SirenSong song) => song.id == id);
    if (row < 0) {
      return;
    }
    _directory = folder.copyWith(
      songs: <SirenSong>[
        for (int i = 0; i < folder.songs.length; i += 1)
          i == row ? playing : folder.songs[i],
      ],
      index: row,
    );
    _song = playing;
    _phase = BasicPhase.detail;
    _loading = false;
    _error = '';
  }

  List<SirenSong> _visibleSongs() {
    final BasicDirectory? directory = _directory;
    if (directory != null) {
      // Qt/src/MusicLibrary.cpp:212-214：`directory ? directory->orderedSongs() : …`。
      // sortField 默认 'none'（MusicDirectory.cpp:9-19），顺序就是 songs 原序。
      return directory.songs;
    }
    if (_phase == BasicPhase.detail && _album != null) {
      return _album!.songs;
    }
    return filterSirenSongs(_catalogSongs, _query);
  }

  List<SirenAlbum> _visibleAlbums() {
    if (_directory != null) {
      // 目录里只列曲目（Qt libraryItems() 的 directory 分支），专辑行不再出现。
      return const <SirenAlbum>[];
    }
    return filterSirenAlbums(_catalogAlbums, _query);
  }

  /// 选曲时构造的队列：专辑详情内用详情曲目顺序，其余用当前过滤后的曲库顺序。
  List<SirenSong> _queueFor(SirenSong song) {
    final BasicDirectory? directory = _directory;
    if (directory != null &&
        directory.songs.any((SirenSong item) => item.id == song.id)) {
      // Qt/src/MusicLibrary.cpp:975-984 directorySource()：目录内播放的队列就是目录曲目，
      // ids 用目录自己的顺序（sortField == 'none' 分支）。
      return directory.songs;
    }
    final SirenAlbum? album = _album;
    if (album != null && album.id == song.albumId && album.songs.isNotEmpty) {
      return album.songs;
    }
    final List<SirenSong> visible = filterSirenSongs(_catalogSongs, _query);
    if (visible.any((SirenSong item) => item.id == song.id)) {
      return visible;
    }
    return <SirenSong>[song];
  }

  // ---------------------------------------------------------------------------
  // 播放：engine 端口实现（fresh 详情 → native prepare/play → playbackStarted）
  // ---------------------------------------------------------------------------

  Future<void> _startPlayback(Map<String, Object?> track, int generation) async {
    _activeGeneration = generation;
    final LyricsController lyrics = await _ensureLyrics();
    if (_activeGeneration != generation) {
      // 等 LyricsController.create 期间已被新的 play 取代：旧的一份不许再写歌词状态。
      return;
    }
    // load() 会同步 _emit（lib/domain/lyrics/lyrics_controller.dart:206）→
    // _onLyricsChanged → _publish，此刻旧文档还在 _lyricDoc 里。**跨曲目**切换时
    // 这次发布被门控挡掉（_lyricTrackKey 与投影身份不符：play() 已把队列与
    // _player.current 换成新曲，见 lib/domain/player/music_player.dart:363-367、
    // :376/:381）；**同一首重播**时三个键仍相等，这一次发布可能带着上一轮的歌词行、
    // 状态 'idle'，紧接着下面的 lyrics.load / 清空 / _publish 会把它换掉——不为这个
    // 瞬时画面再加判断（它不含「另一首的标题 + 这一首的歌词」）。
    // 更早的那几次队列驱动的发布发生在 current 还是上一首的时候，由 _publish 的
    // 投影身份条件挡掉。清空两行必须留在下面这次 _publish 之前，不能下移。
    lyrics.load(track);
    _lyricDoc = BasicLyricsDocument.empty;
    _lyricTrackKey = '';
    _publish();
    final String id = _text(track['id']);
    if (id.isEmpty) {
      _player.fail(sirenNoSourceMessage, generation: generation);
      return;
    }
    try {
      final SirenSongDetail detail = await _repository.songDetail(id);
      if (_activeGeneration != generation) {
        return;
      }
      _rememberDetail(detail);
      if (detail.sourceUrl.isEmpty) {
        _player.fail(sirenNoSourceMessage, generation: generation);
        return;
      }
      await _audio.prepare(detail.sourceUrl, generation: generation);
      await _audio.play(generation: generation);
      _player.playbackStarted(generation: generation);
      unawaited(_loadLyrics(track, LyricsController.trackKey(track), detail.lyricUrl));
    } on Object catch (error) {
      _player.fail(_messageOf(error), generation: generation);
    }
  }

  void _rememberDetail(SirenSongDetail detail) {
    final SirenSong? cached = _songById[detail.id];
    final SirenSong seed = cached ??
        (_song != null && _song!.id == detail.id
            ? _song!
            : SirenSong(
                id: detail.id,
                title: detail.title.isEmpty ? sirenUnknownTitle : detail.title,
                artist: '',
                album: '',
                albumId: '',
                cover: '',
                sourceUrl: '',
                lyricUrl: '',
                durationMs: 0,
              ));
    final SirenSong updated = seed.copyWith(
      title: detail.title.isEmpty ? null : detail.title,
      sourceUrl: detail.sourceUrl,
      lyricUrl: detail.lyricUrl,
    );
    _songById[detail.id] = updated;
    if (_song?.id == detail.id) {
      _song = updated;
    }
  }

  Future<void> _loadLyrics(
    Map<String, Object?> track,
    String trackKey,
    String lyricUrl,
  ) async {
    final LyricsController lyrics = await _ensureLyrics();
    if (LyricsController.trackKey(_player.current) != trackKey) {
      // 曲目已切换：旧歌词（含空态/错误）不得覆盖新曲目的歌词面板。
      return;
    }
    if (lyricUrl.isEmpty) {
      _applyEmptyLyrics(lyrics, trackKey);
      return;
    }
    try {
      final String text = await _repository.lyricsText(lyricUrl);
      if (LyricsController.trackKey(_player.current) != trackKey) {
        return;
      }
      if (text.trim().isEmpty || text.length > sirenMaxLyricLength) {
        _applyEmptyLyrics(lyrics, trackKey);
        return;
      }
      BasicLyricsDocument document = parseBasicLyrics(text);
      if (document.isEmpty) {
        _applyEmptyLyrics(lyrics, trackKey);
        return;
      }
      if (document.lines.length > sirenMaxLyricLines) {
        // 超出 validLyricsDocument 的 5000 行上限：截断，不把非法文档塞进域控制器。
        document = BasicLyricsDocument(
          lines: document.lines.sublist(0, sirenMaxLyricLines),
          offsetMs: document.offsetMs,
          plainText: '',
          timed: true,
        );
      }
      _lyricDoc = document;
      _lyricTrackKey = trackKey;
      lyrics.accept(document.toLyricsDocument(), track);
      lyrics.sync(_number(_player.state['position']));
      _publish();
    } on SirenException catch (error) {
      if (LyricsController.trackKey(_player.current) != trackKey || _disposed) {
        return;
      }
      // 真实错误上屏（例如 '塞壬唱片资源请求失败（HTTP 500）'），不吞成"无歌词"。
      _lyricDoc = BasicLyricsDocument.empty;
      // 文档身份仍是这首：失败态（含真实错误文案）属于当前曲目，照常上屏。
      _lyricTrackKey = trackKey;
      lyrics.status = 'empty';
      lyrics.message = error.message;
      _publish();
    }
  }

  void _applyEmptyLyrics(LyricsController lyrics, String trackKey) {
    _lyricDoc = BasicLyricsDocument.empty;
    _lyricTrackKey = trackKey;
    lyrics.status = 'empty';
    lyrics.message = sirenEmptyLyricsMessage;
    _publish();
  }

  Future<LyricsController> _ensureLyrics() {
    return _lyricsFuture ??= _createLyrics();
  }

  Future<LyricsController> _createLyrics() async {
    final LyricsController controller = await LyricsController.create(_MemoryLyricsPreferences());
    if (_disposed) {
      return controller;
    }
    controller.addListener(_onLyricsChanged);
    _lyrics = controller;
    return controller;
  }

  // ---------------------------------------------------------------------------
  // 轮询与状态发布
  // ---------------------------------------------------------------------------

  void _startTicker() {
    if (_ticker != null) {
      return;
    }
    _clock.start();
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (Timer timer) {
      _pump(_clock.elapsedMicroseconds / 1000000.0);
    });
  }

  void _pump(double seconds) {
    if (_disposed) {
      return;
    }
    _player.tick(seconds);
    final LyricsController? lyrics = _lyrics;
    if (lyrics != null) {
      lyrics.tick(seconds, positionMs: _number(_player.state['position']));
    }
  }

  void _onPlayerChanged() {
    _syncSongFromPlayer();
    _alignLyricsToPlayer();
    _publish();
  }

  void _onLyricsChanged() => _publish();

  void _onAudioStateChanged(BasicAudioState state) => _publish();

  /// 播放器换曲时同步失效歌词文档（Qt MusicPlayer::play 在 emit changed() 之前
  /// 同步执行 lyrics.clear()，Qt/src/MusicPlayer.cpp:282-290）。
  ///
  /// 本移植的歌词文档在控制器侧、取词是异步的：MusicPlayer::play 先
  /// _current = copy(track) 再 _emit()（lib/domain/player/music_player.dart:376、
  /// :381），而 _startPlayback 要等 await _ensureLyrics() 之后才清文档
  /// （本文件 _startPlayback 的 lyrics.load/_lyricDoc 两行）。没有这一步，
  /// 换曲那一刻发布出去的「playingSong = 新曲 + lyrics = 旧曲」就是投影层
  /// （basic_hud.dart 的 _lyricsModel 用 state.playingSong 取标题、用 state.lyrics
  /// 取行）可观察的错误状态：新标题配旧歌词。
  ///
  /// 时效边界：这里只在 current 跳变时清理。play 的前半程（queue.replace/
  /// selectTrack 经 queue.addListener(_emit)，lib/domain/player/music_player.dart:210、
  /// :363-367）发生时 current 还是上一首，本函数会提前返回，那一段由 _publish 的
  /// 投影身份条件负责，不能删除。
  void _alignLyricsToPlayer() {
    final String key = LyricsController.trackKey(_player.current);
    if (key == _playerTrackKey) {
      return;
    }
    _playerTrackKey = key;
    if (_lyricTrackKey == key) {
      // 文档本来就属于这首（例如 next 回到同一曲目）：保留已解析的歌词。
      return;
    }
    if (_lyricTrackKey.isEmpty && _lyricDoc.isEmpty) {
      return;
    }
    _lyricTrackKey = '';
    _lyricDoc = BasicLyricsDocument.empty;
    _lyrics?.status = 'idle';
    _lyrics?.message = '';
  }

  void _syncSongFromPlayer() {
    final Map<String, Object?> current = _player.current;
    final String id = _text(current['id']);
    if (id.isEmpty || id == _playingSongId) {
      // 曲目没变：tick/暂停/seek 的状态刷新不得覆盖用户刚选中的歌
      // （Qt 的 library.current 与 MusicPlayer::current 本来就是两条状态）。
      return;
    }
    _playingSongId = id;
    final SirenSong playing = _songById[id] ?? _songFromTrack(current);
    // 「播放队列」目录是播放器的投影：换曲后整表的行与高亮都得跟上，否则关掉歌词页
    // 会看到详情是新的、高亮还停在旧行。Qt 的 followPlayback 每次都会重算 index 并
    // selectDirectory（Qt/src/MusicDirectory.cpp:492-499），这里做同一件事。
    _refreshPlaybackFolder(playing);
    if (id == _song?.id) {
      return;
    }
    _song = playing;
  }

  /// 让「播放队列」目录的行与高亮跟随当前播放曲目（Qt/src/MusicDirectory.cpp:492-499）。
  ///
  /// 只处理 key='playback:queue' 的合成目录：真实目录的行由目录自己的数据决定，
  /// 不在播放器回调里重排。队列里找不到这一行时保持原样（Qt 同样在 :489-491 之前
  /// 就已经有了 index，找不到就什么都不选）。
  void _refreshPlaybackFolder(SirenSong playing) {
    final BasicDirectory? folder = _directory;
    if (folder == null || folder.key != 'playback:queue') {
      return;
    }
    final List<SirenSong> songs = <SirenSong>[
      for (final Map<String, Object?> track in _player.queue.items) _songFromTrack(track),
    ];
    final int index = songs.indexWhere((SirenSong song) => song.id == playing.id);
    if (index < 0) {
      return;
    }
    songs[index] = playing;
    _directory = folder.copyWith(
      songs: songs,
      ids: <String>[for (final SirenSong song in songs) song.id],
      cursor: songs.length,
      trackCount: songs.length,
      index: index,
    );
  }

  void _publish() {
    if (_disposed) {
      return;
    }
    final Map<String, Object?> playerState = _player.state;
    final LyricsController? lyrics = _lyrics;
    final List<SirenSong> queue = <SirenSong>[
      for (final Map<String, Object?> track in _player.queue.items) _songFromTrack(track),
    ];
    final int queueIndex = _player.queue.index;
    // 投影身份：取法与 BasicViewState.playingSong 完全一致（队列行有效时取该行，
    // 否则退回选中项 _song）。投影层用 playingSong 取标题、用 state.lyrics 取行，
    // 所以歌词只允许在与该标题同一身份时发布。
    final SirenSong? projected =
        queueIndex >= 0 && queueIndex < queue.length ? queue[queueIndex] : _song;
    // 歌词投影按身份门控：文档身份必须同时等于 MusicPlayer::current 的键与投影标题
    // 的键，才发布行/下标/状态/文案。Qt 侧歌词文档跟着 player 同步
    // （Qt/src/MusicPlayer.cpp:282-290 先 clear 再 emit），不存在身份不符的窗口。
    //
    // 这里必须两个条件都查，因为 MusicPlayer.play 先改队列再换 current
    // （lib/domain/player/music_player.dart:363-367 的 queue.replace/selectTrack/select，
    // 队列的每次变更经 queue.addListener(_emit)（同文件 :210）同步回到
    // _onPlayerChanged）：那几次发布里 _player.current 还是上一首，
    // 而投影已经变成新曲（playSong 先写 _song，queue.replace 又把 index 置 -1，
    // 于是 playingSong 退到 _song）。只比较 current 会放过「新标题 + 旧歌词」。
    final bool lyricsCurrent = _lyricTrackKey.isNotEmpty &&
        _lyricTrackKey == LyricsController.trackKey(_player.current) &&
        _lyricTrackKey ==
            (projected == null ? '' : LyricsController.trackKey(projected.toTrack()));
    _state = BasicViewState(
      phase: _phase,
      loading: _loading,
      error: _error,
      status: _status,
      query: _query,
      songs: _visibleSongs(),
      albums: _visibleAlbums(),
      album: _album,
      directory: _directory,
      directoryInfo: _directoryInfo,
      song: _song,
      playing: playerState['playing'] == true,
      buffering: _audio.state.buffering,
      positionMs: _number(playerState['position']),
      durationMs: _number(playerState['duration']),
      playbackError: _player.failed ? _player.status : '',
      lyrics: lyricsCurrent ? _lyricDoc.lines : const <BasicLyricLine>[],
      lyricIndex: lyricsCurrent ? (lyrics?.index ?? -1) : -1,
      dark: _dark,
      queue: queue,
      queueIndex: queueIndex,
      lyricStatus: lyricsCurrent ? (lyrics?.status ?? 'idle') : 'idle',
      lyricMessage: lyricsCurrent ? (lyrics?.message ?? '') : '',
      lyricTrackKey: lyricsCurrent ? _lyricTrackKey : '',
      playerStatus: _player.status,
      catalogLoaded: _catalogLoaded,
    );
    notifyListeners();
  }

  SirenSong _songFromTrack(Map<String, Object?> track) {
    final String id = _text(track['id']);
    final SirenSong? cached = _songById[id];
    if (cached != null) {
      return cached;
    }
    return SirenSong(
      id: id,
      title: _text(track['title']).isEmpty ? sirenUnknownTitle : _text(track['title']),
      artist: _text(track['artist']),
      album: _text(track['album']),
      albumId: _text(track['albumID']),
      cover: _text(track['cover']),
      // 显示用：播放直链一律由 _startPlayback fresh 读取，这里的值不参与播放。
      sourceUrl: _text(track['sourceUrl']),
      lyricUrl: '',
      durationMs: _number(track['duration']),
    );
  }

  /// MediaHostPort 的 mediaState：把 BasicAudioState 组装成 Qt 的键集
  /// （Qt/src/AudioPlayer.cpp:430-443），旧代读数整份丢弃。
  Map<String, Object?> _mediaState() {
    final BasicAudioState audio = _audio.state;
    if (audio.generation != 0 && audio.generation != _activeGeneration) {
      return const <String, Object?>{};
    }
    final double duration = audio.durationMs;
    return <String, Object?>{
      'playing': audio.playing,
      'position': audio.positionMs,
      'duration': duration,
      'seekable': duration > 0,
      'ended': _endedSerialFor(audio),
      'error': audio.error,
      // 基础版不做自动恢复（Qt 的 recoverable 分支会触发 _recoverPlayback 重播）；
      // 失败直接交给 MusicPlayer.fail 上屏，避免无声重试掩盖真实错误。
      'recoverable': false,
      'requested': audio.playing || audio.buffering,
      'buffering': audio.buffering,
    };
  }

  int _endedSerialFor(BasicAudioState audio) {
    if (audio.completed && !_completedSeen) {
      _endedSerial += 1;
    }
    _completedSeen = audio.completed;
    return _endedSerial;
  }

  String _messageOf(Object error) {
    if (error is SirenException) {
      return error.message;
    }
    return error.toString();
  }
}

/// MusicPlayer 的媒体宿主端口：命令转发给 lane B，状态读 lane B 的真实快照。
class _BasicMediaHost implements MediaHostPort {
  _BasicMediaHost(this._owner);

  final BasicController _owner;

  @override
  void mediaControl(String action, [double value = 0]) {
    final int generation = _owner._activeGeneration;
    switch (action) {
      case 'stop':
        unawaited(_owner._audio.stop());
        break;
      case 'pause':
        unawaited(_owner._audio.pause(generation: generation));
        break;
      case 'resume':
        unawaited(_owner._audio.play(generation: generation));
        break;
      case 'seek':
        unawaited(_owner._audio.seekTo(value, generation: generation));
        break;
      default:
        // 'volume' / 'metadata' 等不在基础版范围（音量由系统媒体控制）。
        break;
    }
  }

  @override
  Map<String, Object?> mediaState() => _owner._mediaState();

  @override
  void mediaMetadata(String title, String artist, String album, String cover) {
    // 通知栏/MediaSession 的上报归 lane B（platform_playback.dart 文件头已约定）；
    // 这里不做第二次上报，避免一条暂停写两次。
  }
}

/// PlaybackEnginePort：MusicPlayer 的 prepare 入口，委托给 controller 的 fresh 解析。
class _BasicPlaybackEngine implements PlaybackEnginePort {
  _BasicPlaybackEngine(this._owner);

  final BasicController _owner;

  @override
  void prepare(Map<String, Object?> track, int generation, {bool reload = false}) {
    unawaited(_owner._startPlayback(track, generation));
  }
}

/// 内存偏好实现（播放侧只用 'play-history'，Qt/src/MusicPlayer.cpp:188）。
class _MemoryPreferences implements PreferencePort {
  final Map<String, String> _values = <String, String>{};

  @override
  String read(String key) => _values[key] ?? '';

  @override
  void write(String key, String value) {
    _values[key] = value;
  }
}

/// 内存歌词偏好实现（只存 lyrics-global-offset-ms）。
class _MemoryLyricsPreferences implements LyricsPreferencePort {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }
}

String _text(Object? value) => value is String ? value : '';

double _number(Object? value) {
  if (value is num) {
    final double parsed = value.toDouble();
    return parsed.isFinite ? parsed : 0;
  }
  return 0;
}
