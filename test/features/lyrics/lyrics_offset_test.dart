/// 歌词偏移：全局持久化、单曲偏移、夹取与重置。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/features/lyrics/lyrics.dart';
import 'package:rhine_music_database/features/playback/preferences_store.dart';

import '../queue/support/queue_fakes.dart';
import 'support/lyrics_fakes.dart';

void main() {
  test('构造时读取全局偏移并夹取到 ±10 秒', () {
    final preferences = MemoryPreferencesStore(<String, Object?>{
      LyricsController.globalOffsetKey: 15000,
    });
    final controller = LyricsController(preferences: preferences);

    expect(controller.globalOffset, const Duration(seconds: 10));
    expect(controller.offset, const Duration(seconds: 10));

    final negative = LyricsController(
      preferences: MemoryPreferencesStore(<String, Object?>{
        LyricsController.globalOffsetKey: -15000,
      }),
    );
    expect(negative.globalOffset, const Duration(seconds: -10));
  });

  test('adjustOffset 累加并夹取到 ±10 秒', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
    );
    await controller.load(makeTrack('s1'));

    controller.adjustOffset(const Duration(seconds: 8));
    expect(controller.offset, const Duration(seconds: 8));

    controller.adjustOffset(const Duration(seconds: 8));
    expect(controller.offset, const Duration(seconds: 10));

    controller.adjustOffset(const Duration(seconds: -30));
    expect(controller.offset, const Duration(seconds: -10));
  });

  test('applyGlobalOffset 夹取并写入偏好', () async {
    final preferences = MemoryPreferencesStore();
    final controller = LyricsController(preferences: preferences);

    await controller.applyGlobalOffset(const Duration(seconds: 12));

    expect(controller.globalOffset, const Duration(seconds: 10));
    expect(controller.offset, const Duration(seconds: 10));
    expect(preferences.getInt(LyricsController.globalOffsetKey), 10000);
  });

  test('重启后保留全局偏移', () async {
    final preferences = MemoryPreferencesStore();
    final first = LyricsController(preferences: preferences);
    await first.applyGlobalOffset(const Duration(seconds: 3));
    await settleLyrics();

    final second = LyricsController(preferences: preferences);
    expect(second.globalOffset, const Duration(seconds: 3));
  });

  test('切歌后单曲偏移回到全局值', () async {
    final preferences = MemoryPreferencesStore(<String, Object?>{
      LyricsController.globalOffsetKey: 3000,
    });
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: preferences,
    );

    await controller.load(makeTrack('a'));
    controller.adjustOffset(const Duration(seconds: 2));
    expect(controller.offset, const Duration(seconds: 5));

    await controller.load(makeTrack('b'));
    expect(controller.offset, const Duration(seconds: 3));
  });

  test('调整过单曲偏移后，全局变化不覆盖单曲值', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
    );
    await controller.load(makeTrack('a'));
    controller.adjustOffset(const Duration(seconds: 2));

    await controller.applyGlobalOffset(const Duration(seconds: 3));

    expect(controller.globalOffset, const Duration(seconds: 3));
    expect(controller.offset, const Duration(seconds: 2));
  });

  test('resetOffset 归零并重新跟随全局变化', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
    );
    await controller.load(makeTrack('a'));
    controller.adjustOffset(const Duration(seconds: 2));

    controller.resetOffset();
    expect(controller.offset, Duration.zero);

    await controller.applyGlobalOffset(const Duration(seconds: 4));
    expect(controller.offset, const Duration(seconds: 4));
  });

  test('同一曲目重载保留当前单曲偏移', () async {
    final repository = FakeLyricsRepository(document: simpleDocument());
    final controller = LyricsController(repository: repository);
    final track = makeTrack('a');
    await controller.load(track);
    controller.adjustOffset(const Duration(seconds: 2));

    await controller.load(track, retry: true);

    expect(controller.offset, const Duration(seconds: 2));
    expect(repository.calls, 2);
  });

  test('兼容 Qt 以字符串写入的全局偏移', () {
    final controller = LyricsController(
      preferences: MemoryPreferencesStore(<String, Object?>{
        LyricsController.globalOffsetKey: '2500',
      }),
    );

    expect(controller.globalOffset, const Duration(milliseconds: 2500));
    expect(controller.offset, const Duration(milliseconds: 2500));
  });
}
