/// 播放历史：置顶、去重、上限、清洗与持久化格式。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/preferences_store.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

import 'support/queue_fakes.dart';

List<String> idsOf(List<Track> tracks) =>
    tracks.map((track) => track.id).toList(growable: false);

void main() {
  late MemoryPreferencesStore preferences;
  late JsonPlaybackHistoryStore history;

  setUp(() {
    preferences = MemoryPreferencesStore();
    history = JsonPlaybackHistoryStore(preferences);
  });

  test('新播放置顶，重复歌曲去重且只保留最新一条', () async {
    await history.record(makeTrack('1'));
    await history.record(makeTrack('2'));

    final result = await history.record(makeTrack('1'));

    expect(idsOf(result), <String>['1', '2']);
    expect(idsOf(history.read()), <String>['1', '2']);
  });

  test('写入时清洗 wiki 与 description', () async {
    final track = makeTrack('a').copyWith(wiki: '百科', description: '简介');

    await history.record(track);

    final stored = history.read().single;
    expect(stored.wiki, isEmpty);
    expect(stored.description, isEmpty);
  });

  test('写入后可从偏好还原，保留 provider', () async {
    await history.record(makeTrack('q1', provider: MusicProvider.qq));

    final restored = JsonPlaybackHistoryStore(preferences).read();

    expect(restored.single.id, 'q1');
    expect(restored.single.provider, 'qq');
  });

  test('超过 200 条时截断且最新在前', () async {
    for (var row = 0; row < 205; row++) {
      await history.record(makeTrack('s' + row.toString()));
    }

    final stored = history.read();
    expect(stored.length, JsonPlaybackHistoryStore.limit);
    expect(stored.first.id, 's204');
    expect(stored.last.id, 's5');
  });

  test('非法 id 与非歌曲条目被忽略', () async {
    preferences.setString(
      JsonPlaybackHistoryStore.storageKey,
      jsonEncode(<Object?>[
        <String, Object?>{'provider': 'netease', 'kind': 'song', 'id': 'ok_1'},
        <String, Object?>{'provider': 'netease', 'kind': 'song', 'id': 'bad id!'},
        <String, Object?>{'provider': 'netease', 'kind': 'album', 'id': 'al1'},
        'not-a-map',
      ]),
    );

    expect(idsOf(history.read()), <String>['ok_1']);
  });

  test('损坏的 JSON 与非数组值返回空历史', () {
    preferences.setString(JsonPlaybackHistoryStore.storageKey, '{oops');
    expect(history.read(), isEmpty);

    preferences.setString(JsonPlaybackHistoryStore.storageKey, '{"a":1}');
    expect(history.read(), isEmpty);
  });

  test('记录非法曲目不会写坏历史', () async {
    await history.record(makeTrack('1'));
    final invalid = makeTrack('').copyWith(title: '空 id');

    final result = await history.record(invalid);

    expect(idsOf(result), <String>['1']);
  });

  test('并发记录串行写入且都不丢失', () async {
    await Future.wait(<Future<List<Track>>>[
      history.record(makeTrack('a')),
      history.record(makeTrack('b')),
    ]);

    expect(idsOf(history.read()), <String>['b', 'a']);
  });

  test('write 清洗非法、重复与超限条目', () async {
    await history.write(<Track>[
      makeTrack('b'),
      makeTrack('a'),
      makeTrack('b'),
      makeTrack(''),
      makeTrack('bad id!'),
    ]);

    expect(idsOf(history.read()), <String>['b', 'a']);

    await history.write(
      List<Track>.generate(205, (row) => makeTrack('w' + row.toString())),
    );
    final stored = history.read();
    expect(stored.length, JsonPlaybackHistoryStore.limit);
    expect(stored.first.id, 'w0');
  });

  test('clear 写入空数组', () async {
    await history.record(makeTrack('1'));

    await history.clear();

    expect(history.read(), isEmpty);
    expect(preferences.getString(JsonPlaybackHistoryStore.storageKey), '[]');
  });
}
