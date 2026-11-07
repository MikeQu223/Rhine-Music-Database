/// 队列状态源：把 [PlaybackQueue] 的纯逻辑接到 Flutter 的 [ChangeNotifier]。
///
/// M4 还没有 M2 的 Shell，因此这里自己做最小状态源；等 M2 的
/// SessionController/PlayerController 落地后，只需把该控制器注入即可。
library;

import 'package:flutter/foundation.dart';

import '../../domain/domain.dart';
import 'playback_history.dart';
import 'playback_queue.dart';
import 'queue_ports.dart';

/// 队列控制器：转发队列操作、把补全失败翻译成 [MusicFailure]、暴露历史写入。
class PlaybackQueueController extends ChangeNotifier {
  PlaybackQueueController({
    PlaybackQueue? queue,
    QueueTrackFetcher? fetcher,
    PlaybackHistoryStore? history,
  })  : _queue = queue ?? PlaybackQueue(),
        _ownsQueue = queue == null,
        _history = history {
    _queue.fetcher = fetcher ?? _queue.fetcher;
    _previousOnChanged = _queue.onChanged;
    _queue.onChanged = _handleQueueChanged;
    _state = _queue.state;
  }

  final PlaybackQueue _queue;
  final bool _ownsQueue;
  final PlaybackHistoryStore? _history;
  void Function(QueueState state)? _previousOnChanged;
  late QueueState _state;
  MusicFailure? _loadFailure;
  bool _disposed = false;

  PlaybackQueue get queue => _queue;

  QueueState get state => _state;

  /// 上次批量补全的失败；成功加载或替换来源后清空。
  MusicFailure? get loadFailure => _loadFailure;

  List<QueueItem> get items => _state.items;

  int get index => _state.index;

  PlaybackMode get mode => _state.mode;

  bool get loading => _state.loading;

  Track? get currentTrack => _state.currentTrack;

  bool get hasPrevious => _queue.hasPrevious;

  /// 委托队列判定，避免控制器的副本与队列边界判断漂移。
  bool get hasNext => _queue.hasNext;

  void _handleQueueChanged(QueueState state) {
    _state = state;
    _syncLoadFailure();
    _notify();
  }

  void _syncLoadFailure() {
    final error = _queue.loadError;
    if (error == null) {
      _loadFailure = null;
      return;
    }
    if (error is MusicFailure) {
      _loadFailure = error;
      return;
    }
    _loadFailure = MusicFailure(
      kind: MusicFailureKind.unknown,
      message: '队列加载失败',
      cause: error,
    );
  }

  void _notify() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  void setProvider(MusicProvider provider) {
    _queue.provider = provider;
  }

  /// 来源整体替换；selected 不给时没有当前曲。
  void setSource(Iterable<Object?> items, {Object? selected}) {
    _queue.replace(items, selected: selected);
  }

  Future<void> loadQueue(
    List<String> ids, {
    Iterable<Track> known = const <Track>[],
    MusicProvider? provider,
  }) async {
    await _queue.loadQueue(ids, known: known, provider: provider);
    if (_disposed) {
      return;
    }
    _syncLoadFailure();
  }

  void cancelLoad() {
    _queue.cancelLoad();
    _state = _queue.state;
    _syncLoadFailure();
  }

  bool select(int row) => _queue.select(row);

  bool selectTrack(Track track) => _queue.selectTrack(track);

  bool enqueue(Track track, {bool next = false}) =>
      _queue.enqueue(track, next: next);

  bool remove(int row) => _queue.remove(row);

  bool updateCurrent(Track track) => _queue.updateCurrent(track);

  void clearUpcoming([Track? currentTrack]) =>
      _queue.clearUpcoming(currentTrack);

  void clear() => _queue.clear();

  bool setMode(PlaybackMode mode) => _queue.setMode(mode);

  /// returns 行号，-1 表示队列已播完（off 模式）。
  int navigate(int direction) => _queue.navigate(direction);

  /// 写入播放历史；未注入历史存储时直接返回空列表（不抛错）。
  Future<List<Track>> recordPlayback(Track track) async {
    final history = _history;
    if (history == null) {
      return const <Track>[];
    }
    return history.record(track);
  }

  /// 只读历史，供发现页/我的页直接展示。
  List<Track> get playbackHistory => _history?.read() ?? const <Track>[];

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    // 只有仍挂在队列上时才解除/恢复；共享队列可能已被另一个控制器接管。
    if (_queue.onChanged == _handleQueueChanged) {
      if (_ownsQueue) {
        _queue.cancelLoad();
        _queue.onChanged = null;
      } else {
        _queue.onChanged = _previousOnChanged;
      }
    }
    super.dispose();
  }
}
