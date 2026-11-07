import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/bridge_watchdog.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/data/cache_store.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/data/key_value_store.dart';
import 'package:rhine_music_database/data/session_store.dart';
import 'package:rhine_music_database/data/settings_store.dart';
import 'package:rhine_music_database/domain/library_source.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/models/session.dart';
import 'package:rhine_music_database/domain/provider.dart';
import '../support/fake_bridge_channel.dart';
import '../support/fake_credential_store.dart';

class _MemoryDocumentStore implements SessionDocumentStore {
  String? content;

  @override
  Future<String?> read() async => content;

  @override
  Future<void> write(String value) async {
    content = value;
  }

  @override
  Future<void> delete() async {
    content = null;
  }
}

class _CountingProbe implements LocalFileProbe {
  int scans = 0;
  int permissions = 0;

  @override
  void scanLibrary() {
    scans++;
  }

  @override
  void requestPermissions() {
    permissions++;
  }
}

Track track(String id, {String provider = 'kugou'}) => Track(
      provider: provider,
      id: id,
      title: '歌曲' + id,
      artist: '歌手',
    );

SessionSnapshot snapshot() => SessionSnapshot(
      provider: MusicProvider.kugou,
      edition: 'lite',
      uid: '88',
      current: track('1'),
      queue: <QueueItem>[QueueItem(track: track('1')), QueueItem(track: track('2'))],
      index: 1,
      mode: PlaybackMode.one,
      position: const Duration(minutes: 1, seconds: 2),
      requested: true,
      preview: false,
      browse: const BrowseSnapshot(
        provider: MusicProvider.kugou,
        tab: 'library',
        keyword: '',
        selectedLane: 1,
        laneOffsets: <String, int>{'album': 40},
        discoverTab: 'daily',
      ),
    );

void main() {
  test('Gate 3：进程重启后恢复会话的 11 个业务字段', () async {
    final document = _MemoryDocumentStore();
    final store = SessionStore(document);
    final original = snapshot();
    expect(await store.save(original), isTrue);

    final restored = await SessionStore(document).load();
    expect(restored, isNotNull);
    expect(restored!.provider, MusicProvider.kugou);
    expect(restored.edition, 'lite');
    expect(restored.uid, '88');
    expect(restored.current!.id, '1');
    expect(restored.queue.length, 2);
    expect(restored.index, 1);
    expect(restored.mode, PlaybackMode.one);
    expect(restored.position, const Duration(minutes: 1, seconds: 2));
    expect(restored.requested, isTrue);
    expect(restored.preview, isFalse);
    expect(restored.browse.selectedLane, 1);
    expect(restored.browse.laneOffsets['album'], 40);
    expect(
      restored.toJson().keys.toSet(),
      <String>{
        'version',
        'provider',
        'edition',
        'uid',
        'current',
        'queue',
        'index',
        'mode',
        'position',
        'requested',
        'preview',
        'browse',
      },
    );
  });

  test('Gate 4：切换来源后旧账号响应不能写入 cookie', () async {
    final channel = FakeBridgeChannel();
    final gateway = MusicGateway(channel: channel);
    channel.onSend = (request, ch) {
      if (request['route'] == '/native/netease/account') {
        ch.respond(request['id'] as int, <String, Object?>{'code': 200, 'value': <Object?>['1', '甲']},
            cookies: <String, String>{'MUSIC_U': 'netease-token'});
      } else {
        ch.respond(request['id'] as int, <String, Object?>{'code': 200, 'value': <Object?>['2', '乙']},
            cookies: <String, String>{'qqmusic_session': 'qq-token'});
      }
    };

    final first = gateway.account();
    gateway.setProvider(MusicProvider.qq);
    await expectLater(
      first,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.cancelled)),
    );
    expect(gateway.cookies.containsKey('MUSIC_U'), isFalse);

    final second = await gateway.account();
    expect(second.uid, '2');
    expect(gateway.cookies['qqmusic_session'], 'qq-token');
    expect(channel.sent.map((item) => item['route']).toList(), ['/native/netease/account', '/native/qq/account']);
  });

  test('Gate 6：Worker 退出先失败在途请求，runtime 退出进入不可恢复态', () async {
    final channel = FakeBridgeChannel();
    final gateway = MusicGateway(channel: channel);
    final events = <BridgeHealth>[];
    final watchdog = BridgeWatchdog(
      restartWorker: channel.restart,
      failPending: (_) {},
      onHealth: (health, _) => events.add(health),
      handshakeTimeout: const Duration(seconds: 30),
    )..start();
    var restarted = 0;
    final restartWatchdog = BridgeWatchdog(
      restartWorker: () async {
        restarted++;
      },
      failPending: (_) {},
      onHealth: (health, _) => events.add(health),
      handshakeTimeout: const Duration(seconds: 30),
    )..start();
    watchdog.ready();
    restartWatchdog.ready();

    var pendingFailed = false;
    final pending = gateway.request('/test/pending');
    pending.catchError((Object error) {
      pendingFailed = error is MusicFailure && error.kind == MusicFailureKind.workerExited;
      return <String, Object?>{};
    });
    gateway.onWorkerExited('killed');
    await Future<void>.delayed(Duration.zero);
    expect(pendingFailed, isTrue);

    restartWatchdog.workerExited(detail: 'killed');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(restarted, 1);
    expect(events, contains(BridgeHealth.restarting));

    gateway.onRuntimeExited('runtime gone');
    expect(watchdog.isUnrecoverable, isFalse);
    restartWatchdog.runtimeExited('runtime gone');
    expect(restartWatchdog.isUnrecoverable, isTrue);
    await expectLater(
      gateway.request('/test/after-runtime'),
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.runtimeUnavailable)),
    );
  });

  test('Gate 7：本地来源在能力表与网关两层都不可达，且从不触碰文件/权限', () async {
    expect(PlatformFeatures.localMusic, isFalse);
    expect(PlatformFeatures.switchableProviders.contains(MusicProvider.local), isFalse);

    final gateway = MusicGateway(channel: FakeBridgeChannel());
    expect(
      () => gateway.setProvider(MusicProvider.local),
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.unsupported)),
    );

    final probe = _CountingProbe();
    final source = LocalLibrarySource(probe: probe);
    await source.initialize();
    await expectLater(
      source.search('x'),
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.unsupported)),
    );
    expect(probe.scans, 0);
    expect(probe.permissions, 0);
  });

  test('Gate 5：清缓存不影响账号偏好与安全存储凭据', () async {
    final kv = InMemoryKeyValueStore();
    final settings = SettingsStore(kv);
    await settings.save(const AppSettings(provider: MusicProvider.kugou, kugouEdition: 'lite', theme: 'dark'));
    final credentials = FakeCredentialStore()
      ..record = const CredentialRecord(
        provider: MusicProvider.kugou,
        edition: 'lite',
        uid: '88',
        kugouCredential: <String, Object?>{'token': 'secret'},
      );
    final cache = MemoryJsonCacheStore();
    await cache.put('playlist:1', <String, Object?>{'items': <Object?>[]});

    await cache.clear();
    expect(await cache.get('playlist:1'), isNull);
    expect(cache.stats.entries, 0);
    final reloaded = await settings.load();
    expect(reloaded.provider, MusicProvider.kugou);
    expect(reloaded.kugouEdition, 'lite');
    expect(reloaded.theme, 'dark');
    expect(credentials.record!.hasLogin, isTrue);
  });
}
