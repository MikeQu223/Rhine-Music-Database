import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/history_store.dart';
import 'package:rhine_music_database/data/key_value_store.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/provider.dart';

Track track(String id, {String wiki = '百科', String description = '简介'}) => Track(
      provider: MusicProvider.netease.wire,
      id: id,
      title: '歌曲' + id,
      artist: '歌手',
      wiki: wiki,
      description: description,
    );

void main() {
  late InMemoryKeyValueStore kv;

  setUp(() {
    kv = InMemoryKeyValueStore();
  });

  test('播放历史置顶、去重并清空百科字段', () async {
    final store = PlayHistoryStore(kv);
    await store.add(track('1'));
    final values = await store.add(track('1'));
    expect(values.length, 1);
    expect(values.first.wiki, isEmpty);
    expect(values.first.description, isEmpty);
    expect(values.first.title, '歌曲1');
  });

  test('最新播放的歌曲位于首位', () async {
    final store = PlayHistoryStore(kv);
    await store.add(track('1'));
    await store.add(track('2'));
    final values = await store.load();
    expect(values.map((item) => item.id).toList(), ['2', '1']);
  });

  test('播放历史最多保留 200 条', () async {
    final store = PlayHistoryStore(kv);
    for (var index = 0; index < 205; index++) {
      await store.add(track((index + 1).toString()));
    }
    final values = await store.load();
    expect(values.length, 200);
    expect(values.first.id, '205');
    expect(values.last.id, '6');
  });

  test('迁移时只接受 song 与安全 id', () async {
    await kv.write('play-history', '[{"kind":"album","id":"1"},{"kind":"song","id":"bad id"},{"kind":"song","id":"ok-1","provider":"netease","title":"保留"}]');
    final store = PlayHistoryStore(kv);
    final values = await store.load();
    expect(values.map((item) => item.id).toList(), ['ok-1']);
  });

  test('损坏的播放历史不会阻塞加载', () async {
    await kv.write('play-history', '{oops');
    final store = PlayHistoryStore(kv);
    expect(await store.load(), isEmpty);
    expect(await store.add(track('1')), hasLength(1));
  });

  test('搜索历史去重、置顶、限长 20 并支持清空', () async {
    final store = SearchHistoryStore(kv);
    await store.add('周杰伦');
    await store.add('林俊杰');
    final values = await store.add('周杰伦');
    expect(values, const ['周杰伦', '林俊杰']);
    for (var index = 0; index < 25; index++) {
      await store.add('查询' + index.toString());
    }
    final capped = await store.load();
    expect(capped.length, 20);
    expect(capped.first, '查询24');
    await store.clear();
    expect(await store.load(), isEmpty);
  });
}
