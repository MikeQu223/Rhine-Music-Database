import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/consent_gate.dart';
import 'package:rhine_music_database/basic/basic_app.dart';
import 'package:rhine_music_database/basic/basic_hud.dart';
import 'package:rhine_music_database/basic/basic_hud_resources.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/basic/platform_playback.dart';
import 'package:rhine_music_database/basic/siren_controller.dart';
import 'package:rhine_music_database/hud/portrait/portrait_pages_collection_likes.dart'
    show PortraitLikesRow;
import 'package:rhine_music_database/hud/portrait/portrait_pages_collection_playlists.dart'
    show PortraitPlaylistRow;
import 'package:rhine_music_database/basic/basic_settings_store.dart';
import 'package:rhine_music_database/hud/portrait/portrait_pages_gallery.dart'
    show PortraitGalleryTile;
import 'package:rhine_music_database/ui/pages/consent_page.dart';

/// 本文件钉住两件事：
/// 1. 公共隐私模块（ConsentGate / ConsentPage）**没有**被删，独立调用的语义不变；
///    只是 BasicApp 的预览不再拿它拦首屏（启动入口的测试见 runtime_startup_test.dart）。
/// 2. 曲库列表映射（basicLibraryItems / basicSelectedItemIndex / basicNavigationLeft）
///    与 Qt 的列表顺序、选中跟随、左侧栏宽度一致——启动之后点击能不能落到正确的
///    专辑/单曲，取决于这几个纯函数。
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

SirenAlbum _album() => SirenAlbum(
      id: 'album-1',
      name: '测试专辑',
      artist: '塞壬唱片',
      cover: '',
      songCount: 2,
      songs: <SirenSong>[_song('s1', '第一首'), _song('s2', '第二首')],
    );

SirenAlbum _albumNamed(String id, String name) => SirenAlbum(
      id: id,
      name: name,
      artist: '塞壬唱片',
      cover: '',
      songCount: 1,
      songs: <SirenSong>[_song('s1', '第一首')],
    );

class _FakeConsentPorts implements ConsentPorts {
  ConsentRecord record = const ConsentRecord.empty();
  final List<ConsentRegion> sdkStarts = <ConsentRegion>[];
  int entered = 0;
  int exits = 0;
  int probes = 0;

  @override
  ConsentRecord readRecord() => record;

  @override
  void writeGrant(ConsentRegion region) {
    record = ConsentRecord(granted: true, region: region);
  }

  @override
  Future<ConsentRegion> probeRegion() async {
    probes += 1;
    return ConsentRegion.cn;
  }

  @override
  void startSdks(ConsentRegion region) {
    sdkStarts.add(region);
  }

  @override
  void enterBusiness() {
    entered += 1;
  }

  @override
  void exitApp() {
    exits += 1;
  }
}

void main() {
  group('consent gate', () {
    testWidgets('start -> awaitingConsent -> approve -> proceeded', (WidgetTester tester) async {
      final _FakeConsentPorts ports = _FakeConsentPorts();
      final ConsentGate gate = ConsentGate(ports);

      final Future<void> starting = gate.start();
      expect(gate.phase, ConsentPhase.probing);
      await starting;
      expect(gate.phase, ConsentPhase.awaitingConsent);
      expect(gate.pendingRegion, ConsentRegion.cn);
      expect(ports.probes, 1);
      // 同意未落盘前宿主必须吞掉返回键。
      expect(gate.backPressed(), isFalse);

      gate.approve();
      expect(gate.phase, ConsentPhase.proceeded);
      expect(gate.snapshot.isProceeded, isTrue);
      expect(ports.record.granted, isTrue);
      expect(ports.record.region, ConsentRegion.cn);
      expect(ports.sdkStarts, <ConsentRegion>[ConsentRegion.cn]);
      expect(ports.entered, 1);
      expect(gate.backPressed(), isTrue);
    });

    testWidgets('decline -> declined (finishAffinity) and exitApp', (WidgetTester tester) async {
      final _FakeConsentPorts ports = _FakeConsentPorts();
      final ConsentGate gate = ConsentGate(ports);
      await gate.start();
      expect(gate.phase, ConsentPhase.awaitingConsent);

      // Qt ConsentActivity.java:126 finishAffinity()：这个相位就是 enum 里的 `declined`
      // （lib/app/consent_gate.dart:293-296）；terminated 是进程拆除，不是这次拒绝。
      gate.decline();
      expect(gate.phase, ConsentPhase.declined);
      expect(ports.exits, 1);
      expect(ports.record.granted, isFalse);
    });

    testWidgets('existing grant skips the dialog', (WidgetTester tester) async {
      final _FakeConsentPorts ports = _FakeConsentPorts()
        ..record = ConsentRecord(granted: true, region: ConsentRegion.cn);
      final ConsentGate gate = ConsentGate(ports);
      await gate.start();
      expect(gate.phase, ConsentPhase.proceeded);
      expect(gate.snapshot.regionProbeCount, 0);
    });

    testWidgets('ConsentPage approves once and reports onProceed', (WidgetTester tester) async {
      final _FakeConsentPorts ports = _FakeConsentPorts();
      final ConsentGate gate = ConsentGate(ports);
      var proceeded = 0;
      await tester.pumpWidget(MaterialApp(
        home: ConsentPage(
          gate: gate,
          businessEntry: BusinessEntryOwner.host,
          onProceed: () => proceeded += 1,
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text(kCnConsentApprove), findsOneWidget);

      await tester.tap(find.text(kCnConsentApprove));
      await tester.pumpAndSettle();
      expect(gate.snapshot.isProceeded, isTrue);
      expect(proceeded, 1);
    });
  });

  group('library items', () {
    test('the list is the selected lane; search puts albums before songs', () {
      // Qt MusicLibrary::libraryItems（Qt/src/MusicLibrary.cpp:212-214）=
      // `directory ? orderedSongs() : sourceItems(selectedLane)`：根列一次只有**一列**
      // 的条目，lane 3 = 全部歌曲（只有 song），lane 4 = 全部专辑（只有 album），
      // 只有 lane 0 的检索把 album 行排在 song 行前面。
      final BasicViewState library = BasicViewState(
        phase: BasicPhase.library,
        albums: <SirenAlbum>[_album()],
        songs: <SirenSong>[_song('s1', '第一首'), _song('s2', '第二首')],
        catalogLoaded: true,
      );
      expect(basicLibraryItems(library).map((BasicListItem item) => item.kind).toList(),
          <String>['song', 'song'], reason: '默认列 lane 3 = 全部歌曲');
      expect(
        basicLibraryItems(library.copyWith(selectedLane: 4))
            .map((BasicListItem item) => item.kind)
            .toList(),
        <String>['album'],
        reason: 'lane 4 = 全部专辑',
      );
      final List<BasicListItem> search = basicLibraryItems(
        library.copyWith(selectedLane: basicSearchLane, query: '塞壬'),
      );
      expect(search.map((BasicListItem item) => item.kind).toList(),
          <String>['album', 'song', 'song']);
      expect(search.first.index, 0);

      final BasicViewState detail = library.copyWith(
        phase: BasicPhase.detail,
        album: _album(),
        song: _song('s2', '第二首'),
      );
      final List<BasicListItem> detailItems = basicLibraryItems(detail);
      expect(detailItems.length, 2);
      expect(detailItems.every((BasicListItem item) => item.kind == 'song'), isTrue);
    });

    test('selection follows the playing song when it is in the list', () {
      final BasicViewState state = BasicViewState(
        phase: BasicPhase.library,
        songs: <SirenSong>[_song('s1', '第一首'), _song('s2', '第二首')],
        song: _song('s2', '第二首'),
      );
      final List<BasicListItem> items = basicLibraryItems(state);
      expect(items[basicSelectedItemIndex(state, items)].title, '第二首');
      expect(basicSelectedItemIndex(state, const <BasicListItem>[]), 0);
    });

    test('navigation left matches Qt NativeHud.cpp:408 width - 789', () {
      expect(basicNavigationLeft(1920), 1131);
      expect(basicNavigationLeft(1080), 291);
    });
  });

  // 「我的音乐」只投影当前上屏那一列（计划 Task 4 Step 4/Step 6）。
  //
  // 用**唯一的动作串**验证投影带的是原始全局 lane/index：卡片动作是
  // `music:result:<lane>:<index>`，lane 3 与 lane 4 的动作串只差 lane 段，
  // 所以只要投影被别的 lane 污染（例如共用一个缓存实例），动作串当场变形。
  // 这里不往 BasicApp 加任何公开诊断计数器：只看它交给 HUD 的那份真实列表。
  group('active saved projection', () {
    Future<_ProjectionController> pumpShell(
      WidgetTester tester, {
      required List<SirenSong> liked,
      required List<BasicLocalPlaylist> playlists,
      required List<SirenAlbum> albums,
    }) async {
      final _FakeAudio audio = _FakeAudio();
      final _ProjectionController controller = _ProjectionController(audio: audio)
        ..liked.addAll(liked)
        ..playlists.addAll(playlists)
        ..albums.addAll(albums)
        ..stateOverride = const BasicViewState(
          phase: BasicPhase.library,
          catalogLoaded: true,
        );
      await tester.binding.setSurfaceSize(const Size(1920, 1080));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(BasicApp(
        controller: controller,
        audio: audio,
        bundle: _StubGlyphBundle(),
        settingsPort: MemoryBasicSettingsPort(),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.byType(BasicHudSurface), findsOneWidget);
      return controller;
    }

    BasicHudSurface surface(WidgetTester tester) =>
        tester.widget<BasicHudSurface>(find.byType(BasicHudSurface));

    /// 直接走外壳交给 HUD 的公开回调（与 interaction_134_native_test 同一手法）。
    void fire(WidgetTester tester, String action) =>
        surface(tester).onAction(action);

    testWidgets('总览页不投影任何行/格：大列表不因打开面板而整份映射',
        (WidgetTester tester) async {
      await pumpShell(
        tester,
        liked: <SirenSong>[_song('s1', '第一首')],
        playlists: <BasicLocalPlaylist>[
          const BasicLocalPlaylist(id: 'p1', title: '歌单一', trackCount: 3),
        ],
        albums: <SirenAlbum>[_albumNamed('a1', '专辑一')],
      );
      fire(tester, 'mobile:mine');
      await tester.pump();

      final BasicHudSurface hud = surface(tester);
      expect(hud.savedOverview, isTrue);
      expect(hud.likedRows, isEmpty, reason: '总览不是喜欢列，不该投影行');
      expect(hud.playlistRows, isEmpty, reason: '总览不是歌单列，不该投影行');
      expect(hud.savedGalleryTiles, isEmpty, reason: '总览不是封面网格，不该投影格');

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('喜欢列只投影行表，动作仍是 music:result:1:<全局 index>',
        (WidgetTester tester) async {
      await pumpShell(
        tester,
        liked: <SirenSong>[_song('s1', '第一首'), _song('s2', '第二首')],
        playlists: <BasicLocalPlaylist>[
          const BasicLocalPlaylist(id: 'p1', title: '歌单一', trackCount: 3),
        ],
        albums: <SirenAlbum>[_albumNamed('a1', '专辑一')],
      );
      fire(tester, 'music:collection:1');
      await tester.pump();

      final BasicHudSurface hud = surface(tester);
      expect(hud.savedLane, 1);
      expect(hud.savedOverview, isFalse);
      expect(hud.likedRows.map((PortraitLikesRow row) => row.$1).toList(),
          <String>['第一首', '第二首']);
      expect(hud.likedRows.map((PortraitLikesRow row) => row.$3).toList(),
          <String>['03:00', '03:00'], reason: '时长为 180s 的真曲目格式');
      expect(hud.playlistRows, isEmpty, reason: '喜欢列不该顺带投影歌单行');
      expect(hud.savedGalleryTiles, isEmpty);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('歌单列只投影行表，动作仍是 music:result:2:<全局 index>',
        (WidgetTester tester) async {
      await pumpShell(
        tester,
        liked: <SirenSong>[_song('s1', '第一首')],
        playlists: <BasicLocalPlaylist>[
          const BasicLocalPlaylist(id: 'p1', title: '歌单一', trackCount: 3),
          const BasicLocalPlaylist(id: 'p2', title: '歌单二', trackCount: 0),
        ],
        albums: <SirenAlbum>[_albumNamed('a1', '专辑一')],
      );
      fire(tester, 'music:collection:2');
      await tester.pump();

      final BasicHudSurface hud = surface(tester);
      expect(hud.savedLane, 2);
      expect(hud.playlistRows.map((PortraitPlaylistRow row) => row.id).toList(),
          <String>['p1', 'p2']);
      expect(hud.playlistRows.map((PortraitPlaylistRow row) => row.trackCount).toList(),
          <int>[3, 0]);
      expect(hud.likedRows, isEmpty, reason: '歌单列不该顺带投影喜欢行');
      expect(hud.savedGalleryTiles, isEmpty);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('收藏歌单 lane3 与收藏专辑 lane4 各自投影、动作带各自全局 lane',
        (WidgetTester tester) async {
      await pumpShell(
        tester,
        liked: <SirenSong>[_song('s1', '第一首')],
        playlists: <BasicLocalPlaylist>[
          const BasicLocalPlaylist(id: 'p1', title: '歌单一', trackCount: 3),
        ],
        albums: <SirenAlbum>[_albumNamed('a1', '专辑一'), _albumNamed('a2', '专辑二')],
      );

      fire(tester, 'music:collection:3');
      await tester.pump();
      final BasicHudSurface lane3 = surface(tester);
      expect(lane3.savedLane, 3);
      expect(lane3.likedRows, isEmpty);
      expect(lane3.playlistRows, isEmpty, reason: 'lane 3 是网格页，不是行式歌单页');
      expect(lane3.savedGalleryTiles.map((PortraitGalleryTile tile) => tile.action).toList(),
          <String>['music:result:3:0'],
          reason: '收藏歌单动作串的 lane 段必须是 3');
      expect(lane3.savedGalleryTiles.single.playAction, 'mobile:play-collection:3:0');

      fire(tester, 'music:collection:4');
      await tester.pump();
      final BasicHudSurface lane4 = surface(tester);
      expect(lane4.savedLane, 4);
      expect(lane4.savedGalleryTiles.map((PortraitGalleryTile tile) => tile.action).toList(),
          <String>['music:result:4:0', 'music:result:4:1'],
          reason: '收藏专辑动作串的 lane 段必须是 4（lane3 缓存不得污染它）');
      expect(lane4.savedGalleryTiles.map((PortraitGalleryTile tile) => tile.title).toList(),
          <String>['专辑一', '专辑二']);

      // 回到 lane 3：缓存命中后动作串仍必须是 lane 3（不能沿用 lane 4 的投影）。
      fire(tester, 'music:collection:3');
      await tester.pump();
      final BasicHudSurface back = surface(tester);
      expect(back.savedGalleryTiles.map((PortraitGalleryTile tile) => tile.action).toList(),
          <String>['music:result:3:0'],
          reason: 'lane 3/4 各一份 identity 缓存，回切后动作串仍是 3');

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('源列表换成等长的新列表后投影重建（identity 不作长度键）',
        (WidgetTester tester) async {
      final _ProjectionController controller = await pumpShell(
        tester,
        liked: <SirenSong>[_song('s1', '第一首')],
        playlists: <BasicLocalPlaylist>[
          const BasicLocalPlaylist(id: 'p1', title: '歌单一', trackCount: 3),
        ],
        albums: <SirenAlbum>[_albumNamed('a1', '专辑一')],
      );
      fire(tester, 'music:collection:3');
      await tester.pump();
      expect(surface(tester).savedGalleryTiles.single.title, '歌单一');

      // 等长替换：还是**一张**歌单（长度不变），但换成了另一个列表对象、另一条标题。
      controller.playlists = <BasicLocalPlaylist>[
        const BasicLocalPlaylist(id: 'p9', title: '换过的歌单', trackCount: 3),
      ];
      controller.publish();
      await tester.pump();

      final BasicHudSurface hud = surface(tester);
      expect(hud.savedGalleryTiles.single.title, '换过的歌单',
          reason: '等长替换必须失效（长度相同不代表内容相同）');
      expect(hud.savedGalleryTiles.single.action, 'music:result:3:0');

      await tester.pumpWidget(const SizedBox());
    });
  });
}

/// 只记录、不碰平台的音频端口。
class _FakeAudio implements BasicAudioPort {
  final List<void Function(BasicAudioState)> _listeners =
      <void Function(BasicAudioState)>[];
  final BasicAudioState _state = BasicAudioState.idle;

  @override
  BasicAudioState get state => _state;

  @override
  void addListener(void Function(BasicAudioState) listener) =>
      _listeners.add(listener);

  @override
  void removeListener(void Function(BasicAudioState) listener) =>
      _listeners.remove(listener);

  @override
  Future<void> prepare(String url, {required int generation}) async {}

  @override
  Future<void> play({required int generation}) async {}

  @override
  Future<void> pause({required int generation}) async {}

  @override
  Future<void> seekTo(double positionMs, {required int generation}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

/// 不 boot（不起 ticker、不读网络）的 controller 替身：状态与三份源列表都可控，
/// 这样「投影了哪几列」是**唯一变量**，与真实曲库装载无关。
class _ProjectionController extends BasicController {
  _ProjectionController({required _FakeAudio audio}) : super(audio: audio);

  BasicViewState? stateOverride;
  final List<SirenSong> liked = <SirenSong>[];
  List<BasicLocalPlaylist> playlists = <BasicLocalPlaylist>[];
  List<SirenAlbum> albums = <SirenAlbum>[];
  final List<int> selectedLanes = <int>[];

  /// 真 controller 每次 publish 都换一个新的 `BasicViewState` 对象；这里同形，
  /// 但三份源列表是上面那几个**字段本身**，所以「换列表对象」= 换字段。
  @override
  BasicViewState get state => (stateOverride ?? super.state).copyWith(
        albums: albums,
        localPlaylists: playlists,
      );

  @override
  List<SirenSong> get likedSongs => liked;

  @override
  List<BasicLocalPlaylist> get localPlaylists => playlists;

  @override
  Future<void> boot() async {}

  @override
  Future<void> selectLane(int lane) async => selectedLanes.add(lane);

  /// 换掉源列表对象并通知一次，等价于真实 controller 的一次 publish。
  void publish() => notifyListeners();
}

/// 字形表桩：字体文件一律缺失（与 runtime_startup_test 同款）。
class _StubGlyphBundle extends AssetBundle {
  static const String _glyphTable =
      '{"light":{"units":1000,"ascent":1044,"descent":-282,"glyphs":{}}}';

  @override
  Future<ByteData> load(String key) async {
    throw FlutterError('测试资源包没有字体文件 $key');
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    if (key == basicGlyphTableAsset) {
      return _glyphTable;
    }
    if (key == basicLetteringAsset) {
      return '{}';
    }
    throw FlutterError('测试资源包缺少 $key');
  }
}
