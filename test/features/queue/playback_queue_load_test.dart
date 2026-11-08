/// 队列按 ID 批量补全：立即可见、分批、失败中止、迟到响应隔离、会话恢复。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

import 'support/queue_fakes.dart';

List<String> idsOf(PlaybackQueue queue) =>
    queue.items.map((item) => item.id).toList(growable: false);

void main() {
  test('已知歌曲立即可见，缺失项异步补全后按 ID 顺序归位', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    final future = queue.loadQueue(<String>['1', '2'], known: <Track>[makeTrack('2')]);
    expect(queue.loading, isTrue);
    expect(idsOf(queue), <String>['2']);

    await future;
    expect(idsOf(queue), <String>['1', '2']);
    expect(queue.loading, isFalse);
    expect(queue.loadError, isNull);
    expect(fetcher.calls, <List<String>>[
      <String>['1'],
    ]);
  });

  test('batchSize=1 时每轮至少推进一条', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher, batchSize: 1);

    await queue.loadQueue(<String>['1', '2', '3']);

    expect(fetcher.calls.map((batch) => batch.single).toList(),
        <String>['1', '2', '3']);
    expect(idsOf(queue), <String>['1', '2', '3']);
  });

  test('按 batchSize 分批补全（100/100/50）', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    final ids = List<String>.generate(250, (index) => 'song-$index');

    await queue.loadQueue(ids);

    expect(fetcher.calls.map((batch) => batch.length).toList(), <int>[100, 100, 50]);
    expect(queue.items.length, 250);
    expect(queue.loading, isFalse);
    expect(idsOf(queue), ids);
  });

  test('批次失败即整批中止，不生成占位条目', () async {
    final fetcher = FakeQueueTrackFetcher(failOnCall: 1);
    final queue = PlaybackQueue(fetcher: fetcher);

    await queue.loadQueue(<String>['1', '2', '3']);

    expect(queue.items, isEmpty);
    expect(queue.loading, isFalse);
    expect(queue.loadError, isA<MusicFailure>());
    expect(fetcher.calls.length, 1);
  });

  test('后续批次失败时保留已补全结果且不再请求', () async {
    final fetcher = FakeQueueTrackFetcher(failOnCall: 2);
    final queue = PlaybackQueue(fetcher: fetcher, batchSize: 2);

    await queue.loadQueue(<String>['1', '2', '3', '4', '5']);

    expect(idsOf(queue), <String>['1', '2']);
    expect(fetcher.calls.length, 2);
    expect(queue.loading, isFalse);
    expect(queue.loadError, isA<MusicFailure>());
  });

  test('空 id 与重复 id 被过滤', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    await queue.loadQueue(<String>['', '1', '1', '2']);

    expect(fetcher.calls.single, <String>['1', '2']);
    expect(idsOf(queue), <String>['1', '2']);
  });

  test('没有补全端口时保留已知项并报告 unsupported', () async {
    final queue = PlaybackQueue();

    await queue.loadQueue(<String>['1']);

    expect(queue.items, isEmpty);
    expect(queue.loading, isFalse);
    expect(queue.loadError, isA<MusicFailure>());
    expect((queue.loadError! as MusicFailure).kind, MusicFailureKind.unsupported);
  });

  test('replace 取消补全后，迟到响应被代数隔离', () async {
    final fetcher = CompleterQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    final future = queue.loadQueue(<String>['1', '2']);
    expect(queue.loading, isTrue);
    expect(fetcher.calls.length, 1);

    queue.replace(<Object?>[makeTrack('9')], selected: makeTrack('9'));
    fetcher.completers.single.complete(<Track>[makeTrack('1'), makeTrack('2')]);
    await future;

    expect(idsOf(queue), <String>['9']);
    expect(queue.loading, isFalse);
  });

  test('restore 恢复完整项与 deferred 项，hydrate 时补全缺失 ID', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    final saved = <Object?>[
      makeTrack('a').toJson(),
      <String, Object?>{
        'provider': 'netease',
        'kind': 'song',
        'id': 'b',
        'title': '曲目 b',
        'deferred': true,
      },
    ];

    queue.restore(saved, savedIndex: 0, hydrate: true);
    expect(idsOf(queue), <String>['a']);
    expect(queue.index, 0);

    await Future<void>.delayed(Duration.zero);
    expect(idsOf(queue), <String>['a', 'b']);
    expect(queue.index, 0);
    expect(fetcher.calls, <List<String>>[
      <String>['b'],
    ]);
  });

  test('restore 不 hydrate 时不发请求', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    queue.restore(<Object?>[makeTrack('a').toJson()], hydrate: false);

    expect(idsOf(queue), <String>['a']);
    expect(fetcher.calls, isEmpty);
  });

  test('restore 选中 deferred 项时不设置当前曲', () {
    final queue = PlaybackQueue();
    final saved = <Object?>[
      makeTrack('a').toJson(),
      <String, Object?>{
        'provider': 'netease',
        'kind': 'song',
        'id': 'b',
        'title': '曲目 b',
        'deferred': true,
      },
    ];

    queue.restore(saved, savedIndex: 1, hydrate: false);

    expect(idsOf(queue), <String>['a']);
    expect(queue.index, -1);
  });

  test('loadQueue 会使用传入的 provider 生成 identity', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    await queue.loadQueue(<String>['q1'], provider: MusicProvider.qq);

    expect(fetcher.providers.single, MusicProvider.qq);
    expect(queue.items.single.identity, 'qq:song:q1');
  });

  test('先选中的当前曲在批量补全后仍然保留', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    queue.selectTrack(makeTrack('x'));
    expect(idsOf(queue), <String>['x']);

    await queue.loadQueue(<String>['1', '2']);

    expect(idsOf(queue), contains('x'));
    expect(queue.currentTrack?.id, 'x');
    expect(queue.index, idsOf(queue).indexOf('x'));
  });

  test('restore 指定平台后按该平台补全并保留当前曲', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    final saved = <Object?>[
      makeTrack('q1', provider: MusicProvider.qq).toJson(),
      makeTrack('q2', provider: MusicProvider.qq).toJson(),
    ];

    queue.restore(saved, savedIndex: 0, hydrate: true, provider: MusicProvider.qq);
    await Future<void>.delayed(Duration.zero);

    expect(queue.provider, MusicProvider.qq);
    expect(queue.items.map((item) => item.identity).toList(),
        <String>['qq:song:q1', 'qq:song:q2']);
    expect(queue.index, 0);
    expect(queue.currentTrack?.id, 'q1');
  });

  test('带标题的专辑 JSON 不会被当成歌曲', () {
    final queue = PlaybackQueue();

    queue.replace(<Object?>[
      <String, Object?>{
        'provider': 'netease',
        'kind': 'album',
        'id': 'al1',
        'title': '专辑标题',
      },
    ]);

    expect(queue.items, isEmpty);
  });

  test('补全过程中入队或选中的曲目不会被补全结果挤掉', () async {
    final fetcher = CompleterQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    final future = queue.loadQueue(<String>['1', '2']);
    expect(queue.enqueue(makeTrack('9')), isTrue);
    expect(queue.selectTrack(makeTrack('8')), isTrue);

    fetcher.completers.single.complete(<Track>[makeTrack('1'), makeTrack('2')]);
    await future;

    expect(idsOf(queue), <String>['1', '2', '9', '8']);
    expect(queue.loadError, isNull);
  });

  test('补全中追加的曲目在出版后仍落在队尾', () async {
    final fetcher = CompleterQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    final future = queue.loadQueue(<String>['1', '2', '3']);

    expect(queue.enqueue(makeTrack('9')), isTrue);
    // 补全完成前只发布已解析行，追加曲目此时是唯一可见行。
    expect(idsOf(queue), <String>['9']);

    fetcher.completers.single.complete(makeTracks(<String>['1', '2', '3']));
    await future;

    expect(idsOf(queue), <String>['1', '2', '3', '9']);
    expect(queue.items.last.id, '9');
  });

  test('空闲取消不丢 deferred 选中身份', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    queue.restore(
      <Object?>[
        <String, Object?>{
          'provider': 'netease',
          'kind': 'song',
          'id': 'b',
          'deferred': true,
        },
      ],
      savedIndex: 0,
    );
    var notifications = 0;
    queue.onChanged = (_) => notifications++;

    queue.cancelLoad();
    expect(notifications, 0);
    expect(queue.items, isEmpty);

    await queue.loadQueue(<String>['b']);

    expect(queue.index, 0);
    expect(queue.currentTrack?.id, 'b');
  });

  test('取消补全会通知监听者', () async {
    final fetcher = CompleterQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    var notifications = 0;
    queue.onChanged = (_) => notifications++;

    final future = queue.loadQueue(<String>['1', '2']);
    expect(queue.loading, isTrue);
    final beforeCancel = notifications;

    queue.cancelLoad();
    expect(queue.loading, isFalse);
    expect(notifications, beforeCancel + 1);

    fetcher.completers.single.complete(makeTracks(<String>['1', '2']));
    await future;
    expect(queue.items, isEmpty);
  });

  test('没有当前曲时 next 入队保持在队首', () async {
    final fetcher = CompleterQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    final future = queue.loadQueue(<String>['1', '2', '3']);
    expect(queue.index, -1);

    expect(queue.enqueue(makeTrack('9'), next: true), isTrue);
    expect(idsOf(queue), <String>['9']);

    fetcher.completers.single.complete(makeTracks(<String>['1', '2', '3']));
    await future;

    expect(idsOf(queue), <String>['9', '1', '2', '3']);
  });

  test('loadQueue 只保留当前曲与已知项，不混入无关旧条目', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    queue.replace(
      <Object?>[makeTrack('1'), makeTrack('2'), makeTrack('3')],
      selected: makeTrack('2'),
    );
    expect(queue.currentTrack?.id, '2');

    await queue.loadQueue(
      <String>['5', '6'],
      known: <Track>[makeTrack('6')],
    );

    expect(idsOf(queue), <String>['5', '6', '2']);
    expect(queue.currentTrack?.id, '2');
    expect(queue.index, 2);
  });

  test('补全返回平台不一致的曲目时丢弃并报告 provider 错误', () async {
    final fetcher = FakeQueueTrackFetcher(
      onFetch: (ids, provider) => ids
          .map((id) => makeTrack(id, provider: MusicProvider.qq))
          .toList(growable: false),
    );
    final queue = PlaybackQueue(fetcher: fetcher);

    await queue.loadQueue(<String>['1']);

    expect(queue.items, isEmpty);
    expect(queue.loading, isFalse);
    final error = queue.loadError;
    expect(error, isA<MusicFailure>());
    expect((error! as MusicFailure).kind, MusicFailureKind.provider);
  });

  test('补全返回未请求的曲目时不入队也不报错', () async {
    final fetcher = FakeQueueTrackFetcher(
      onFetch: (ids, provider) => <Track>[makeTrack('1'), makeTrack('extra')],
    );
    final queue = PlaybackQueue(fetcher: fetcher);

    await queue.loadQueue(<String>['1']);

    expect(idsOf(queue), <String>['1']);
    expect(queue.loadError, isNull);
  });

  test('请求的 ID 全部非法时报告 provider 错误且不发请求', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    await queue.loadQueue(<String>['', 'bad id', 'a/b']);

    expect(fetcher.calls, isEmpty);
    expect(queue.items, isEmpty);
    expect(queue.loading, isFalse);
    final error = queue.loadError;
    expect(error, isA<MusicFailure>());
    expect((error! as MusicFailure).kind, MusicFailureKind.provider);
  });

  test('切换平台只保留目标平台条目并保持其选中', () {
    final queue = PlaybackQueue();
    queue.replace(
      <Object?>[
        makeTrack('n1'),
        makeTrack('q1', provider: MusicProvider.qq),
        makeTrack('q2', provider: MusicProvider.qq),
      ],
      selected: makeTrack('q2', provider: MusicProvider.qq),
    );
    expect(queue.currentTrack?.id, 'q2');

    queue.provider = MusicProvider.qq;

    expect(idsOf(queue), <String>['q1', 'q2']);
    expect(queue.currentTrack?.id, 'q2');
    expect(queue.index, 1);
  });

  test('切换平台会使在途补全失效', () async {
    final fetcher = CompleterQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    final future = queue.loadQueue(<String>['1', '2']);
    expect(fetcher.calls.length, 1);
    expect(queue.loading, isTrue);

    queue.provider = MusicProvider.qq;
    expect(queue.loading, isFalse);

    fetcher.completers.single.complete(<Track>[makeTrack('1'), makeTrack('2')]);
    await future;

    expect(queue.items, isEmpty);
    expect(queue.loading, isFalse);
  });

  test('切换平台后旧批次的失败不得写回 loadError', () async {
    final fetcher = CompleterQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    final stale = queue.loadQueue(<String>['1', '2']);
    queue.provider = MusicProvider.qq;
    expect(queue.loading, isFalse);

    fetcher.completers.single.completeError(
      const MusicFailure(
        kind: MusicFailureKind.network,
        message: '旧平台补全失败',
      ),
    );
    await stale;

    expect(queue.loading, isFalse);
    expect(queue.loadError, isNull);
    expect(queue.items, isEmpty);
  });

  test('loadQueue 指定平台时丢弃旧平台条目', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    queue.replace(<Object?>[makeTrack('1')], selected: makeTrack('1'));

    await queue.loadQueue(<String>['q1'], provider: MusicProvider.qq);

    expect(queue.provider, MusicProvider.qq);
    expect(idsOf(queue), <String>['q1']);
    expect(queue.currentTrack, isNull);
    expect(fetcher.calls, <List<String>>[
      <String>['q1'],
    ]);
  });

  test('restore 选中 deferred 项时在补全后落位', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    final saved = <Object?>[
      makeTrack('a').toJson(),
      <String, Object?>{
        'provider': 'netease',
        'kind': 'song',
        'id': 'b',
        'title': '曲目 b',
        'deferred': true,
      },
    ];

    queue.restore(saved, savedIndex: 1, hydrate: true);
    expect(queue.index, -1);

    await Future<void>.delayed(Duration.zero);

    expect(idsOf(queue), <String>['a', 'b']);
    expect(queue.index, 1);
    expect(queue.currentTrack?.id, 'b');
  });

  test('restore 接受仅 ID 的 deferred 条目', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    queue.restore(
      <Object?>[
        makeTrack('a').toJson(),
        <String, Object?>{
          'provider': 'netease',
          'kind': 'song',
          'id': 'b',
          'deferred': true,
        },
      ],
      savedIndex: 1,
      hydrate: true,
    );
    await Future<void>.delayed(Duration.zero);

    expect(idsOf(queue), <String>['a', 'b']);
    expect(fetcher.calls, <List<String>>[
      <String>['b'],
    ]);
    expect(queue.currentTrack?.id, 'b');
  });

  test('restore 跳过非歌曲 JSON 且不把它的 id 送进补全', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    queue.restore(
      <Object?>[
        <String, Object?>{
          'provider': 'netease',
          'kind': 'album',
          'id': 'al1',
          'title': '专辑标题',
        },
        <String, Object?>{
          'provider': 'netease',
          'kind': 'song',
          'id': 'b',
          'deferred': true,
        },
      ],
      savedIndex: 0,
      hydrate: true,
    );
    await Future<void>.delayed(Duration.zero);

    expect(idsOf(queue), <String>['b']);
    expect(fetcher.calls, <List<String>>[
      <String>['b'],
    ]);
  });

  test('restore 识别 QueueItem 携带的 deferred 标记', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    final stub = makeTrack('b').copyWith(
      extra: <String, Object?>{'deferred': true},
    );

    queue.restore(<Object?>[makeTrack('a'), stub], hydrate: true);
    await Future<void>.delayed(Duration.zero);

    expect(idsOf(queue), <String>['a', 'b']);
    expect(fetcher.calls, <List<String>>[
      <String>['b'],
    ]);
  });

  test('restore 指定平台时丢弃其它平台条目与选中项', () {
    final queue = PlaybackQueue();
    queue.restore(
      <Object?>[
        makeTrack('q1', provider: MusicProvider.qq).toJson(),
        makeTrack('n1').toJson(),
      ],
      savedIndex: 0,
      provider: MusicProvider.netease,
    );

    expect(queue.provider, MusicProvider.netease);
    expect(queue.items.map((item) => item.identity).toList(),
        <String>['netease:song:n1']);
    expect(queue.index, -1);
  });

  test('known 里的外平台曲目不会掩盖缺失补全', () async {
    final fetcher = FakeQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);

    await queue.loadQueue(
      <String>['1'],
      known: <Track>[makeTrack('1', provider: MusicProvider.qq)],
    );

    expect(fetcher.calls, <List<String>>[
      <String>['1'],
    ]);
    expect(queue.items.single.identity, 'netease:song:1');
    expect(queue.loadError, isNull);
  });

  test('cancelLoad 会通知监听者撤下加载状态', () {
    final fetcher = CompleterQueueTrackFetcher();
    final queue = PlaybackQueue(fetcher: fetcher);
    queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));
    var notifications = 0;
    queue.onChanged = (state) => notifications++;

    final pending = queue.loadQueue(<String>['1', '2']);
    expect(queue.loading, isTrue);
    final before = notifications;

    queue.cancelLoad();

    expect(notifications, before + 1);
    expect(queue.loading, isFalse);
    expect(queue.items.map((item) => item.id).toList(), <String>['a']);
    // 取消后迟到的响应不得改变队列。
    fetcher.completers.single.complete(<Track>[makeTrack('1'), makeTrack('2')]);
    return pending.then((_) {
      expect(queue.items.map((item) => item.id).toList(), <String>['a']);
    });
  });

  test('restore 接受 QueueItem 条目', () {
    final queue = PlaybackQueue();
    queue.restore(
      <Object?>[QueueItem(track: makeTrack('a'))],
      savedIndex: 0,
    );

    expect(idsOf(queue), <String>['a']);
    expect(queue.index, 0);
    expect(queue.currentTrack?.id, 'a');
  });

  test('restore 未指定平台时按首条推断', () {
    final queue = PlaybackQueue();
    queue.restore(
      <Object?>[makeTrack('q1', provider: MusicProvider.qq).toJson()],
      savedIndex: 0,
    );

    expect(queue.provider, MusicProvider.qq);
    expect(queue.items.single.identity, 'qq:song:q1');
    expect(queue.index, 0);
  });

  test('restore 忽略非歌曲 JSON', () {
    final queue = PlaybackQueue();
    queue.restore(<Object?>[
      <String, Object?>{
        'provider': 'netease',
        'kind': 'album',
        'id': 'al1',
        'title': '专辑标题',
      },
      makeTrack('a').toJson(),
    ], savedIndex: 0);

    expect(idsOf(queue), <String>['a']);
    expect(queue.index, -1);
  });
}
