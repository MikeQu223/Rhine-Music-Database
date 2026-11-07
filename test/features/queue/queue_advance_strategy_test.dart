/// 后台续播前瞻策略：只验证纯决策，不声称已验证锁屏续播。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

import 'support/queue_fakes.dart';

QueueState stateOf(
  List<Track> tracks, {
  int? selectedIndex,
  PlaybackMode mode = PlaybackMode.all,
}) {
  final queue = PlaybackQueue(mode: mode);
  queue.replace(
    tracks,
    selected: selectedIndex == null ? null : tracks[selectedIndex],
  );
  return queue.state;
}

void main() {
  const strategy = LookaheadQueueAdvanceStrategy();
  final tracks = makeTracks(<String>['a', 'b', 'c', 'd']);

  test('空队列标记为当前曲后停止', () {
    final plan = strategy.plan(PlaybackQueue().state);

    expect(plan.rows, isEmpty);
    expect(plan.stopsAfterCurrent, isTrue);
    expect(plan.requiresHandlerIsolate, isFalse);
  });

  test('列表循环环形预取后续行', () {
    final plan = strategy.plan(
      stateOf(tracks.sublist(0, 3), selectedIndex: 1),
    );

    expect(plan.rows, <int>[2, 0]);
    expect(plan.stopsAfterCurrent, isFalse);
  });

  test('顺序播放停在末尾时标记 stops', () {
    final plan = strategy.plan(
      stateOf(tracks.sublist(0, 3), selectedIndex: 2, mode: PlaybackMode.off),
    );

    expect(plan.rows, isEmpty);
    expect(plan.stopsAfterCurrent, isTrue);
  });

  test('顺序播放只取不越界的后续行', () {
    final plan = strategy.plan(
      stateOf(tracks, selectedIndex: 1, mode: PlaybackMode.off),
      lookahead: 2,
    );

    expect(plan.rows, <int>[2, 3]);
    expect(plan.stopsAfterCurrent, isFalse);
  });

  test('顺序播放前瞻越界不误报 stops', () {
    final plan = strategy.plan(
      stateOf(tracks, selectedIndex: 1, mode: PlaybackMode.off),
      lookahead: 5,
    );

    expect(plan.rows, <int>[2, 3]);
    expect(plan.stopsAfterCurrent, isFalse);
  });

  test('两首歌环形预取不含当前行', () {
    final plan = strategy.plan(
      stateOf(makeTracks(<String>['a', 'b']), selectedIndex: 0),
    );

    expect(plan.rows, <int>[1]);
  });

  test('环形预取超长前瞻不重复', () {
    final plan = strategy.plan(
      stateOf(tracks.sublist(0, 3), selectedIndex: 1),
      lookahead: 10,
    );

    expect(plan.rows, <int>[2, 0]);
    expect(plan.rows.toSet(), hasLength(2));
  });

  test('单曲循环只预取当前曲', () {
    final plan = strategy.plan(
      stateOf(tracks, selectedIndex: 2, mode: PlaybackMode.one),
    );

    expect(plan.rows, <int>[2]);
    expect(plan.stopsAfterCurrent, isFalse);
  });

  test('随机模式必须交给 handler isolate 决策', () {
    final plan = strategy.plan(
      stateOf(tracks, selectedIndex: 1, mode: PlaybackMode.shuffle),
    );

    expect(plan.rows, <int>[1]);
    expect(plan.requiresHandlerIsolate, isTrue);
  });

  test('lookahead 小于 1 时按 1 处理', () {
    final plan = strategy.plan(
      stateOf(tracks, selectedIndex: 0),
      lookahead: 0,
    );

    expect(plan.rows, <int>[1]);
  });

  test('没有选中行时以首行为当前', () {
    final plan = strategy.plan(stateOf(tracks));

    expect(plan.rows, <int>[0, 1]);
  });

  test('没有选中行时环形预取覆盖整圈', () {
    final plan = strategy.plan(
      stateOf(tracks),
      lookahead: 10,
    );

    expect(plan.rows, <int>[0, 1, 2, 3]);
  });

  test('两首歌没有选中行时两行都可预取', () {
    final plan = strategy.plan(stateOf(makeTracks(<String>['a', 'b'])));

    expect(plan.rows, <int>[0, 1]);
  });

  test('单曲顺序播放：未选中可预取，选中即播完', () {
    final unselected = strategy.plan(
      stateOf(makeTracks(<String>['a']), mode: PlaybackMode.off),
    );
    expect(unselected.rows, <int>[0]);
    expect(unselected.stopsAfterCurrent, isFalse);

    final selected = strategy.plan(
      stateOf(makeTracks(<String>['a']),
          selectedIndex: 0, mode: PlaybackMode.off),
    );
    expect(selected.rows, isEmpty);
    expect(selected.stopsAfterCurrent, isTrue);
  });

  test('QueueAdvancePlan 值相等', () {
    const a = QueueAdvancePlan(rows: <int>[1, 2]);
    const b = QueueAdvancePlan(rows: <int>[1, 2]);
    const c = QueueAdvancePlan(rows: <int>[1], stopsAfterCurrent: true);

    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(c));
    expect(a.toString(), contains('rows=[1, 2]'));
  });
}
