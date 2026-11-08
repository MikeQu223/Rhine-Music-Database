import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/session_store.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/persistence/session_persistence.dart';

class FakeSessionDocumentStore implements SessionDocumentStore {
  FakeSessionDocumentStore([this.content]);

  String? content;
  String? Function(int read)? readContent;
  int reads = 0;
  int writes = 0;
  bool failRead = false;
  int failuresRemaining = 0;
  Completer<void>? readGate;
  Completer<void>? writeGate;
  final List<String> written = <String>[];

  @override
  Future<String?> read() async {
    final int index = reads++;
    final Completer<void>? gate = readGate;
    if (gate != null) {
      await gate.future;
    }
    if (failRead) {
      throw StateError('read failed');
    }
    return readContent?.call(index) ?? content;
  }

  @override
  Future<void> write(String value) async {
    writes++;
    final Completer<void>? gate = writeGate;
    if (gate != null) {
      writeGate = null;
      await gate.future;
    }
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('write failed');
    }
    content = value;
    written.add(value);
  }

  @override
  Future<void> delete() async {
    content = null;
  }
}

Track makeTrack(
  String id, {
  MusicProvider provider = MusicProvider.netease,
  Map<String, Object?> extra = const <String, Object?>{},
}) =>
    Track(
      provider: provider.wire,
      id: id,
      title: 'Track ' + id,
      artist: 'Artist',
      duration: const Duration(seconds: 30),
      extra: extra,
    );

SessionSnapshot makePlayback({
  MusicProvider provider = MusicProvider.netease,
  String? currentId = 'current',
  List<String> queueIds = const <String>['queue-a', 'queue-b'],
  int index = 0,
  PlaybackMode mode = PlaybackMode.all,
  Duration position = Duration.zero,
  bool requested = false,
  bool preview = false,
}) =>
    SessionSnapshot(
      provider: provider,
      current: currentId == null ? null : makeTrack(currentId, provider: provider),
      queue: queueIds
          .map((String id) => QueueItem(track: makeTrack(id, provider: provider)))
          .toList(growable: false),
      index: index,
      mode: mode,
      position: position,
      requested: requested,
      preview: preview,
    );

SessionSnapshot ownedSnapshot({
  MusicProvider provider = MusicProvider.netease,
  String edition = 'standard',
  String uid = 'user-1',
  String? currentId = 'current',
  List<String> queueIds = const <String>['queue-a', 'queue-b'],
  int index = 0,
  PlaybackMode mode = PlaybackMode.all,
  Duration position = Duration.zero,
  bool requested = false,
  bool preview = false,
  BrowseSnapshot? browse,
}) =>
    makePlayback(
      provider: provider,
      currentId: currentId,
      queueIds: queueIds,
      index: index,
      mode: mode,
      position: position,
      requested: requested,
      preview: preview,
    ).copyWith(
      edition: edition,
      uid: uid,
      browse: browse,
    );

SessionSnapshot? decode(String? raw) =>
    raw == null ? null : SessionSnapshot.fromJson(jsonDecode(raw));

void main() {
  group('SessionScope', () {
    test('normalizes non-Kugou editions and trims uid', () {
      final SessionScope kugou = SessionScope.fromAccountScope(
        AccountScope.kugou(KugouEdition.concept),
        uid: '  42  ',
      );
      expect(kugou.uid, '42');
      expect(kugou.effectiveEdition, KugouEdition.concept);

      final SessionScope netease = SessionScope.fromAccountScope(
        AccountScope.forProvider(
          MusicProvider.netease,
          edition: KugouEdition.concept,
        ),
        uid: ' guest ',
      );
      expect(netease.uid, 'guest');
      expect(netease.effectiveEdition, KugouEdition.standard);
      expect(
        netease.sameOwner(const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.concept,
          uid: 'guest',
        )),
        isTrue,
      );
    });
  });

  group('capture', () {
    test('stamps scope and preserves every snapshot field', () {
      final BrowseSnapshot browse = BrowseSnapshot(
        provider: MusicProvider.kugou,
        tab: 'search',
        keyword: 'night',
        searchKind: 'album',
        selectedLane: '2',
        laneOffsets: const <String, int>{'2': 40},
        discoverTab: 'new-songs',
        discoverOffset: 20,
        discoverCategory: '内地',
        newSongArea: '5',
        current: makeTrack('browse-current', provider: MusicProvider.kugou),
      );
      final SessionSnapshot source = ownedSnapshot(
        provider: MusicProvider.kugou,
        edition: 'lite',
        uid: 'user-1',
        index: 1,
        mode: PlaybackMode.shuffle,
        position: const Duration(milliseconds: 42000),
        requested: true,
        preview: true,
        browse: browse,
      );
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => source,
        readScope: () => const SessionScope(
          provider: MusicProvider.kugou,
          edition: KugouEdition.concept,
          uid: 'user-1',
        ),
        readBrowse: () => browse,
      );

      final SessionSnapshot captured = controller.capture();

      expect(captured, source);
      expect(captured.version, SessionSnapshot.schemaVersion);
      expect(captured.edition, 'lite');
      expect(captured.uid, 'user-1');
      expect(captured.requested, isTrue);
      expect(captured.preview, isTrue);
      expect(captured.browse, browse);
    });

    test('drops old playback when scope changes and keeps dropping it', () {
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-1',
      );
      SessionSnapshot playback = makePlayback(currentId: 'old-current');
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => playback,
        readScope: () => scope,
      );

      expect(controller.capture().current?.id, 'old-current');

      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-2',
      );
      final SessionSnapshot switched = controller.capture();
      expect(switched.uid, 'user-2');
      expect(switched.current, isNull);
      expect(switched.queue, isEmpty);
      expect(switched.requested, isFalse);
      expect(switched.preview, isFalse);

      final SessionSnapshot capturedAgain = controller.capture();
      expect(capturedAgain.current, isNull);
      expect(capturedAgain.queue, isEmpty);

      // 旧队列自动切歌后指纹发生变化，仍不能放行；必须等显式播放意图。
      playback = makePlayback(currentId: 'old-queue-next');
      final SessionSnapshot stillDiscarded = controller.capture();
      expect(stillDiscarded.current, isNull);
      expect(stillDiscarded.queue, isEmpty);

      controller.noteUserIntent(playbackChanged: true);
      playback = makePlayback(currentId: 'new-current');
      final SessionSnapshot replaced = controller.capture();
      expect(replaced.uid, 'user-2');
      expect(replaced.current?.id, 'new-current');
      expect(replaced.queue.length, 2);
    });

    test('sanitizes credential keys from track and browse extras', () async {
      final Track secret = makeTrack(
        'secret',
        extra: const <String, Object?>{
          'token': 'secret-token',
          'cookie': 'secret-cookie',
          'password': 'secret-password',
          'playbackKey': 'keep-me',
        },
      );
      final SessionSnapshot playback = SessionSnapshot(
        provider: MusicProvider.netease,
        current: secret,
        queue: <QueueItem>[QueueItem(track: secret)],
        index: 0,
      );
      final BrowseSnapshot browse = BrowseSnapshot(
        provider: MusicProvider.netease,
        current: secret,
      );
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => playback,
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
        readBrowse: () => browse,
      );

      final SessionSnapshot captured = controller.capture();
      expect(captured.current?.extra, const <String, Object?>{'playbackKey': 'keep-me'});
      expect(captured.queue.single.track.extra, const <String, Object?>{'playbackKey': 'keep-me'});
      expect(captured.browse.current?.extra, const <String, Object?>{'playbackKey': 'keep-me'});

      await controller.requestSave();
      final String raw = document.content!;
      expect(raw.contains('secret-token'), isFalse);
      expect(raw.contains('secret-cookie'), isFalse);
      expect(raw.contains('secret-password'), isFalse);
      final Map<String, dynamic> map = jsonDecode(raw) as Map<String, dynamic>;
      expect(
        map.keys.toSet(),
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

    test('sanitizes credentials nested in extra maps and lists', () async {
      final Track secret = makeTrack(
        'nested-secret',
        extra: const <String, Object?>{
          'headers': <String, Object?>{
            'Authorization': 'Bearer nested',
            'cookie': 'nested-cookie',
            'keep': 'header',
          },
          'items': <Object?>[
            <String, Object?>{'token': 'list-token', 'keep': 'list'},
            'plain',
          ],
          'keep': 'top',
        },
      );
      final SessionSnapshot playback = SessionSnapshot(
        provider: MusicProvider.netease,
        current: secret,
        queue: <QueueItem>[QueueItem(track: secret)],
      );
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => playback,
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      await controller.requestSave();
      final String raw = document.content!;
      expect(raw.contains('Bearer nested'), isFalse);
      expect(raw.contains('nested-cookie'), isFalse);
      expect(raw.contains('list-token'), isFalse);
      expect(raw.contains('"keep":"top"'), isTrue);

      final SessionSnapshot saved = decode(raw)!;
      final Map<String, Object?> extra = saved.current!.extra;
      expect(extra['keep'], 'top');
      final Map<String, Object?> headers =
          extra['headers']! as Map<String, Object?>;
      expect(headers['keep'], 'header');
      expect(headers.containsKey('Authorization'), isFalse);
      expect(headers.containsKey('cookie'), isFalse);
      final List<Object?> items = extra['items']! as List<Object?>;
      expect(items[1], 'plain');
      expect((items[0]! as Map<String, Object?>)['keep'], 'list');
    });

    test('clears a foreign browse inherited from playback', () {
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(FakeSessionDocumentStore()),
        capturePlayback: () => makePlayback(
          provider: MusicProvider.kugou,
          currentId: 'kugou-current',
        ),
        readScope: () => const SessionScope(
          provider: MusicProvider.kugou,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      final SessionSnapshot captured = controller.capture();

      expect(captured.browse.provider, MusicProvider.kugou);
      expect(captured.browse.keyword, isEmpty);
    });

    test('clears the conservative discard after explicit playback intent', () {
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-1',
      );
      final SessionSnapshot playback = makePlayback(currentId: 'same-track');
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(FakeSessionDocumentStore()),
        capturePlayback: () => playback,
        readScope: () => scope,
      );

      expect(controller.capture().current?.id, 'same-track');

      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-2',
      );
      expect(controller.capture().current, isNull);

      controller.noteUserIntent(playbackChanged: true);
      final SessionSnapshot replayed = controller.capture();
      expect(replayed.uid, 'user-2');
      expect(replayed.current?.id, 'same-track');
    });

    test('keeps discarding across an empty capture until explicit intent', () {
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-1',
      );
      SessionSnapshot playback = makePlayback(currentId: 'old-a');
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(FakeSessionDocumentStore()),
        capturePlayback: () => playback,
        readScope: () => scope,
      );

      expect(controller.capture().current?.id, 'old-a');

      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-2',
      );
      playback = makePlayback(currentId: null, queueIds: const <String>[]);
      expect(controller.capture().current, isNull);

      // 旧队列在空 capture 之后恢复，不能因指纹从 null 变为内容而放行。
      playback = makePlayback(currentId: 'old-a-next');
      expect(controller.capture().current, isNull);

      controller.noteUserIntent(playbackChanged: true);
      expect(controller.capture().current?.id, 'old-a-next');
    });

    test('honors explicit playback intent before the first capture after a switch', () {
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-1',
      );
      final SessionSnapshot playback = makePlayback(currentId: 'new-track');
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(FakeSessionDocumentStore()),
        capturePlayback: () => playback,
        readScope: () => scope,
      );

      expect(controller.capture().current?.id, 'new-track');
      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-2',
      );
      controller.noteUserIntent(playbackChanged: true);

      final SessionSnapshot captured = controller.capture();
      expect(captured.uid, 'user-2');
      expect(captured.current?.id, 'new-track');
      expect(captured.queue.length, 2);
    });
  });

  group('save chain', () {
    test('serializes FIFO and coalesces pending saves to the latest state', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      SessionSnapshot playback = makePlayback(currentId: 'old-current');
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => playback,
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      final Completer<void> gate = Completer<void>();
      document.writeGate = gate;
      final Future<void> first = controller.requestSave();
      expect(document.writes, 1);
      expect(controller.isSaving, isTrue);

      playback = makePlayback(
        currentId: 'new-current',
        mode: PlaybackMode.one,
        position: const Duration(seconds: 9),
      );
      final Future<void> second = controller.requestSave();

      gate.complete();
      await Future.wait(<Future<void>>[first, second]);

      expect(document.writes, 2);
      expect(document.written.length, 2);
      final SessionSnapshot saved = decode(document.content)!;
      expect(saved.current?.id, 'new-current');
      expect(saved.mode, PlaybackMode.one);
      expect(saved.position, const Duration(seconds: 9));
      expect(controller.isSaving, isFalse);
    });

    test('reports write failure, isolates a throwing sink, and resumes FIFO', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      final List<SessionPersistenceError> errors = <SessionPersistenceError>[];
      SessionSnapshot playback = makePlayback(currentId: 'first');
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => playback,
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
        onError: (SessionPersistenceError error) {
          errors.add(error);
          throw StateError('sink failed');
        },
      );

      document.failuresRemaining = 1;
      await controller.requestSave();
      expect(errors.length, 1);
      expect(errors.single.message, 'session.write-failed');
      expect(errors.single.cause, isA<StateError>());
      expect(controller.lastError?.message, 'session.write-failed');

      playback = makePlayback(currentId: 'second');
      await controller.requestSave();
      expect(document.writes, 2);
      expect(document.written.length, 1);
      expect(decode(document.content)?.current?.id, 'second');
      expect(controller.isSaving, isFalse);
    });

    test('reports a too-large result without poisoning later saves', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      final List<SessionPersistenceError> errors = <SessionPersistenceError>[];
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document, maxBytes: 1),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
        onError: errors.add,
      );

      await controller.requestSave();
      await controller.requestSave();
      expect(errors.length, 2);
      expect(errors.first.message, 'session.too-large');
      expect(document.writes, 0);
      expect(controller.isSaving, isFalse);
    });

    test('flush waits for the active chain', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      final Completer<void> gate = Completer<void>();
      document.writeGate = gate;
      final Future<void> save = controller.requestSave();
      bool flushed = false;
      final Future<void> flush = controller.flush().then((_) {
        flushed = true;
      });

      await Future<void>.delayed(Duration.zero);
      expect(flushed, isFalse);
      gate.complete();
      await save;
      await flush;
      expect(flushed, isTrue);
      expect(controller.isSaving, isFalse);
    });

    test('dispose flushes queued work and refuses new saves', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      SessionSnapshot playback = makePlayback(currentId: 'before-dispose');
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => playback,
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      final Completer<void> gate = Completer<void>();
      document.writeGate = gate;
      final Future<void> save = controller.requestSave();
      final Future<void> disposed = controller.dispose();
      expect(controller.isDisposed, isTrue);

      playback = makePlayback(currentId: 'after-dispose');
      await controller.requestSave();
      expect(document.writes, 1);

      gate.complete();
      await disposed;
      await save;
      expect(document.written.length, 1);
      expect(decode(document.content)?.current?.id, 'before-dispose');
      expect(controller.isSaving, isFalse);

      await controller.requestSave();
      expect(document.writes, 1);
    });
  });

  group('restore', () {
    test('does not attribute old playback after a rejected restore', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot(uid: 'user-a').toJson()),
      );
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-a',
      );
      final SessionSnapshot playback = makePlayback(currentId: 'old-a');
      final BrowseSnapshot browse = const BrowseSnapshot(
        provider: MusicProvider.netease,
        keyword: 'old-browse',
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => playback,
        readScope: () => scope,
        readBrowse: () => browse,
      );

      expect(controller.capture().current?.id, 'old-a');

      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-b',
      );
      bool applied = false;
      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
        },
      );

      expect(result.outcome, SessionRestoreOutcome.rejectedAccount);
      expect(applied, isFalse);

      final SessionSnapshot captured = controller.capture();
      expect(captured.uid, 'user-b');
      expect(captured.current, isNull);
      expect(captured.queue, isEmpty);
      expect(captured.browse.keyword, isEmpty);
    });

    test('drops old playback after a rejected restore without a prior capture', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot(uid: 'user-a').toJson()),
      );
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-a',
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(currentId: 'old-a'),
        readScope: () => scope,
      );

      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-b',
      );
      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {},
      );
      expect(result.outcome, SessionRestoreOutcome.rejectedAccount);

      final SessionSnapshot captured = controller.capture();
      expect(captured.uid, 'user-b');
      expect(captured.current, isNull);
      expect(captured.queue, isEmpty);
    });

    test('flushes a queued save before loading and applying', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(currentId: 'before-restore'),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      final Completer<void> gate = Completer<void>();
      document.writeGate = gate;
      final Future<void> save = controller.requestSave();
      expect(document.writes, 1);

      bool applied = false;
      final Future<SessionRestoreResult> pending = controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(document.reads, 0);
      expect(applied, isFalse);

      gate.complete();
      await save;
      final SessionRestoreResult result = await pending;
      expect(applied, isTrue);
      expect(result.outcome, SessionRestoreOutcome.restored);
    });

    test('reports staleScope when the scope changes during async apply', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot(uid: 'user-a').toJson()),
      );
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-a',
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => scope,
      );
      final Completer<void> applyStarted = Completer<void>();
      final Completer<void> gate = Completer<void>();
      bool applied = false;

      final Future<SessionRestoreResult> pending = controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
          applyStarted.complete();
          await gate.future;
        },
      );
      await applyStarted.future;
      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-b',
      );
      gate.complete();

      final SessionRestoreResult result = await pending;
      expect(applied, isTrue);
      expect(result.outcome, SessionRestoreOutcome.staleScope);
    });

    test('treats an unknown non-Kugou edition as standard', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot(edition: 'future').toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      bool applied = false;

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
        },
      );

      expect(result.outcome, SessionRestoreOutcome.restored);
      expect(applied, isTrue);
    });

    test('restores a fully preserved snapshot', () async {
      final BrowseSnapshot browse = BrowseSnapshot(
        provider: MusicProvider.kugou,
        tab: 'search',
        keyword: 'night',
        searchKind: 'album',
        selectedLane: '2',
        laneOffsets: const <String, int>{'2': 40},
        discoverTab: 'new-songs',
        discoverOffset: 20,
        discoverCategory: '内地',
        newSongArea: '5',
        current: makeTrack('browse', provider: MusicProvider.kugou),
      );
      final SessionSnapshot source = ownedSnapshot(
        provider: MusicProvider.kugou,
        edition: 'lite',
        uid: 'user-1',
        index: 1,
        mode: PlaybackMode.shuffle,
        position: const Duration(milliseconds: 42000),
        requested: true,
        preview: true,
        browse: browse,
      );
      final FakeSessionDocumentStore document =
          FakeSessionDocumentStore(jsonEncode(source.toJson()));
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.kugou,
          edition: KugouEdition.concept,
          uid: 'user-1',
        ),
      );
      SessionSnapshot? applied;

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = snapshot;
        },
      );

      expect(result.outcome, SessionRestoreOutcome.restored);
      expect(result.restored, isTrue);
      expect(applied, source);
      expect(result.snapshot, source);
      expect(result.snapshot?.requested, isTrue);
      expect(result.snapshot?.preview, isTrue);
      expect(result.snapshot?.mode, PlaybackMode.shuffle);
      expect(result.snapshot?.position, const Duration(milliseconds: 42000));
      expect(result.snapshot?.browse, browse);
    });

    test('rejects a scope change that lands during load', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-1',
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => scope,
      );
      final Completer<void> gate = Completer<void>();
      document.readGate = gate;
      bool applied = false;

      final Future<SessionRestoreResult> pending = controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
        },
      );
      await Future<void>.delayed(Duration.zero);
      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-2',
      );
      gate.complete();

      final SessionRestoreResult result = await pending;
      expect(result.outcome, SessionRestoreOutcome.staleScope);
      expect(applied, isFalse);
    });

    test('rejects a user intent that lands during load', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      final Completer<void> gate = Completer<void>();
      document.readGate = gate;
      bool applied = false;

      final Future<SessionRestoreResult> pending = controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
        },
      );
      await Future<void>.delayed(Duration.zero);
      controller.noteUserIntent();
      gate.complete();

      final SessionRestoreResult result = await pending;
      expect(result.outcome, SessionRestoreOutcome.staleUserIntent);
      expect(applied, isFalse);
    });

    test('rejects the same provider with a different uid', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot(uid: 'user-2').toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      bool applied = false;

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
        },
      );

      expect(result.outcome, SessionRestoreOutcome.rejectedAccount);
      expect(result.snapshot?.uid, 'user-2');
      expect(applied, isFalse);
    });

    test('rejects a different Kugou edition', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot(
          provider: MusicProvider.kugou,
          edition: 'standard',
          uid: 'user-1',
        ).toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.kugou,
          edition: KugouEdition.concept,
          uid: 'user-1',
        ),
      );
      bool applied = false;

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
        },
      );

      expect(result.outcome, SessionRestoreOutcome.rejectedEdition);
      expect(applied, isFalse);
    });

    test('rejects a different provider', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot(
          provider: MusicProvider.qq,
          uid: 'user-1',
        ).toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      bool applied = false;

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
        },
      );

      expect(result.outcome, SessionRestoreOutcome.rejectedProvider);
      expect(applied, isFalse);
    });

    test('returns noSnapshot for an empty file', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {},
      );

      expect(result.outcome, SessionRestoreOutcome.noSnapshot);
    });

    test('reports staleUserIntent when intent changes during async apply', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      final Completer<void> gate = Completer<void>();
      bool applied = false;

      final Future<SessionRestoreResult> pending = controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applied = true;
          controller.noteUserIntent();
          await gate.future;
        },
      );
      await Future<void>.delayed(Duration.zero);
      gate.complete();

      final SessionRestoreResult result = await pending;
      expect(applied, isTrue);
      expect(result.outcome, SessionRestoreOutcome.staleUserIntent);
      expect(result.snapshot, ownedSnapshot());
    });

    test('reports a read failure and still allows a later save', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      document.failRead = true;
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(currentId: 'after-read-failure'),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {},
      );
      expect(result.outcome, SessionRestoreOutcome.readFailed);
      expect(result.error?.message, 'session.restore-read-failed');

      await controller.requestSave();
      expect(decode(document.content)?.current?.id, 'after-read-failure');
    });

    test('reports an apply failure and saves a discarded playback', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      SessionSnapshot playback = makePlayback(currentId: 'before-apply');
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => playback,
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {
          playback = makePlayback(currentId: 'half-applied');
          throw StateError('apply failed');
        },
      );
      expect(result.outcome, SessionRestoreOutcome.applyFailed);
      expect(result.error?.message, 'session.restore-apply-failed');
      expect(controller.capture().current, isNull);

      await controller.requestSave();
      final SessionSnapshot saved = decode(document.content)!;
      expect(saved.current, isNull);
      expect(saved.queue, isEmpty);
    });

    test('discards uncertain playback when the post-apply scope read fails', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      int scopeReads = 0;
      final SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-1',
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(currentId: 'maybe-half-applied'),
        readScope: () {
          scopeReads++;
          if (scopeReads == 3) {
            throw StateError('post-apply scope read failed');
          }
          return scope;
        },
      );

      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {},
      );
      expect(result.outcome, SessionRestoreOutcome.readFailed);
      expect(result.error?.message, 'session.restore-scope-failed');

      final SessionSnapshot captured = controller.capture();
      expect(captured.current, isNull);
      expect(captured.queue, isEmpty);
    });

    test('shares a single restore when called concurrently', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      final Completer<void> gate = Completer<void>();
      document.readGate = gate;
      int applies = 0;
      Future<void> apply(SessionSnapshot snapshot) async {
        applies++;
      }

      Future<SessionRestoreResult> start() => controller.restore(apply: apply);
      final Future<SessionRestoreResult> first = start();
      final Future<SessionRestoreResult> second = start();
      await Future<void>.delayed(Duration.zero);
      expect(document.reads, 1);

      gate.complete();
      final List<SessionRestoreResult> results =
          await Future.wait(<Future<SessionRestoreResult>>[first, second]);
      expect(applies, 1);
      for (final SessionRestoreResult result in results) {
        expect(result.outcome, SessionRestoreOutcome.restored);
      }
    });

    test('serializes concurrent restores with different apply callbacks', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      final Completer<void> gate = Completer<void>();
      document.readGate = gate;
      int firstApplies = 0;
      int secondApplies = 0;

      final Future<SessionRestoreResult> first = controller.restore(
        apply: (SessionSnapshot snapshot) async {
          firstApplies++;
        },
      );
      final Future<SessionRestoreResult> second = controller.restore(
        apply: (SessionSnapshot snapshot) async {
          secondApplies++;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(document.reads, 1);

      gate.complete();
      final List<SessionRestoreResult> results =
          await Future.wait(<Future<SessionRestoreResult>>[first, second]);
      expect(document.reads, 2);
      expect(firstApplies, 1);
      expect(secondApplies, 1);
      for (final SessionRestoreResult result in results) {
        expect(result.outcome, SessionRestoreOutcome.restored);
      }
    });

    test('runs a different-scope restore after the in-flight restore', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore();
      document.readContent = (int read) => jsonEncode(
            (read == 0
                    ? ownedSnapshot(uid: 'user-a')
                    : ownedSnapshot(uid: 'user-b'))
                .toJson(),
          );
      SessionScope scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-a',
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => scope,
      );
      final Completer<void> gate = Completer<void>();
      document.readGate = gate;
      int applies = 0;
      Future<void> apply(SessionSnapshot snapshot) async {
        applies++;
      }

      final Future<SessionRestoreResult> first = controller.restore(apply: apply);
      await Future<void>.delayed(Duration.zero);
      scope = const SessionScope(
        provider: MusicProvider.netease,
        edition: KugouEdition.standard,
        uid: 'user-b',
      );
      final Future<SessionRestoreResult> second = controller.restore(apply: apply);
      await Future<void>.delayed(Duration.zero);

      gate.complete();
      final List<SessionRestoreResult> results =
          await Future.wait(<Future<SessionRestoreResult>>[first, second]);
      expect(document.reads, 2);
      expect(applies, 1);
      expect(results[0].outcome, SessionRestoreOutcome.staleScope);
      expect(results[1].outcome, SessionRestoreOutcome.restored);
    });

    test('does not deadlock when apply awaits requestSave', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      final SessionRestoreResult result = await controller
          .restore(
            apply: (SessionSnapshot snapshot) async {
              await controller.requestSave();
            },
          )
          .timeout(const Duration(seconds: 1));
      expect(result.outcome, SessionRestoreOutcome.restored);
      await controller.flush();
      expect(document.writes, 1);
    });

    test('defers saves issued during restore until apply completes', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(currentId: 'live-after-restore'),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );
      final Completer<void> applyStarted = Completer<void>();
      final Completer<void> applyGate = Completer<void>();

      final Future<SessionRestoreResult> restoring = controller.restore(
        apply: (SessionSnapshot snapshot) async {
          applyStarted.complete();
          await applyGate.future;
        },
      );
      await applyStarted.future;

      bool deferredCompleted = false;
      final Future<void> deferredSave = controller.requestSave();
      unawaited(deferredSave.then((_) {
        deferredCompleted = true;
      }));
      await Future<void>.delayed(Duration.zero);
      expect(document.writes, 0);
      expect(deferredCompleted, isFalse);

      applyGate.complete();
      final SessionRestoreResult result = await restoring;
      expect(result.outcome, SessionRestoreOutcome.restored);
      await deferredSave;
      expect(deferredCompleted, isTrue);
      expect(document.writes, 1);
      expect(decode(document.content)?.current?.id, 'live-after-restore');
    });

    test('returns disposed before touching the document', () async {
      final FakeSessionDocumentStore document = FakeSessionDocumentStore(
        jsonEncode(ownedSnapshot().toJson()),
      );
      final SessionPersistenceController controller = SessionPersistenceController(
        store: SessionStore(document),
        capturePlayback: () => makePlayback(),
        readScope: () => const SessionScope(
          provider: MusicProvider.netease,
          edition: KugouEdition.standard,
          uid: 'user-1',
        ),
      );

      await controller.dispose();
      final SessionRestoreResult result = await controller.restore(
        apply: (SessionSnapshot snapshot) async {},
      );

      expect(result.outcome, SessionRestoreOutcome.disposed);
      expect(document.reads, 0);
    });
  });
}
