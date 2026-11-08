import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';

typedef AudioPlaybackCallback = Future<void> Function();
typedef AudioSeekCallback = Future<void> Function(Duration position);
typedef AudioQueueSelectionCallback = Future<void> Function(int index);

/// [AudioHandler] that forwards notification/media-button actions to the
/// application instead of inventing a playlist.
///
/// Every `skipToNext`/`skipToPrevious`/`skipToQueueItem` call is delegated to
/// an injected callback (bound to the existing queue controller). When no
/// callback is bound the call is a no-op; this class never mutates
/// [queue] on its own.
class RhineAudioHandler extends BaseAudioHandler {
  RhineAudioHandler({
    AudioPlaybackCallback? onPlay,
    AudioPlaybackCallback? onPause,
    AudioPlaybackCallback? onStop,
    AudioPlaybackCallback? onNext,
    AudioPlaybackCallback? onPrevious,
    AudioSeekCallback? onSeek,
    AudioQueueSelectionCallback? onSelectQueueItem,
  })  : _onPlay = onPlay,
        _onPause = onPause,
        _onStop = onStop,
        _onNext = onNext,
        _onPrevious = onPrevious,
        _onSeek = onSeek,
        _onSelectQueueItem = onSelectQueueItem;

  final AudioPlaybackCallback? _onPlay;
  final AudioPlaybackCallback? _onPause;
  final AudioPlaybackCallback? _onStop;
  final AudioPlaybackCallback? _onNext;
  final AudioPlaybackCallback? _onPrevious;
  final AudioSeekCallback? _onSeek;
  final AudioQueueSelectionCallback? _onSelectQueueItem;

  int _queueIndex = -1;

  /// Currently selected queue row, or -1 when no valid row was published.
  int get queueIndex => _queueIndex;

  @override
  Future<void> play() => _invoke(_onPlay);

  @override
  Future<void> pause() => _invoke(_onPause);

  @override
  Future<void> stop() => _invoke(_onStop);

  @override
  Future<void> skipToNext() => _invoke(_onNext);

  @override
  Future<void> skipToPrevious() => _invoke(_onPrevious);

  @override
  Future<void> seek(Duration position) async {
    final callback = _onSeek;
    if (callback == null) {
      return;
    }
    try {
      await callback(position);
    } catch (error) {
      debugPrint('audio_service seek callback failed: $error');
    }
  }

  @override
  Future<void> skipToQueueItem(int index) async {
    final callback = _onSelectQueueItem;
    if (callback == null) {
      return;
    }
    try {
      await callback(index);
    } catch (error) {
      debugPrint('audio_service queue selection failed: $error');
    }
  }

  /// Publishes one consistent playback state snapshot to the notification.
  void publishPlayback({
    required bool playing,
    required AudioProcessingState processingState,
    required Duration position,
    Duration bufferedPosition = Duration.zero,
    int? queueIndex,
    int? errorCode,
    String? errorMessage,
  }) {
    assert(
      processingState != AudioProcessingState.error ||
          (errorCode != null && errorMessage != null),
      'error state requires errorCode and errorMessage',
    );
    playbackState.add(
      PlaybackState(
        controls: <MediaControl>[
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const <MediaAction>{MediaAction.seek},
        androidCompactActionIndices: const <int>[0, 1, 2],
        processingState: processingState,
        playing: playing,
        updatePosition: position,
        bufferedPosition: bufferedPosition,
        queueIndex: queueIndex,
        errorCode: errorCode,
        errorMessage: errorMessage,
      ),
    );
  }

  /// Publishes the now-playing metadata; `null` clears it.
  void publishMediaItem(MediaItem? item) {
    mediaItem.add(item);
  }

  /// Publishes the real queue. Out-of-range indices are clamped or dropped
  /// when the queue is empty; callers are never expected to fake rows.
  void publishQueue(
    List<MediaItem> items, {
    int? index,
    String? title,
  }) {
    final snapshot = List<MediaItem>.unmodifiable(items);
    int? resolvedIndex;
    if (snapshot.isNotEmpty && index != null) {
      if (index < 0) {
        resolvedIndex = 0;
      } else if (index >= snapshot.length) {
        resolvedIndex = snapshot.length - 1;
      } else {
        resolvedIndex = index;
      }
    }
    _queueIndex = resolvedIndex ?? -1;
    queue.add(snapshot);
    queueTitle.add(title ?? '');
  }

  /// Clears the now-playing metadata.
  void clearMediaItem() {
    mediaItem.add(null);
  }

  /// Clears the published queue.
  void clearQueue() {
    _queueIndex = -1;
    queue.add(const <MediaItem>[]);
    queueTitle.add('');
  }

  Future<void> _invoke(AudioPlaybackCallback? callback) async {
    if (callback == null) {
      return;
    }
    try {
      await callback();
    } catch (error) {
      debugPrint('audio_service playback callback failed: $error');
    }
  }
}
