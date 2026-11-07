/// 后台续播的前瞻策略抽象。
///
/// M0 尚未判定「锁屏续播时 URL 由哪个 isolate 持有」，因此这里只做纯决策：
/// 给定当前队列与模式，给出应预取的后续行；不假设任何播放器能力。
/// Gate 4 的「锁屏续播 ≥3 首」在本模块内无法验证，结论标为 unverified-by-M4。
library;

import '../../domain/domain.dart';
import 'playback_queue.dart';

/// 后续播放计划。
class QueueAdvancePlan {
  const QueueAdvancePlan({
    this.rows = const <int>[],
    this.stopsAfterCurrent = false,
    this.requiresHandlerIsolate = false,
  });

  /// 需要提前解析 URL 的行号，按播放顺序排列。
  final List<int> rows;

  /// 当前曲之后没有可续播歌曲（顺序播放到底）。
  final bool stopsAfterCurrent;

  /// 随机模式下无法预知下一首，必须由 audio handler isolate 决策。
  final bool requiresHandlerIsolate;

  @override
  bool operator ==(Object other) {
    if (other is! QueueAdvancePlan ||
        other.stopsAfterCurrent != stopsAfterCurrent ||
        other.requiresHandlerIsolate != requiresHandlerIsolate ||
        other.rows.length != rows.length) {
      return false;
    }
    for (var row = 0; row < rows.length; row++) {
      if (other.rows[row] != rows[row]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        List<int>.unmodifiable(rows).length,
        Object.hashAll(rows),
        stopsAfterCurrent,
        requiresHandlerIsolate,
      );

  @override
  String toString() =>
      'QueueAdvancePlan(rows=$rows, stops=$stopsAfterCurrent, handler=$requiresHandlerIsolate)';
}

/// 策略端口；M0 判定后可以整体替换，播放器/队列不感知实现。
abstract interface class QueueAdvanceStrategy {
  QueueAdvancePlan plan(QueueState state, {int lookahead = 2});
}

/// 默认实现：
/// - off：只取当前行之后、不跨越末尾，末尾时 stopsAfterCurrent=true；
/// - all：环形取后续 [lookahead] 行；
/// - one：只预取当前曲；
/// - shuffle：只能预取当前曲，后续必须由 handler isolate 决定。
class LookaheadQueueAdvanceStrategy implements QueueAdvanceStrategy {
  const LookaheadQueueAdvanceStrategy();

  @override
  QueueAdvancePlan plan(QueueState state, {int lookahead = 2}) {
    if (state.isEmpty) {
      return const QueueAdvancePlan(stopsAfterCurrent: true);
    }
    final size = state.items.length;
    final index = state.index >= 0 && state.index < size ? state.index : -1;
    if (state.mode == PlaybackMode.one) {
      return QueueAdvancePlan(rows: <int>[index >= 0 ? index : 0]);
    }
    if (state.mode == PlaybackMode.shuffle) {
      return QueueAdvancePlan(
        rows: <int>[index >= 0 ? index : 0],
        requiresHandlerIsolate: true,
      );
    }
    final count = lookahead < 1 ? 1 : lookahead;
    final rows = <int>[];
    if (state.mode == PlaybackMode.off) {
      for (var step = 1; step <= count; step++) {
        final row = index + step;
        if (row < 0 || row >= size) {
          break;
        }
        rows.add(row);
      }
      // 播完只取决于当前行是否末行，与前瞻是否越界无关。
      return QueueAdvancePlan(
        rows: rows,
        stopsAfterCurrent: index >= size - 1,
      );
    }
    if (size == 1) {
      return const QueueAdvancePlan(rows: <int>[0]);
    }
    // 环形预取最多覆盖其余 size-1 行，避免长前瞻重复同几行。
    final steps = count < size - 1 ? count : size - 1;
    final seen = <int>{};
    for (var step = 1; step <= steps; step++) {
      final row = (index + step) % size;
      if (seen.add(row)) {
        rows.add(row);
      }
    }
    return QueueAdvancePlan(rows: rows);
  }
}
