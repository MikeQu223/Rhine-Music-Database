import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/orientation_state.dart';
import '../hud/input/hit_layer.dart';
import '../hud/protocol/hud_frame.dart';
import '../ui/layout/portrait_stage.dart';
import 'basic_hud.dart';
import 'basic_hud_resources.dart';
import 'basic_models.dart';
import 'platform_playback.dart';
import 'siren_controller.dart';

/// 组合根：字形资源 → HUD 业务外壳。
///
/// 本预览入口不再经过 Consent 门禁（用户现场要求移除尚未接遥测的启动弹窗）：
/// `lib/app/consent_gate.dart` 与 `lib/ui/pages/consent_page.dart` 以及其它 App
/// 入口保持原样，只是 BasicApp 不再持有 ConsentGate、不再启动任何 SDK。
///
/// 依赖全部可注入（测试只写不跑，注入 fake 即可离线构图）；生产路径用
/// [BasicController] + [MethodChannelBasicAudio]。
class BasicApp extends StatefulWidget {
  const BasicApp({super.key, this.controller, this.audio, this.bundle});

  final BasicController? controller;
  final BasicAudioPort? audio;
  final AssetBundle? bundle;

  @override
  State<BasicApp> createState() => _BasicAppState();
}

class _BasicAppState extends State<BasicApp> {
  late final BasicAudioPort _audio;
  late final BasicController _controller;
  BasicHudResources? _resources;
  String _resourceError = '';

  /// 曲库启动守卫：State 生命周期里 initState 只跑一次，但热重载、调试期重建
  /// 或将来新增的入口都可能再进来。boot() 目前是幂等的
  /// （lib/basic/siren_controller.dart:164-183 自带 _ensureStarted 判定），
  /// 这里的守卫是防御性的：入口本身只允许发起一次 boot，不依赖下游幂等。
  bool _bootStarted = false;

  @override
  void initState() {
    super.initState();
    _audio = widget.audio ?? MethodChannelBasicAudio();
    _controller = widget.controller ?? BasicController(audio: _audio);

    // 曲库与字形资源解耦启动：
    // - BasicController 构造函数刻意不自启（lib/basic/siren_controller.dart:85-102），
    //   全 App 此前没有任何 boot() 调用，曲库因此永远为空 —— 这正是用户现场
    //   "空曲库 + 点击无反应"的第一因；
    // - boot() 只读 SirenRepository（lib/basic/siren_controller.dart:164-198），
    //   不碰字形端口，所以字形资源还在加载时也必须让它先跑。
    _bootController();
    unawaited(_loadResources());
  }

  /// 唯一 boot 发起口：见 [_bootStarted]。
  void _bootController() {
    if (_bootStarted) {
      return;
    }
    _bootStarted = true;
    unawaited(_controller.boot());
  }

  Future<void> _loadResources() async {
    try {
      final BasicHudResources resources = await BasicHudResources.load(bundle: widget.bundle);
      if (!mounted) {
        return;
      }
      setState(() {
        _resources = resources;
        // load() 不抛异常：字形/字体缺项都收在 failures 里
        // （lib/basic/basic_hud_resources.dart:35-36「failures 非空时宿主必须把
        // 缺项写进可见状态（BasicApp 的装载失败页）」、:78 unmodifiable）。
        // 缺字形时 HUD 会整片空白——正是用户现场"全空"的一种形态，必须显式说出来，
        // 不能让宿主静默渲染一个没有字形的舞台。
        if (resources.failures.isNotEmpty) {
          _resourceError = '字形资源缺项（${resources.failures.length} 项）：\n'
              '${resources.failures.join('\n')}';
        }
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _resourceError = error.toString();
      });
    }
  }

  @override
  void dispose() {
    if (widget.controller == null) {
      _controller.dispose();
    }
    if (widget.audio == null) {
      unawaited(_audio.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: basicLibraryName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: false,
        scaffoldBackgroundColor: Colors.black,
      ),
      // 无条件下进业务外壳：预览入口没有门禁页（U1）。
      home: _business(),
    );
  }

  Widget _business() {
    if (_resourceError.isNotEmpty) {
      return _BasicMessage(text: '字形资源装载失败：$_resourceError');
    }
    final BasicHudResources? resources = _resources;
    if (resources == null) {
      // 曲库已在 initState 独立启动：把它的进度一并显示，避免"字形资源还在加载"
      // 看起来像卡死。文案只来自 controller.state，不在这里编造进度。
      return AnimatedBuilder(
        animation: _controller,
        builder: (BuildContext context, Widget? _) {
          final String status = _controller.state.status;
          return _BasicMessage(
            text: status.isEmpty ? '正在装载字形资源…' : '正在装载字形资源…\n$status',
          );
        },
      );
    }
    return BasicShell(controller: _controller, resources: resources);
  }
}

/// 业务外壳：唯一 controller 实例；横竖屏只重排，不重建 controller/音频。
///
/// 本层只持有纯 UI 状态（覆盖层 + 检索输入框 + 提示文案）；播放与曲库状态一律
/// 直接读 [BasicController.state]，不在这里留副本，避免与控制器真值漂移。
class BasicShell extends StatefulWidget {
  const BasicShell({super.key, required this.controller, required this.resources});

  final BasicController controller;
  final BasicHudResources resources;

  @override
  State<BasicShell> createState() => _BasicShellState();
}

/// 覆盖层：同一时刻只开一个（检索 / 播放队列 / 提示）。
enum _BasicOverlay { none, search, queue, notice }

class _BasicShellState extends State<BasicShell> {
  _BasicOverlay _overlay = _BasicOverlay.none;
  String _notice = '';

  /// 检索输入框：生命周期跟 State 走；关闭覆盖层不清空输入，因为检索词同时决定
  /// 曲库过滤（controller.setQuery），清空由"清空检索"按钮显式发起。
  final TextEditingController _searchInput = TextEditingController();

  @override
  void dispose() {
    _searchInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, Widget? _) {
        final BasicViewState state = widget.controller.state;
        return PopScope(
          // 覆盖层打开时返回键先关覆盖层（与 ESC 同义），不直接退到系统桌面。
          // 只有详情/歌词这两个"页内页"才拦返回键；boot 阶段拦下来会让返回键
          // 完全没反应（用户体感又是"点了没反应"），所以 boot/library 都放行。
          canPop: state.phase != BasicPhase.detail &&
              state.phase != BasicPhase.lyrics &&
              _overlay == _BasicOverlay.none,
          onPopInvokedWithResult: (bool didPop, Object? result) {
            if (didPop) {
              return;
            }
            if (_overlay != _BasicOverlay.none) {
              _closeOverlay();
              return;
            }
            if (state.phase == BasicPhase.lyrics) {
              unawaited(widget.controller.closeLyrics());
              return;
            }
            if (state.phase == BasicPhase.detail) {
              unawaited(widget.controller.back());
            }
          },
          child: Scaffold(
            backgroundColor: Colors.black,
            body: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final double width = constraints.maxWidth;
                final double height = constraints.maxHeight;
                final OrientationKind kind =
                    classifyOrientation(logicalWidth: width, logicalHeight: height);
                final Widget hud = kind == OrientationKind.portrait
                    ? PortraitStage(
                        child: BasicHudSurface(
                          state: state,
                          ports: widget.resources.ports,
                          onAction: _onAction,
                        ),
                      )
                    : _landscape(state, width, height);
                return Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    hud,
                    // 覆盖层画在窗口坐标里（不进 stage 变换）：竖屏舞台被整体缩放后，
                    // 面板文字仍保持物理像素级可读；命中由 Flutter 手势层直接处理，
                    // 不经过 HitLayer。
                    if (_overlay != _BasicOverlay.none) _overlayLayer(state),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Widget _landscape(BasicViewState state, double width, double height) {
    final StageGeometry geometry = StageGeometry(logicalWidth: width, logicalHeight: height);
    final HudStage stage = HudStage(
      scale: geometry.stageScale,
      width: geometry.stageWidth,
      height: StageGeometry.baseHeight,
    );
    return BasicHudSurface(
      state: state,
      ports: widget.resources.ports,
      onAction: _onAction,
      geometry: geometry,
      stage: stage,
    );
  }

  // ---------------------------------------------------------------- 覆盖层

  Widget _overlayLayer(BasicViewState state) {
    switch (_overlay) {
      case _BasicOverlay.none:
        return const SizedBox.shrink();
      case _BasicOverlay.search:
        return _BasicPanel(
          title: 'MUSIC SEARCH / 音乐检索',
          onClose: _closeOverlay,
          child: _searchBody(state),
        );
      case _BasicOverlay.queue:
        return _BasicPanel(
          title: 'PLAY QUEUE / 播放队列',
          onClose: _closeOverlay,
          child: _queueBody(state),
        );
      case _BasicOverlay.notice:
        return _BasicPanel(
          title: 'NOTICE / 提示',
          onClose: _closeOverlay,
          alignment: Alignment.center,
          child: _noticeBody(),
        );
    }
  }

  Widget _searchBody(BasicViewState state) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TextField(
          controller: _searchInput,
          style: const TextStyle(color: Color(0xFFECECEC), fontSize: 16),
          cursorColor: const Color(0xFFECECEC),
          // 打开检索面板即可直接输入（Qt 的 search 弹层同样是输入态）。
          autofocus: true,
          decoration: const InputDecoration(
            isDense: true,
            hintText: '输入歌曲或专辑名',
            hintStyle: TextStyle(color: Color(0x66ECECEC), fontSize: 15),
            enabledBorder:
                UnderlineInputBorder(borderSide: BorderSide(color: Color(0x59ECECEC))),
            focusedBorder:
                UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFFECECEC))),
          ),
          // 每次输入都真的打到 controller.setQuery：结果条数由 controller.state.status
          // 回报（lib/basic/siren_controller.dart:227-249），本层不另算一份结果；
          // 过滤后的可见列表已在 state.songs/state.albums 里（:690-724 的 _publish）。
          onChanged: (String value) {
            unawaited(widget.controller.setQuery(value));
          },
          onSubmitted: (String value) {
            unawaited(widget.controller.setQuery(value));
          },
        ),
        const SizedBox(height: 14),
        Text(
          state.status,
          style: const TextStyle(color: Color(0xFFECECEC), fontSize: 14, height: 1.4),
        ),
        const SizedBox(height: 10),
        _searchResults(state),
        const SizedBox(height: 14),
        Row(
          children: <Widget>[
            _BasicTextButton(label: '清空检索', onTap: _clearQuery),
            const SizedBox(width: 10),
            _BasicTextButton(label: '关闭', onTap: _closeOverlay),
          ],
        ),
      ],
    );
  }

  /// 检索结果：controller.state.songs / albums 已经是按 query 过滤后的可见列表
  /// （lib/basic/siren_controller.dart:690-724 的 _publish 写入 _visibleSongs/_visibleAlbums），
  /// 这里只把它们画成可点行，不另算一份过滤结果，避免与「找到 N 条结果」的计数漂移。
  Widget _searchResults(BasicViewState state) {
    if (!state.catalogLoaded) {
      return const Text(
        '曲库尚未加载：检索会在曲库读取完成后生效。',
        style: TextStyle(color: Color(0x99ECECEC), fontSize: 14, height: 1.4),
      );
    }
    if (state.query.trim().isEmpty) {
      return const Text(
        '输入关键词开始检索（实时过滤曲库）。',
        style: TextStyle(color: Color(0x99ECECEC), fontSize: 14, height: 1.4),
      );
    }
    if (state.songs.isEmpty && state.albums.isEmpty) {
      return const Text(
        '没有匹配的音乐',
        style: TextStyle(color: Color(0x99ECECEC), fontSize: 14, height: 1.4),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 260),
      child: ListView(
        shrinkWrap: true,
        children: <Widget>[
          for (final SirenAlbum album in state.albums)
            _BasicRow(
              leading: '专辑',
              title: album.name.isEmpty ? sirenUnknownTitle : album.name,
              trailing: album.songCount.toString() + ' 首',
              onTap: () => _openAlbumFromSearch(album),
            ),
          for (final SirenSong song in state.songs)
            _BasicRow(
              leading: '单曲',
              title: song.title.isEmpty ? sirenUnknownTitle : song.title,
              trailing: song.artist,
              onTap: () => _openSongFromSearch(song),
            ),
        ],
      ),
    );
  }

  /// 检索结果点开专辑：先收面板再进详情，避免覆盖层挡住真实结果页。
  void _openAlbumFromSearch(SirenAlbum album) {
    _closeOverlay();
    unawaited(widget.controller.openAlbum(album));
  }

  /// 检索结果点开单曲：同样先收面板，播放/详情状态全部由 controller 负责。
  void _openSongFromSearch(SirenSong song) {
    _closeOverlay();
    unawaited(widget.controller.openSong(song));
  }

  Widget _queueBody(BasicViewState state) {
    if (state.queue.isEmpty) {
      return const Text(
        '播放队列为空：从曲库选一首歌后会按曲库顺序生成队列。',
        style: TextStyle(color: Color(0x99ECECEC), fontSize: 14, height: 1.4),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 340),
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: state.queue.length,
        itemBuilder: (BuildContext context, int index) {
          final SirenSong song = state.queue[index];
          final bool current = index == state.queueIndex;
          return _BasicRow(
            leading: current ? '▶' : (index + 1).toString().padLeft(2, '0'),
            title: song.title.isEmpty ? sirenUnknownTitle : song.title,
            trailing: song.artist,
            highlighted: current,
            onTap: () => _openQueueEntry(state, index),
          );
        },
      ),
    );
  }

  Widget _noticeBody() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          _notice,
          style: const TextStyle(color: Color(0xFFECECEC), fontSize: 15, height: 1.55),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: _BasicTextButton(label: '关闭', onTap: _closeOverlay),
        ),
      ],
    );
  }

  void _openSearch() {
    _setOverlay(_BasicOverlay.search);
  }

  void _openQueue() {
    _setOverlay(_BasicOverlay.queue);
  }

  void _showNotice(String text) {
    _setOverlay(_BasicOverlay.notice, text);
  }

  void _closeOverlay() {
    if (_overlay == _BasicOverlay.none) {
      return;
    }
    _setOverlay(_BasicOverlay.none);
  }

  /// 单点写覆盖层：异步回调可能在 State 已经 dispose 之后回来，先判 mounted。
  void _setOverlay(_BasicOverlay overlay, [String notice = '']) {
    if (!mounted) {
      return;
    }
    setState(() {
      _overlay = overlay;
      _notice = notice;
    });
  }

  void _clearQuery() {
    _searchInput.clear();
    unawaited(widget.controller.setQuery(''));
  }

  void _openQueueEntry(BasicViewState state, int index) {
    if (index < 0 || index >= state.queue.length) {
      return;
    }
    final SirenSong song = state.queue[index];
    _closeOverlay();
    unawaited(widget.controller.openSong(song));
  }

  // -------------------------------------------------------------- 命中分发

  /// 命中分发：已实现的命中在 switch / prefix 分支里直接落到 controller 真方法，
  /// 其余一律走 [basicActionNotice] 给可见提示 —— 旧实现的 default 分支静默 break，
  /// 用户体感就是"点了没反应"。
  Future<void> _onAction(String action) async {
    final BasicController controller = widget.controller;
    final BasicViewState state = controller.state;
    switch (action) {
      case 'back':
      case 'music:parent':
        await controller.back();
        return;
      case 'retry':
      case 'player:lyrics-retry':
        await controller.retry();
        return;
      case 'player:toggle':
        await controller.togglePlay();
        return;
      case 'player:prev':
        await controller.previous();
        return;
      case 'player:next':
        await controller.next();
        return;
      case 'player:lyrics':
        await controller.openLyrics();
        return;
      case 'player:lyrics-close':
        await controller.closeLyrics();
        return;
      case 'player:lyrics-follow':
        await _seekToCurrentLyric(state);
        return;
      case 'open':
        await _openIndex(state, basicSelectedItemIndex(state, basicLibraryItems(state)));
        return;
      case 'music:play':
        await _playCurrent(state);
        return;
      case 'music:play-loaded':
        await _playLoaded(state);
        return;
      case 'detail:copy':
        await _copyDetail(state);
        return;
      case 'search':
        _openSearch();
        return;
      case 'player:open':
        _openQueue();
        return;
    }
    if (action.startsWith('player:seek-fraction:')) {
      final double fraction =
          double.tryParse(action.substring('player:seek-fraction:'.length)) ?? double.nan;
      if (!fraction.isFinite) {
        // 位置参数坏了也要有反馈：静默 return 就是用户体感里的"点了没反应"。
        _showNotice('进度定位：收到的位置参数无效，没有跳转。');
        return;
      }
      await controller.seekToFraction(fraction);
      return;
    }
    if (action.startsWith('player:lyric-line:')) {
      final int index = int.tryParse(action.substring('player:lyric-line:'.length)) ?? -1;
      if (index < 0 || index >= state.lyrics.length || state.durationMs <= 0) {
        _showNotice('这一句歌词不可定位：当前曲目没有对应的时间轴。');
        return;
      }
      await controller.seekToFraction(state.lyrics[index].startMs / state.durationMs);
      return;
    }
    if (action.startsWith('music:index:') || action.startsWith('music:slot:')) {
      // Qt 侧 slot = selectResult（只移动选中行，NativeHudMusic.cpp:61-78），index 需要
      // trackListMode（:79-92）；本移植的"选中"由当前歌曲推导（basic_hud.dart:105-118），
      // 没有独立的选中状态，因此两者都落到 open —— 等价于 Qt 的"选中 + ENTER"，
      // 序号即 basicLibraryItems 下标（Qt 侧 offsets 为 0 时同样如此）。
      final int index = int.tryParse(action.substring(action.lastIndexOf(':') + 1)) ?? -1;
      await _openIndex(state, index);
      return;
    }
    // 兜底：本移植确无实现的命中（见 [_basicNotices]）与未知动作都给可见提示。
    _showNotice(basicActionNotice(action));
  }

  Future<void> _openIndex(BasicViewState state, int index) async {
    final List<BasicListItem> items = basicLibraryItems(state);
    if (index < 0 || index >= items.length) {
      _showNotice('列表已变化：这一条不在当前列表里（曲库可能还在加载），请重新点击。');
      return;
    }
    final BasicListItem item = items[index];
    if (item.kind == 'album') {
      if (item.index >= state.albums.length) {
        _showNotice('列表已变化：这一张专辑不在当前列表里，请重新点击。');
        return;
      }
      await widget.controller.openAlbum(state.albums[item.index]);
      return;
    }
    if (item.index >= state.songs.length) {
      _showNotice('列表已变化：这一首不在当前列表里，请重新点击。');
      return;
    }
    await widget.controller.openSong(state.songs[item.index]);
  }

  /// 详情页"▶ 播放歌曲"：Qt 侧由 NativeHudDetail.cpp:118 发出 'music:play'，
  /// 由 NativeHudMusic.cpp:220 的 play 分支消费。
  Future<void> _playCurrent(BasicViewState state) async {
    final SirenSong? song = state.song;
    if (song == null) {
      _showNotice('当前没有可播放的歌曲。');
      return;
    }
    await widget.controller.openSong(song);
  }

  /// "播放全部 →"（Qt NativeHudMusic.cpp:249 的 play-loaded → playDirectory）。
  /// 旧实现取 items[0]，而首屏 items[0] 通常是专辑，会把整库点击变成打开专辑；
  /// 这里取第一个 kind=='song' 的条目。
  Future<void> _playLoaded(BasicViewState state) async {
    final List<BasicListItem> items = basicLibraryItems(state);
    final int index = items.indexWhere((BasicListItem item) => item.kind == 'song');
    if (index < 0) {
      _showNotice('当前列表只有专辑，没有可直接播放的曲目。');
      return;
    }
    await _openIndex(state, index);
  }

  /// 歌词页"回到当前句"（Qt NativeHudDetail.cpp:337 发 'player:lyrics-follow'）：
  /// 跳到当前活动行的起点。
  Future<void> _seekToCurrentLyric(BasicViewState state) async {
    if (state.lyrics.isEmpty || state.durationMs <= 0) {
      _showNotice('当前曲目没有可定位的逐句歌词。');
      return;
    }
    final int raw = state.lyricIndex < 0 ? 0 : state.lyricIndex;
    final int index = raw >= state.lyrics.length ? state.lyrics.length - 1 : raw;
    await widget.controller.seekToFraction(state.lyrics[index].startMs / state.durationMs);
  }

  /// 详情正文"点击复制完整内容"（Qt NativeHudDetail.cpp:200 发 'detail:copy'，
  /// 由 NativeHudMusic.cpp:260 的 copy 分支消费）：
  /// 真正写系统剪贴板，并把复制内容回显在提示里，不伪造成功。
  Future<void> _copyDetail(BasicViewState state) async {
    final SirenSong? song = state.song;
    if (song == null) {
      _showNotice('当前没有可复制的曲目信息。');
      return;
    }
    final String text = <String>[
      song.title.isEmpty ? sirenUnknownTitle : song.title,
      if (song.artist.isNotEmpty) song.artist,
      if (song.album.isNotEmpty) song.album,
      'ID: ' + song.id,
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    _showNotice('已复制曲目信息到剪贴板：\n$text');
  }
}

/// 已实现之外的命中 → 可见提示文案（纯函数，便于离线断言）。
///
/// 本移植没有实现的命中一律落到这里：给一条可关闭的可见提示，绝不静默吞掉点击，
/// 也不伪造成功（不写账号、不造音量/点赞/播放模式状态）。
String basicActionNotice(String action) {
  final String? known = _basicNotices[action];
  if (known != null) {
    return known;
  }
  // 带参数/下标前缀的命中（'music:album-track:3' 之类）：同一类功能整类未接入，
  // 文案不随参数变化。
  for (final MapEntry<String, String> rule in _basicPrefixNotices.entries) {
    if (action.startsWith(rule.key)) {
      return rule.value;
    }
  }
  if (action.startsWith('tab:')) {
    // Qt SongDetailCard 的三格标签页需要宿主保存分页状态（overview/notes/history），
    // 本移植的 SongDetailState.tab 由 basic_hud 固定传默认值，切换只会假装成功。
    return '标签页：本预览版详情固定为歌曲百科，Qt 的「专辑信息 / 同专辑曲目」分页尚未接入宿主状态。';
  }
  return '未识别的操作 $action：本预览版没有对应实现（点击已被接收，只是没有接上功能）。';
}

/// 关键点：键是本 build 里 HUD 真实发出的命中字符串（chrome / archive / player /
/// song_detail / lyrics_panel）；新增分支前先确认真有生产者。
const Map<String, String> _basicNotices = <String, String>{
  'settings': '设置：本预览版没有接入 Qt 设置面板，没有可改的开关、账号或主题项。',
  'saved': '＋ 塞壬曲库：当前页面就是塞壬唱片曲库，Qt 的曲库弹窗层未移植。',
  'music:open-all-siren': '在资料库中打开：本预览版没有独立资料库窗口，曲库页已列出全部曲目。',
  'column-prev': '← 来源：本预览版只接入塞壬唱片一个来源，没有第二列可切（Qt 的 column 切换）。',
  'column-next': '→ 来源：本预览版只接入塞壬唱片一个来源，没有第二列可切（Qt 的 column 切换）。',
  'prev': '↑ 选曲：本预览版没有独立选中行状态（选中由当前歌曲推导），请直接点曲目行。',
  'next': '↓ 选曲：本预览版没有独立选中行状态（选中由当前歌曲推导），请直接点曲目行。',
  'player:mode': '播放模式：本预览版固定跟随曲库顺序，控制器尚未暴露 setMode。',
  'player:lyrics-sources': '歌词来源：本移植只有曲目自带歌词，没有多来源检索。',
  'player:lyrics-offset': '歌词偏移：控制器尚未暴露偏移接口，不伪造同步。',
  'music:enqueue': '加入队列：播放队列由曲库顺序生成，控制器尚未暴露 enqueue。',
  'music:play-next': '下一首播放：播放队列由曲库顺序生成，控制器尚未暴露 enqueue。',
  'music:artist:0': '歌手作品：本移植只有专辑 → 曲目两级，没有歌手聚合数据。',
  'music:like': '收藏：本预览版不接账号，没有可写的收藏状态。',
  'music:like-current': '收藏：本预览版不接账号，没有可写的收藏状态。',
  'music:add-to-playlist': '加入歌单：本移植没有歌单数据模型，不伪造歌单写入。',
  'music:official': '官方音源：本移植只有塞壬唱片一个来源，没有官方音源切换。',
  'music:preview': '试听片段：控制器没有片段试听接口，不伪造播放。',
  'music:remove-track': '从歌单移除：本移植没有歌单，曲库来自塞壬唱片只读数据。',
  'music:directory-info': '目录详情：本移植没有目录栈（曲库是平铺列表）。',
  'archive:tab-mode': 'Tab Mode：本移植的曲库列表固定为曲目视图，没有分页切换。',
  'discover': '发现音乐：本预览版只接入塞壬唱片一个来源，没有发现页。',
};

/// 前缀命中（动作串带参数）：整类功能未接入，提示文案与具体参数无关。
const Map<String, String> _basicPrefixNotices = <String, String>{
  'music:album-track:': '同专辑曲目：本移植的详情页不画同专辑曲目列表，曲库页已列出全部曲目。',
  'quality:': '音质：本移植只有塞壬唱片一个源，没有音质切换。',
  'player:volume-fraction:': '音量：HUD 音量条未接入应用音量，不伪造音量数值。',
  'archive-mask': '归档遮罩：本预览版固定遮罩强度，没有强度调节。',
  'music:artist-album:': '歌手作品：本移植没有歌手聚合页。',
};

/// 覆盖层外壳：半透明遮罩 + Qt HUD 单色面板（黑底 + 1px 冷灰描边 + 等宽小标题）。
///
/// 遮罩点击即关闭（等价 ESC）；面板内的空白点击被面板吸收，避免输入时误关。
class _BasicPanel extends StatelessWidget {
  const _BasicPanel({
    required this.title,
    required this.onClose,
    required this.child,
    this.alignment = Alignment.topCenter,
  });

  final String title;
  final VoidCallback onClose;
  final Widget child;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
          ),
        ),
        Align(
          alignment: alignment,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 88),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {},
              child: Material(
                type: MaterialType.transparency,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 620),
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
                  decoration: BoxDecoration(
                    color: const Color(0xF2000000),
                    border: Border.all(color: const Color(0x59ECECEC)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              title,
                              style: const TextStyle(
                                color: Color(0x99ECECEC),
                                fontSize: 11,
                                letterSpacing: 2,
                              ),
                            ),
                          ),
                          _BasicTextButton(label: '关闭', onTap: onClose),
                        ],
                      ),
                      const SizedBox(height: 16),
                      child,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 覆盖层里的一行（播放队列行 / 检索结果行）：左侧短标 + 标题 ellipsis + 右侧附注。
///
/// 抽出来是为了让"队列"与"检索结果"共用同一套行样式与点击热区：两处都必须是真
/// 可点行（点了要落 controller），不能画成看起来能点却无响应的装饰。
class _BasicRow extends StatelessWidget {
  const _BasicRow({
    required this.leading,
    required this.title,
    required this.trailing,
    required this.onTap,
    this.highlighted = false,
  });

  final String leading;
  final String title;
  final String trailing;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final Color titleColor =
        highlighted ? const Color(0xFFECECEC) : const Color(0xB3ECECEC);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 40,
              child: Text(
                leading,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: highlighted ? const Color(0xFFECECEC) : const Color(0x66ECECEC),
                  fontSize: 12,
                ),
              ),
            ),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: titleColor, fontSize: 15),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              trailing,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0x66ECECEC), fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

/// HUD 风格的小按钮：1px 描边 + 白字，不引入 Material 主题色。
class _BasicTextButton extends StatelessWidget {
  const _BasicTextButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          border: Border.all(color: const Color(0x59ECECEC)),
        ),
        child: Text(
          label,
          style: const TextStyle(color: Color(0xFFECECEC), fontSize: 13),
        ),
      ),
    );
  }
}

class _BasicMessage extends StatelessWidget {
  const _BasicMessage({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFFECECEC), fontSize: 16),
          ),
        ),
      ),
    );
  }
}
