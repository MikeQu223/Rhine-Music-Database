/// 队列控制器：状态源转发、失败翻译与历史写入。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/preferences_store.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

import 'support/queue_fakes.dart';

List<String> idsOf(Iterable<QueueItem> items) =>
    items.map((item) => item.id).toList(growable: false);

void main() {
  test('setSource 转发并暴露当前曲与相邻可用状态', () {
    final controller = PlaybackQueueController();
    var notifications = 0;
    controller.addListener(() => notifications++);

    controller.setSource(
      <Object?>[makeTrack('a'), makeTrack('b')],
      selected: makeTrack('b'),
    );

    expect(idsOf(controller.items), <String>['a', 'b']);
    expect(controller.index, 1);
    expect(controller.currentTrack?.id, 'b');
    expect(controller.hasPrevious, isTrue);
    expect(controller.hasNext, isTrue);
    expect(controller.state.isNotEmpty, isTrue);
    expect(notifications, 1);
  });

  test('空控制器没有当前曲', () {
    final controller = PlaybackQueueController();

    expect(controller.items, isEmpty);
    expect(controller.currentTrack, isNull);
    expect(controller.hasPrevious, isFalse);
    expect(controller.hasNext, isFalse);
  });

  test('loadQueue 补全后暴露条目并清空 loading', () async {
    final controller = PlaybackQueueController(fetcher: FakeQueueTrackFetcher());

    await controller.loadQueue(<String>['1', '2']);

    expect(idsOf(controller.items), <String>['1', '2']);
    expect(controller.loading, isFalse);
    expect(controller.loadFailure, isNull);
  });

  test('补全失败翻译为 MusicFailure 并停止 loading', () async {
    final controller = PlaybackQueueController(
      fetcher: FakeQueueTrackFetcher(failOnCall: 1),
    );

    await controller.loadQueue(<String>['1']);

    expect(controller.loading, isFalse);
    expect(controller.loadFailure, isNotNull);
    expect(controller.loadFailure!.kind, MusicFailureKind.network);
    expect(controller.loadFailure!.message, '模拟队列补全失败');
  });

  test('非 MusicFailure 异常归为 unknown 并提供兜底文案', () async {
    final controller = PlaybackQueueController(
      fetcher: CallbackQueueTrackFetcher(
        (ids, provider) async => throw StateError('boom'),
      ),
    );

    await controller.loadQueue(<String>['1']);

    expect(controller.loadFailure!.kind, MusicFailureKind.unknown);
    expect(controller.loadFailure!.message, '队列加载失败');
  });

  test('再次成功加载会清空上次失败', () async {
    final fetcher = FakeQueueTrackFetcher(failOnCall: 1);
    final controller = PlaybackQueueController(fetcher: fetcher);

    await controller.loadQueue(<String>['1']);
    expect(controller.loadFailure, isNotNull);

    await controller.loadQueue(<String>['2']);
    expect(controller.loadFailure, isNull);
  });

  test('recordPlayback 写入历史并可直接读取', () async {
    final history = JsonPlaybackHistoryStore(MemoryPreferencesStore());
    final controller = PlaybackQueueController(history: history);

    final written = await controller.recordPlayback(makeTrack('h1'));

    expect(written.single.id, 'h1');
    expect(controller.playbackHistory.map((track) => track.id).toList(),
        <String>['h1']);
  });

  test('未注入历史存储时 recordPlayback 返回空列表且不抛错', () async {
    final controller = PlaybackQueueController();

    final written = await controller.recordPlayback(makeTrack('h1'));

    expect(written, isEmpty);
    expect(controller.playbackHistory, isEmpty);
  });

  test('navigate 返回行号并移动当前曲', () {
    final controller = PlaybackQueueController();
    controller.setSource(
      <Object?>[makeTrack('a'), makeTrack('b')],
      selected: makeTrack('a'),
    );

    expect(controller.navigate(1), 1);
    expect(controller.index, 1);
  });

  test('setMode 仅在值变化时通知', () {
    final controller = PlaybackQueueController();
    var notifications = 0;
    controller.addListener(() => notifications++);

    expect(controller.setMode(PlaybackMode.shuffle), isTrue);
    expect(controller.mode, PlaybackMode.shuffle);
    expect(controller.setMode(PlaybackMode.shuffle), isFalse);
    expect(notifications, 1);
  });

  test('顺序播放停在末尾时 hasNext 为 false', () {
    final controller = PlaybackQueueController();
    controller.setSource(<Object?>[makeTrack('a')], selected: makeTrack('a'));

    expect(controller.hasNext, isTrue);
    controller.setMode(PlaybackMode.off);

    expect(controller.hasNext, isFalse);
  });

  test('取消补全后立即结束 loading 且不残留条目', () async {
    final fetcher = CompleterQueueTrackFetcher();
    final controller = PlaybackQueueController(fetcher: fetcher);
    final pending = controller.loadQueue(<String>['1']);
    expect(controller.loading, isTrue);

    controller.cancelLoad();

    expect(controller.loading, isFalse);
    expect(controller.items, isEmpty);
    fetcher.completers.single.complete(<Track>[]);
    await pending;
  });

  test('销毁共享队列的拥有者不影响其他控制器', () {
    final owner = PlaybackQueueController();
    final queue = owner.queue;
    final shared = PlaybackQueueController(queue: queue);

    owner.dispose();
    queue.replace(<Object?>[makeTrack('a')]);

    expect(shared.items, hasLength(1));
  });

  test('反序销毁共享队列后不残留已销毁回调', () {
    final owner = PlaybackQueueController();
    final queue = owner.queue;
    final shared = PlaybackQueueController(queue: queue);

    owner.dispose();
    shared.dispose();

    expect(queue.onChanged, isNull);
    expect(queue.hasStateListeners, isFalse);
  });

  test('销毁自有队列解除回调且可重复调用', () {
    final controller = PlaybackQueueController();
    final queue = controller.queue;

    controller.dispose();
    expect(queue.onChanged, isNull);

    controller.dispose();
  });

  test('dispose 后队列变化不再通知', () {
    final controller = PlaybackQueueController();
    var notifications = 0;
    controller.addListener(() => notifications++);
    controller.setSource(<Object?>[makeTrack('a')]);
    expect(notifications, 1);

    controller.dispose();
    controller.setSource(<Object?>[makeTrack('b')]);

    expect(notifications, 1);
  });
}
