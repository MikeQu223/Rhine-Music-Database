import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/consent_gate.dart';
import '../app/orientation_state.dart';
import '../hud/input/hit_layer.dart';
import '../hud/protocol/hud_frame.dart';
import '../ui/layout/portrait_stage.dart';
import '../ui/pages/consent_page.dart';
import 'basic_hud.dart';
import 'basic_hud_resources.dart';
import 'basic_models.dart';
import 'platform_playback.dart';
import 'siren_controller.dart';

/// 组合根：consent 门禁 → 字形资源 → HUD 业务外壳。
///
/// 依赖全部可注入（测试只写不跑，注入 fake 即可离线构图）；生产路径用
/// [BasicController] + [MethodChannelBasicAudio]。
class BasicApp extends StatefulWidget {
  const BasicApp({super.key, this.controller, this.audio, this.gate, this.bundle});

  final BasicController? controller;
  final BasicAudioPort? audio;
  final ConsentGate? gate;
  final AssetBundle? bundle;

  @override
  State<BasicApp> createState() => _BasicAppState();
}

class _BasicAppState extends State<BasicApp> with WidgetsBindingObserver {
  late final BasicAudioPort _audio;
  late final BasicController _controller;
  late final ConsentGate _gate;
  BasicHudResources? _resources;
  String _resourceError = '';
  bool _entered = false;
  bool _bootRequested = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _audio = widget.audio ?? MethodChannelBasicAudio();
    _controller = widget.controller ?? BasicController(audio: _audio);
    _gate = widget.gate ?? ConsentGate(_BasicConsentPorts());
    unawaited(_loadResources());
    // 已持久化授权的用户：直接进业务并启动曲库（consent 之前绝不发网络请求）。
    if (_gate.snapshot.isProceeded) {
      _bootIfNeeded();
    }
  }

  /// 曲库启动只发生一次；失败由 controller 自己落进 state.error/status 并可 retry。
  void _bootIfNeeded() {
    if (_bootRequested) {
      return;
    }
    _bootRequested = true;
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

  /// Qt 回前台会重新请求沉浸式全屏（Qt/src/AndroidWindow.cpp:85-118）；
  /// 这里只重设窗口标志，不重建 controller/音频/场景，也不改写播放状态。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
    final bool business = _entered || _gate.snapshot.isProceeded;
    return MaterialApp(
      title: basicLibraryName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: false,
        scaffoldBackgroundColor: Colors.black,
      ),
      home: business
          ? _business()
          : ConsentPage(
              gate: _gate,
              businessEntry: BusinessEntryOwner.host,
              onProceed: () {
                setState(() {
                  _entered = true;
                });
                _bootIfNeeded();
              },
            ),
    );
  }

  Widget _business() {
    if (_resourceError.isNotEmpty) {
      return _BasicMessage(text: '字形资源装载失败：$_resourceError');
    }
    final BasicHudResources? resources = _resources;
    if (resources == null) {
      return const _BasicMessage(text: '正在装载字形资源…');
    }
    return BasicShell(controller: _controller, resources: resources);
  }
}

/// 业务外壳：唯一 controller 实例；横竖屏只重排，不重建 controller/音频。
class BasicShell extends StatefulWidget {
  const BasicShell({super.key, required this.controller, required this.resources});

  final BasicController controller;
  final BasicHudResources resources;

  @override
  State<BasicShell> createState() => _BasicShellState();
}

class _BasicShellState extends State<BasicShell> {
  /// Qt NativeHud.h:148 trackListMode 默认 false（标题/ID 模式）；
  /// 用户按 Tab Mode 键切到曲目表，与 Qt 首帧一致。
  bool _trackListMode = false;

  BasicController get controller => widget.controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (BuildContext context, Widget? _) {
        final BasicViewState state = controller.state;
        return PopScope(
          canPop: state.phase == BasicPhase.library,
          onPopInvoked: (bool didPop) {
            if (didPop) {
              return;
            }
            if (state.phase == BasicPhase.lyrics) {
              unawaited(controller.closeLyrics());
              return;
            }
            if (state.phase == BasicPhase.detail) {
              unawaited(controller.back());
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
                final Widget surface = kind == OrientationKind.portrait
                    ? BasicHudSurface(
                        state: state,
                        ports: widget.resources.ports,
                        onAction: _onAction,
                        trackListMode: _trackListMode,
                      )
                    : _landscape(state, width, height);
                if (kind == OrientationKind.portrait) {
                  /// 竖屏：PortraitStage 注入同一套 stage 坐标（绘制与命中共用）。
                  return PortraitStage(child: surface);
                }
                return surface;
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
      trackListMode: _trackListMode,
    );
  }

  Future<void> _onAction(String action) async {
    final BasicController controller = this.controller;
    final BasicViewState state = controller.state;
    switch (action) {
      case 'archive:tab-mode':
        // Qt 的 Tab Mode 只切曲目表/标题模式，不动曲库与播放。
        setState(() {
          _trackListMode = !_trackListMode;
        });
        return;
      case 'player:open': {
        // Qt 播放条曲目区：打开当前曲目详情（详情页即本版的 song detail）。
        final SirenSong? current = state.song;
        if (current != null) {
          await controller.openSong(current);
        }
        return;
      }
      case 'music:open-all-siren':
        // Qt NativeHud.cpp:426 的「打开全部塞壬曲目」：本版始终就在塞壬曲库
        // 全量列表视图（唯一 lane），无需再跳转，显式忽略。
        return;
      case 'music:directory-info':
        // 专辑页本身即专辑详情（目录栈顶），Qt 的「查看专辑详情」无更深页面。
        return;
      case 'saved':
      case 'search':
        // 单 lane、无收藏/检索面板：空态按钮的 Qt action 没有对应真动作，
        // 不伪装跳转（真入口是列表本身的 Tab Mode 与曲目行）。
        return;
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
      case 'prev':
        await controller.previous();
        return;
      case 'player:next':
      case 'next':
        await controller.next();
        return;
      case 'player:lyrics':
        await controller.openLyrics();
        return;
      case 'player:lyrics-close':
        await controller.closeLyrics();
        return;
      case 'open':
        await _openIndex(state, basicSelectedItemIndex(state, basicLibraryItems(state)));
        return;
      case 'music:play-loaded':
        // 专辑页：播放该专辑第一首；资料库：播放列表第一项（专辑或曲目）。
        final SirenAlbum? loadedAlbum = state.album;
        if (state.phase == BasicPhase.detail && loadedAlbum != null && loadedAlbum.songs.isNotEmpty) {
          await controller.openSong(loadedAlbum.songs.first);
        } else if (basicLibraryItems(state).isNotEmpty) {
          await _openIndex(state, 0);
        }
        return;
      default:
        break;
    }
    if (action.startsWith('player:seek-fraction:')) {
      final double fraction =
          double.tryParse(action.substring('player:seek-fraction:'.length)) ?? double.nan;
      if (fraction.isFinite) {
        await controller.seekToFraction(fraction);
      }
      return;
    }
    if (action.startsWith('player:lyric-line:')) {
      final int index = int.tryParse(action.substring('player:lyric-line:'.length)) ?? -1;
      if (index >= 0 && index < state.lyrics.length && state.durationMs > 0) {
        await controller.seekToFraction(state.lyrics[index].startMs / state.durationMs);
      }
      return;
    }
    if (action.startsWith('music:index:')) {
      final int index = int.tryParse(action.substring(action.lastIndexOf(':') + 1)) ?? -1;
      await _openIndex(state, index);
      return;
    }
    // 'music:slot:$i' 在 Qt 里只是把档案卷轴跳到第 i 个物理位（NativeHud.cpp:476-486
    // 的 selectedPhysicalRow），不是「打开」。BasicViewState 没有行游标，
    // 因此这里保持无操作，绝不把槽位点击变成隐式打开。
    if (action == 'column-prev' || action == 'column-next') {
      await _cycleAlbum(state, action == 'column-next' ? 1 : -1);
      return;
    }

    /// 未接动作（音量：B 的 BasicAudioPort 无 volume 契约；点赞/模式切换：
    /// Siren 无账号与本地模式）保持无操作，绝不伪造状态。
  }

  Future<void> _openIndex(BasicViewState state, int index) async {
    final List<BasicListItem> items = basicLibraryItems(state);
    if (index < 0 || index >= items.length) {
      return;
    }
    final BasicListItem item = items[index];
    if (item.kind == 'album') {
      if (item.index < state.albums.length) {
        await controller.openAlbum(state.albums[item.index]);
      }
      return;
    }
    // 专辑页的曲目池是 album.songs；资料库首屏是 state.songs。
    final SirenAlbum? album = state.album;
    final List<SirenSong> pool =
        state.phase == BasicPhase.detail && album != null ? album.songs : state.songs;
    if (item.index < pool.length) {
      await controller.openSong(pool[item.index]);
    }
  }

  Future<void> _cycleAlbum(BasicViewState state, int delta) async {
    if (state.albums.isEmpty) {
      return;
    }
    final String currentId = state.album?.id ?? '';
    final int current = state.albums.indexWhere((SirenAlbum album) => album.id == currentId);
    final int next = current < 0 ? 0 : (current + delta) % state.albums.length;
    await controller.openAlbum(state.albums[next < 0 ? next + state.albums.length : next]);
  }
}

/// 生产环境 consent 端口：本 build 无地区探测通道，采用 fail-closed 的 cn 文案；
/// 记录未落盘前 [ConsentGate.backPressed] 返回 false，返回键被吞。
class _BasicConsentPorts implements ConsentPorts {
  ConsentRecord _record = const ConsentRecord.empty();

  @override
  ConsentRecord readRecord() => _record;

  @override
  void writeGrant(ConsentRegion region) {
    _record = ConsentRecord(granted: true, region: region);
  }

  @override
  Future<ConsentRegion> probeRegion() async {
    /// 塞壬唱片只在中国大陆发行；没有探测通道时不猜地区，直接走 CN 弹窗。
    return ConsentRegion.cn;
  }

  @override
  void startSdks(ConsentRegion region) {
    /// 本 build 未捆绑 Clarity / Bugly（Qt 版由宿主 JNI 注入），不启动任何 SDK。
  }

  @override
  void enterBusiness() {}

  @override
  void exitApp() {
    unawaited(SystemNavigator.pop());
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
