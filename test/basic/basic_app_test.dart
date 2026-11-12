import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/consent_gate.dart';
import 'package:rhine_music_database/basic/basic_app.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/basic/basic_hud.dart';
import 'package:rhine_music_database/ui/pages/consent_page.dart';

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
  // 注意：BasicApp（预览入口）已经不再挂 ConsentGate —— 现场要求移除尚未接遥测的启动弹窗，
  // 入口不变量由 test/basic/runtime_startup_test.dart 守。本组只测 ConsentGate 库自身，
  // 该库仍被正式 App 使用（见 test/app/consent_gate_test.dart 与 test/ui/consent_test.dart）。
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

    testWidgets('decline -> terminated and exitApp', (WidgetTester tester) async {
      final _FakeConsentPorts ports = _FakeConsentPorts();
      final ConsentGate gate = ConsentGate(ports);
      await gate.start();
      expect(gate.phase, ConsentPhase.awaitingConsent);

      gate.decline();
      expect(gate.phase, ConsentPhase.terminated);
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
    test('albums come before songs and detail shows the album track list', () {
      final BasicViewState library = BasicViewState(
        phase: BasicPhase.library,
        albums: <SirenAlbum>[_album()],
        songs: <SirenSong>[_song('s1', '第一首'), _song('s2', '第二首')],
        catalogLoaded: true,
      );
      final List<BasicListItem> items = basicLibraryItems(library);
      expect(items.map((BasicListItem item) => item.kind).toList(),
          <String>['album', 'song', 'song']);
      expect(items.first.index, 0);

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

  group('preview action notices', () {
    // BasicApp 的兜底文案是纯函数，可以离线断言：HUD 发出的每个命中要么真做事，
    // 要么落到这里给一条可见提示。这里锁的是"不静默"这一条语义。
    const List<String> knownHits = <String>[
      'settings',
      'saved',
      'music:open-all-siren',
      'column-prev',
      'column-next',
      'prev',
      'next',
      'player:mode',
      'player:lyrics-sources',
      'player:lyrics-offset',
      'music:enqueue',
      'music:play-next',
      'music:artist:0',
      'music:like',
      'music:like-current',
      'music:add-to-playlist',
      'music:official',
      'music:preview',
      'music:remove-track',
      'music:directory-info',
      'archive:tab-mode',
      'discover',
    ];

    test('every known hit answers with its own text, not the fallback', () {
      for (final String action in knownHits) {
        final String notice = basicActionNotice(action);
        expect(notice, isNotEmpty, reason: action);
        // 兜底文案会把动作原文回显进来；已知命中必须有自己的说明。
        expect(notice.contains(action), isFalse, reason: action);
        expect(notice.startsWith('未识别的操作'), isFalse, reason: action);
      }
    });

    test('parameterised hits answer per class, not per value', () {
      expect(basicActionNotice('music:album-track:3'),
          basicActionNotice('music:album-track:29'));
      expect(basicActionNotice('quality:open'), contains('音质'));
      expect(basicActionNotice('player:volume-fraction:0.42'), contains('音量'));
      expect(basicActionNotice('archive-mask-strength'), contains('归档遮罩'));
    });

    test('tab: hits explain the fixed tab page and ignore the suffix', () {
      expect(basicActionNotice('tab:notes'), contains('本预览版详情固定为歌曲百科'));
      expect(basicActionNotice('tab:overview'), basicActionNotice('tab:history'));
    });

    test('unknown hits are echoed back instead of swallowed', () {
      final String notice = basicActionNotice('music:activate');
      expect(notice, contains('未识别的操作'));
      expect(notice, contains('music:activate'));
    });
  });
}
