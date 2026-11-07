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
        _history = history {
    _queue.fetcher = fetcher ?? _queue.fetcher;
    _queue.onChanged = _handleQueueChanged;
    _state = _queue.state;
  }

  final PlaybackQueue _queue;
  final PlaybackHistoryStore? _history;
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

  bool get hasPrevious => _state.isNotEmpty;

  bool get hasNext =>
      _state.isNotEmpty &&
      !(_state.mode == PlaybackMode.off &&
          _state.index >= _state.length - 1);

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
    _syncLoadFailure();
    _notify();
  }

  void cancelLoad() {
    _queue.cancelLoad();
    _state = _queue.state;
    _syncLoadFailure();
    _notify();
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
    _queue.onChanged = null;
    _disposed = true;
    super.dispose();
  }
}
