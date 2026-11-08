/// 播放状态到系统媒体通知的端口与绑定器。
///
/// 组合根只依赖这里的平台无关端口；真实的 audio_service 适配器由生产装配提供，
/// 因此本文件不会把 app 层绑死在 just_audio/audio_service 上。
library;

import '../domain/domain.dart';
import '../features/playback/playback.dart';
import '../features/queue/queue.dart';

/// 系统媒体通知端口。
abstract class PlaybackNotificationPort {
  /// 绑定通知按钮。实现方应允许重复绑定，后一次覆盖前一次。
  void bind({
    Future<void> Function()? onNext,
    Future<void> Function()? onPrevious,
    Future<void> Function(int index)? onSelectQueueItem,
    Future<void> Function()? onStop,
  });

  /// 展示当前曲目。
  void showTrack(Track track);

  /// 展示队列与当前下标。
  void showQueue(List<Track> tracks, {int? currentIndex});

  /// 清空通知。
  void clear();

  /// 释放端口持有的通知资源；不会停止原生播放器。
  void dispose();
}

/// 监听播放器与队列，把当前曲目/队列同步到系统通知，并把通知操作转回控制器。
class AppPlaybackNotifications {
  AppPlaybackNotifications({
    required this.playback,
    required this.queue,
    required this.port,
  }) {
    port.bind(
      onNext: playback.next,
      onPrevious: playback.previous,
      onSelectQueueItem: _selectQueueItem,
      onStop: _stop,
    );
    playback.addListener(_sync);
    queue.addListener(_sync);
    _sync();
  }

  final PlaybackController playback;
  final PlaybackQueueController queue;
  final PlaybackNotificationPort port;

  bool _disposed = false;
  bool _empty = false;
  String? _lastTrackKey;
  Object? _lastQueueState;

  void _sync() {
    if (_disposed) {
      return;
    }
    final Track? current = playback.current;
    if (current == null) {
      if (_empty) {
        return;
      }
      _empty = true;
      _lastTrackKey = null;
      _lastQueueState = null;
      port.clear();
      return;
    }
    _empty = false;
    final Object state = queue.state;
    if (current.key == _lastTrackKey && identical(state, _lastQueueState)) {
      return;
    }
    _lastTrackKey = current.key;
    _lastQueueState = state;
    final List<Track> tracks = queue.items
        .map((QueueItem item) => item.track)
        .toList(growable: false);
    final int index = queue.index;
    port.showQueue(
      tracks,
      currentIndex: index >= 0 && index < tracks.length ? index : null,
    );
    port.showTrack(current);
  }

  Future<void> _selectQueueItem(int index) async {
    final List<QueueItem> items = queue.items;
    if (index < 0 || index >= items.length) {
      return;
    }
    queue.select(index);
    await playback.play(items[index].track, queueIndex: index);
  }

  Future<void> _stop() => playback.stop();

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    playback.removeListener(_sync);
    queue.removeListener(_sync);
    // 先解绑引擎回调，再清空通知，避免 dispose 后仍有通知按钮回调打到已释放控制器。
    port.bind();
    port.clear();
    port.dispose();
  }
}
