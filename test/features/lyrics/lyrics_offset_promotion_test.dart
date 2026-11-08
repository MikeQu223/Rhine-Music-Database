/// 单曲偏移提升为全局：Qt applyGlobalOffset 语义。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/features/lyrics/lyrics.dart';
import 'package:rhine_music_database/features/playback/preferences_store.dart';

import '../queue/support/queue_fakes.dart';
import 'support/lyrics_fakes.dart';

void main() {
  test('把当前单曲偏移提升为全局并持久化', () async {
    final preferences = MemoryPreferencesStore();
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: preferences,
    );
    await controller.load(makeTrack('a'));
    controller.adjustOffset(const Duration(seconds: 2));

    await controller.promoteOffsetToGlobal();
    await settleLyrics();

    expect(controller.globalOffset, const Duration(seconds: 2));
    expect(controller.offset, const Duration(seconds: 2));
    expect(preferences.getInt(LyricsController.globalOffsetKey), 2000);

    await controller.load(makeTrack('b'));
    expect(controller.offset, const Duration(seconds: 2));

    final restarted = LyricsController(preferences: preferences);
    expect(restarted.globalOffset, const Duration(seconds: 2));
  });

  test('提升采用含全局基线的绝对偏移，不做二次叠加', () async {
    final preferences = MemoryPreferencesStore(<String, Object?>{
      LyricsController.globalOffsetKey: 3000,
    });
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: preferences,
    );
    await controller.load(makeTrack('a'));
    expect(controller.offset, const Duration(seconds: 3));

    controller.adjustOffset(const Duration(seconds: 2));
    expect(controller.offset, const Duration(seconds: 5));

    await controller.promoteOffsetToGlobal();
    await settleLyrics();

    expect(controller.globalOffset, const Duration(seconds: 5));
    expect(controller.offset, const Duration(seconds: 5));
    expect(preferences.getInt(LyricsController.globalOffsetKey), 5000);
  });

  test('提升后清除单曲调整标记，全局变更重新同步本曲', () async {
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
    );
    await controller.load(makeTrack('a'));
    controller.adjustOffset(const Duration(seconds: 2));

    await controller.promoteOffsetToGlobal();
    await settleLyrics();
    await controller.applyGlobalOffset(Duration.zero);

    expect(controller.globalOffset, Duration.zero);
    expect(controller.offset, Duration.zero);
  });

  test('提升时按 ±10 秒夹取', () async {
    final preferences = MemoryPreferencesStore(<String, Object?>{
      LyricsController.globalOffsetKey: 8000,
    });
    final controller = LyricsController(
      repository: FakeLyricsRepository(document: simpleDocument()),
      preferences: preferences,
    );
    await controller.load(makeTrack('a'));
    controller.adjustOffset(const Duration(seconds: 5));
    expect(controller.offset, const Duration(seconds: 10));

    await controller.promoteOffsetToGlobal();

    expect(controller.globalOffset, const Duration(seconds: 10));
    expect(preferences.getInt(LyricsController.globalOffsetKey), 10000);
  });
}
