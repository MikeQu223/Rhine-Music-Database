import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/platform/audio/rhine_audio_handler.dart';

void main() {
  group('RhineAudioHandler', () {
    test('forwards notification actions without mutating the queue', () async {
      var plays = 0;
      var pauses = 0;
      var stops = 0;
      var nexts = 0;
      var previouses = 0;
      Duration? sought;
      int? selected;

      final handler = RhineAudioHandler(
        onPlay: () async {
          plays++;
        },
        onPause: () async {
          pauses++;
        },
        onStop: () async {
          stops++;
        },
        onNext: () async {
          nexts++;
        },
        onPrevious: () async {
          previouses++;
        },
        onSeek: (position) async {
          sought = position;
        },
        onSelectQueueItem: (index) async {
          selected = index;
        },
      );

      await handler.play();
      await handler.pause();
      await handler.stop();
      await handler.skipToNext();
      await handler.skipToPrevious();
      await handler.seek(const Duration(seconds: 7));
      await handler.skipToQueueItem(3);

      expect(plays, 1);
      expect(pauses, 1);
      expect(stops, 1);
      expect(nexts, 1);
      expect(previouses, 1);
      expect(sought, const Duration(seconds: 7));
      expect(selected, 3);
      expect(handler.queue.value, isEmpty);
      expect(handler.queueIndex, -1);
    });

    test('missing callbacks are no-ops and never invent queue rows', () async {
      final handler = RhineAudioHandler();
      await handler.play();
      await handler.pause();
      await handler.stop();
      await handler.skipToNext();
      await handler.skipToPrevious();
      await handler.skipToQueueItem(0);
      expect(handler.queue.value, isEmpty);
      expect(handler.queueIndex, -1);
    });

    test('publishes playing controls, seek action and queue index', () {
      final handler = RhineAudioHandler();
      handler.publishPlayback(
        playing: true,
        processingState: AudioProcessingState.ready,
        position: const Duration(seconds: 3),
        bufferedPosition: const Duration(seconds: 5),
        queueIndex: 1,
      );
      final state = handler.playbackState.value;
      expect(state.playing, isTrue);
      expect(state.processingState, AudioProcessingState.ready);
      expect(state.updatePosition, const Duration(seconds: 3));
      expect(state.bufferedPosition, const Duration(seconds: 5));
      expect(state.queueIndex, 1);
      expect(
        state.controls.map((control) => control.action),
        contains(MediaAction.pause),
      );
      expect(
        state.controls.map((control) => control.action),
        isNot(contains(MediaAction.play)),
      );
      expect(state.androidCompactActionIndices, const <int>[0, 1, 2]);
      expect(state.systemActions, contains(MediaAction.seek));
    });

    test('publishes paused controls and error state', () {
      final handler = RhineAudioHandler();
      handler.publishPlayback(
        playing: false,
        processingState: AudioProcessingState.ready,
        position: Duration.zero,
      );
      expect(
        handler.playbackState.value.controls
            .map((control) => control.action),
        contains(MediaAction.play),
      );

      handler.publishPlayback(
        playing: false,
        processingState: AudioProcessingState.error,
        position: Duration.zero,
        errorCode: -1,
        errorMessage: 'boom',
      );
      final errorState = handler.playbackState.value;
      expect(errorState.processingState, AudioProcessingState.error);
      expect(errorState.errorCode, -1);
      expect(errorState.errorMessage, 'boom');
    });

    test('publishes and clears the real queue', () {
      final handler = RhineAudioHandler();
      const items = <MediaItem>[
        MediaItem(id: 'a', title: 'A'),
        MediaItem(id: 'b', title: 'B'),
      ];
      handler.publishQueue(items, index: 5, title: 'Queue title');
      expect(
        handler.queue.value.map((item) => item.id),
        <String>['a', 'b'],
      );
      expect(handler.queueTitle.value, 'Queue title');
      expect(handler.queueIndex, 1);

      handler.publishQueue(const <MediaItem>[], index: 2);
      expect(handler.queue.value, isEmpty);
      expect(handler.queueIndex, -1);
      expect(handler.queueTitle.value, '');
    });

    test('publishes and clears now playing metadata', () {
      final handler = RhineAudioHandler();
      const item = MediaItem(id: 'a', title: 'A');
      handler.publishMediaItem(item);
      expect(handler.mediaItem.value, item);
      handler.clearMediaItem();
      expect(handler.mediaItem.value, isNull);
    });
  });
}
