import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/session_store.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/models/session.dart';
import 'package:rhine_music_database/domain/provider.dart';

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

Track track(String id) => Track(
      provider: MusicProvider.qq.wire,
      id: id,
      title: '歌曲' + id,
      artist: '歌手',
      albumId: 'a1',
      cover: 'https://example.test/c.jpg',
    );

SessionSnapshot snapshot() => SessionSnapshot(
      provider: MusicProvider.qq,
      edition: 'lite',
      uid: 'u1',
      current: track('1'),
      queue: <QueueItem>[QueueItem(track: track('1')), QueueItem(track: track('2'))],
      index: 1,
      mode: PlaybackMode.shuffle,
      position: const Duration(seconds: 42),
      requested: true,
      preview: true,
      browse: const BrowseSnapshot(
        provider: MusicProvider.qq,
        tab: 'search',
        keyword: '周杰伦',
        searchKind: 'album',
        selectedLane: 'playlist',
        laneOffsets: <String, int>{'song': 10, 'playlist': 20},
        discoverTab: 'charts',
        discoverOffset: 30,
        discoverCategory: '华语',
        newSongArea: '内地',
      ),
    );

void main() {
  late _MemoryDocumentStore document;
  late SessionStore store;

  setUp(() {
    document = _MemoryDocumentStore();
    store = SessionStore(document);
  });

  test('保存后可完整恢复 11 个会话字段', () async {
    final original = snapshot();
    expect(await store.save(original), isTrue);
    final restored = await store.load();
    expect(restored, original);
    expect(restored!.provider, MusicProvider.qq);
    expect(restored.edition, 'lite');
    expect(restored.uid, 'u1');
    expect(restored.current!.id, '1');
    expect(restored.queue.map((item) => item.track.id).toList(), ['1', '2']);
    expect(restored.index, 1);
    expect(restored.mode, PlaybackMode.shuffle);
    expect(restored.position, const Duration(seconds: 42));
    expect(restored.requested, isTrue);
    expect(restored.preview, isTrue);
    expect(restored.browse.keyword, '周杰伦');
  });

  test('版本不符时丢弃快照', () async {
    await document.write('{"version":2,"provider":"qq"}');
    expect(await store.load(), isNull);
  });

  test('版本号非有限时按版本不符丢弃而非损坏', () async {
    final logs = <String>[];
    store = SessionStore(document, log: logs.add);
    await document.write('{"version":1e401,"provider":"qq"}');
    expect(await store.load(), isNull);
    expect(logs, hasLength(1));
    expect(logs.single, startsWith('session.version-mismatch'));
  });

  test('字符串与非整数版本按版本不符丢弃', () async {
    for (final String version in <String>['"2"', '"1"', '1.5', 'true']) {
      final logs = <String>[];
      store = SessionStore(document, log: logs.add);
      await document.write('{"version":' + version + ',"provider":"qq"}');
      expect(await store.load(), isNull, reason: version);
      expect(logs, hasLength(1), reason: version);
      expect(logs.single, startsWith('session.version-mismatch'), reason: version);
    }
  });

  test('缺失版本号仍按旧档接受', () async {
    await document.write('{"provider":"qq"}');
    final restored = await store.load();
    expect(restored, isNotNull);
    expect(restored!.provider, MusicProvider.qq);
  });

  test('损坏 JSON 返回 null 并记录日志', () async {
    final logs = <String>[];
    store = SessionStore(document, log: logs.add);
    await document.write('{broken');
    expect(await store.load(), isNull);
    expect(logs, isNotEmpty);
  });

  test('超出上限不覆盖旧档', () async {
    document.content = '{"version":1,"provider":"qq"}';
    store = SessionStore(document, maxBytes: 8);
    expect(await store.save(snapshot()), isFalse);
    expect(document.content, '{"version":1,"provider":"qq"}');
  });

  test('clear 删除文档', () async {
    await store.save(snapshot());
    await store.clear();
    expect(document.content, isNull);
    expect(await store.load(), isNull);
  });
}
