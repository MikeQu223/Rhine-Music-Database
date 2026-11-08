/// 歌词缓存：命中、上限、损坏数据与超长裁剪。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/lyrics/lyrics.dart';
import 'package:rhine_music_database/features/playback/preferences_store.dart';

import '../queue/support/queue_fakes.dart';
import 'support/lyrics_fakes.dart';

void main() {
  test('缓存命中时新控制器不再请求', () async {
    final preferences = MemoryPreferencesStore();
    final first = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: preferences,
    );
    await first.load(makeTrack('s1'));
    await settleLyrics();

    final repository = FakeLyricsRepository(document: makeDocument());
    final second = LyricsController(
      repository: repository,
      preferences: preferences,
    );
    await second.load(makeTrack('s1'));

    expect(repository.calls, 0);
    expect(second.status, LyricsStatus.ready);
    expect(second.lines.length, 3);
  });

  test('缓存最多保留 12 首，淘汰最旧', () async {
    final preferences = MemoryPreferencesStore();
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: preferences,
    );

    for (var index = 1; index <= 13; index++) {
      await controller.load(makeTrack('t' + index.toString()));
    }

    expect(controller.cachedKeys.length, 12);
    expect(controller.cachedKeys.contains('netease:t1'), isFalse);
    expect(controller.cachedKeys.contains('netease:t13'), isTrue);
  });

  test('损坏的缓存字符串被忽略且不影响拉取', () async {
    final preferences = MemoryPreferencesStore(<String, Object?>{
      LyricsController.cacheStorageKey: '{"not":"a list"}',
    });
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: preferences,
    );
    expect(controller.cachedKeys, isEmpty);

    await controller.load(makeTrack('s1'));

    expect(controller.status, LyricsStatus.ready);
  });

  test('非法缓存条目被跳过', () {
    final preferences = MemoryPreferencesStore(<String, Object?>{
      LyricsController.cacheStorageKey: jsonEncode(<Object?>[
        <String, Object?>{'key': '', 'document': simpleDocument().toJson()},
        <String, Object?>{'key': 'netease:bad', 'document': <String, Object?>{}},
      ]),
    });
    final controller = LyricsController(preferences: preferences);

    expect(controller.cachedKeys, isEmpty);
  });

  test('超长缓存裁剪后不超过上限', () async {
    final preferences = MemoryPreferencesStore();
    final longText = List<String>.filled(30000, 'x').join();
    final document = makeDocument(
      lines: <LyricLine>[makeLine(0, text: longText)],
    );
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: document),
      preferences: preferences,
    );

    for (var index = 1; index <= 12; index++) {
      await controller.load(makeTrack('big' + index.toString()));
    }
    await settleLyrics();

    final stored = preferences.getString(LyricsController.cacheStorageKey);
    expect(stored, isNotNull);
    expect(stored!.length, lessThanOrEqualTo(LyricsController.cacheMaxCharacters));
    final decoded = jsonDecode(stored);
    expect(decoded, isA<List<Object?>>());
    expect((decoded as List<Object?>).length, greaterThanOrEqualTo(5));
  });

  test('clearCache 清空并写回空数组', () async {
    final preferences = MemoryPreferencesStore();
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: preferences,
    );
    await controller.load(makeTrack('s1'));
    await settleLyrics();
    expect(controller.cachedKeys, isNotEmpty);

    controller.clearCache();
    await settleLyrics();

    expect(controller.cachedKeys, isEmpty);
    expect(
      preferences.getString(LyricsController.cacheStorageKey),
      '[]',
    );
  });

  test('缓存命中会移到最新端以维持 LRU', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
    );

    await controller.load(makeTrack('a'));
    await controller.load(makeTrack('b'));
    expect(controller.cachedKeys, <String>['netease:a', 'netease:b']);

    await controller.load(makeTrack('a'));
    expect(controller.cachedKeys, <String>['netease:b', 'netease:a']);
  });

  test('恢复缓存时以文档真实来源为准，不信任旧请求源', () async {
    final preferences = MemoryPreferencesStore(<String, Object?>{
      LyricsController.cacheStorageKey: jsonEncode(<Object?>[
        <String, Object?>{
          'key': 'netease:s1',
          // 旧版本可能把请求源误存为文档源。
          'source': 'qq',
          'document': simpleDocument().toJson(),
        },
      ]),
    });
    final repository = FakeLyricsRepository();
    final controller = LyricsController(
      repository: repository,
      preferences: preferences,
    );

    await controller.load(makeTrack('s1'));
    expect(repository.calls, 0);

    // 选择 qq 会触发一次重载；缓存里仍是 netease 文档。
    await controller.selectSource('qq');
    expect(repository.calls, 1);

    controller.clear();
    await controller.load(makeTrack('s1'));

    // 若恢复时信任旧请求源 qq，这里会误命中缓存而不发请求。
    expect(repository.calls, 2);
  });

  test('恢复缓存时超出上限保留最新曲目', () {
    final entries = <Map<String, Object?>>[
      for (var index = 1; index <= 13; index++)
        <String, Object?>{
          'key': 'netease:c' + index.toString(),
          'source': 'netease',
          'document': simpleDocument().toJson(),
        },
    ];
    final preferences = MemoryPreferencesStore(<String, Object?>{
      LyricsController.cacheStorageKey: jsonEncode(entries),
    });
    final controller = LyricsController(preferences: preferences);

    expect(controller.cachedKeys, hasLength(12));
    expect(controller.cachedKeys.first, 'netease:c2');
    expect(controller.cachedKeys.last, 'netease:c13');
  });

  test('超长缓存裁剪保留最新曲目', () async {
    final preferences = MemoryPreferencesStore();
    final longText = List<String>.filled(30000, 'x').join();
    final document = makeDocument(
      lines: <LyricLine>[makeLine(0, text: longText)],
    );
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: document),
      preferences: preferences,
    );

    for (var index = 1; index <= 12; index++) {
      await controller.load(makeTrack('big' + index.toString()));
    }
    await settleLyrics();

    final stored = preferences.getString(LyricsController.cacheStorageKey);
    expect(stored, isNotNull);
    final decoded = jsonDecode(stored!) as List<Object?>;
    final keys = decoded
        .map((entry) => (entry as Map<String, Object?>)['key'])
        .toList(growable: false);
    expect(keys, contains('netease:big12'));
    expect(keys, isNot(contains('netease:big1')));
  });
}
