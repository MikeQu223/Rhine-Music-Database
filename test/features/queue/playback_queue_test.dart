/// 队列纯逻辑：来源替换、选择、插入、移除、清空、模式导航、状态快照。
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

import 'support/queue_fakes.dart';

List<String> idsOf(PlaybackQueue queue) =>
    queue.items.map((item) => item.id).toList(growable: false);

void main() {
  group('replace 来源替换', () {
    test('只收歌曲、跳过空 id、按 identity 去重并保序', () {
      final queue = PlaybackQueue();
      final empty = Track(provider: 'netease', id: '', title: '空');
      queue.replace(<Object?>[
        makeTrack('b'),
        Album(provider: 'netease', id: 'al', title: '专辑'),
        makeTrack('a'),
        makeTrack('b'),
        empty,
      ]);

      expect(idsOf(queue), <String>['b', 'a']);
      expect(queue.index, -1);
      expect(queue.current, isNull);
    });

    test('selected 定位到对应行；选不中时没有当前曲', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a'), makeTrack('b')], selected: makeTrack('b'));
      expect(queue.index, 1);
      expect(queue.currentTrack?.id, 'b');

      queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('missing'));
      expect(queue.index, -1);
      expect(queue.currentTrack, isNull);
    });

    test('替换会清空随机历史', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a'), makeTrack('b')], selected: makeTrack('a'));
      queue.select(1);
      expect(queue.shuffleHistory, isNotEmpty);

      queue.replace(<Object?>[makeTrack('c')], selected: makeTrack('c'));
      expect(queue.shuffleHistory, isEmpty);
    });
  });

  group('selectTrack / select', () {
    test('空队列选曲追加并成为当前曲', () {
      final queue = PlaybackQueue();
      expect(queue.selectTrack(makeTrack('a')), isTrue);
      expect(idsOf(queue), <String>['a']);
      expect(queue.index, 0);
    });

    test('已在队列则移动到该行并记录上一首', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a'), makeTrack('b'), makeTrack('c')], selected: makeTrack('a'));

      expect(queue.selectTrack(makeTrack('c')), isTrue);
      expect(queue.index, 2);
      expect(queue.shuffleHistory, <String>['netease:song:a']);
    });

    test('重复选择当前曲不改变索引也不记历史', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));

      expect(queue.selectTrack(makeTrack('a')), isTrue);
      expect(queue.index, 0);
      expect(queue.shuffleHistory, isEmpty);
    });

    test('select 越界返回 false 且不移动', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));

      expect(queue.select(-1), isFalse);
      expect(queue.select(1), isFalse);
      expect(queue.index, 0);
    });

    test('select 移动时记录上一首，重复选择同一行不记录', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a'), makeTrack('b')], selected: makeTrack('a'));

      expect(queue.select(1), isTrue);
      expect(queue.select(1), isTrue);
      expect(queue.shuffleHistory, <String>['netease:song:a']);
    });
  });

  group('enqueue 插入', () {
    test('next 插到当前曲之后，否则追加到末尾', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a'), makeTrack('b')], selected: makeTrack('a'));

      expect(queue.enqueue(makeTrack('c'), next: true), isTrue);
      expect(idsOf(queue), <String>['a', 'c', 'b']);

      expect(queue.enqueue(makeTrack('d')), isTrue);
      expect(idsOf(queue), <String>['a', 'c', 'b', 'd']);
      expect(queue.index, 0);
    });

    test('重复歌曲先移除旧位置再插入，当前行之前被移除时索引前移', () {
      final queue = PlaybackQueue();
      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b'), makeTrack('c'), makeTrack('d')],
        selected: makeTrack('c'),
      );

      expect(queue.enqueue(makeTrack('a'), next: true), isTrue);
      expect(idsOf(queue), <String>['b', 'c', 'a', 'd']);
      expect(queue.index, 1);
    });

    test('重复入队当前曲返回 false 且队列不变', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a'), makeTrack('b')], selected: makeTrack('a'));

      expect(queue.enqueue(makeTrack('a')), isFalse);
      expect(idsOf(queue), <String>['a', 'b']);
    });

    test('本地与非本地队列互相隔离', () {
      final queue = PlaybackQueue(provider: MusicProvider.netease);
      queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));

      expect(queue.enqueue(makeTrack('local-1', provider: MusicProvider.local)), isFalse);

      final localQueue = PlaybackQueue(provider: MusicProvider.local);
      localQueue.replace(<Object?>[makeTrack('local-1', provider: MusicProvider.local)],
          selected: makeTrack('local-1', provider: MusicProvider.local));
      expect(localQueue.enqueue(makeTrack('online-1')), isFalse);
    });
  });

  test('混合暂存中已存在的跨平台行可选中并迁移平台', () {
    final queue = PlaybackQueue()
      ..replace(
        <Object?>[
          makeTrack('n1'),
          makeTrack('q1', provider: MusicProvider.qq),
          makeTrack('q2', provider: MusicProvider.qq),
        ],
        selected: makeTrack('q2', provider: MusicProvider.qq),
      );

    expect(queue.selectTrack(makeTrack('q1', provider: MusicProvider.qq)),
        isTrue);
    expect(queue.provider, MusicProvider.qq);
    expect(queue.currentTrack?.id, 'q1');
    expect(idsOf(queue), <String>['q1', 'q2']);
  });

  test('跨平台曲目不能入队或选中', () {
    final queue = PlaybackQueue()
      ..replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));
    final foreign = makeTrack('q1', provider: MusicProvider.qq);

    expect(queue.enqueue(foreign), isFalse);
    expect(queue.selectTrack(foreign), isFalse);
    expect(queue.items, hasLength(1));
    expect(queue.currentTrack?.id, 'a');
  });

  group('remove / clearUpcoming / clear', () {
    test('当前曲与越界行不可移除，移除前面的行会修正索引', () {
      final queue = PlaybackQueue();
      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b'), makeTrack('c')],
        selected: makeTrack('b'),
      );

      expect(queue.remove(1), isFalse);
      expect(queue.remove(3), isFalse);
      expect(queue.remove(-1), isFalse);

      expect(queue.remove(0), isTrue);
      expect(idsOf(queue), <String>['b', 'c']);
      expect(queue.index, 0);
      expect(queue.remove(1), isTrue);
      expect(idsOf(queue), <String>['b']);
    });

    test('clearUpcoming 只保留当前曲', () {
      final queue = PlaybackQueue();
      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b'), makeTrack('c')],
        selected: makeTrack('b'),
      );

      queue.clearUpcoming();
      expect(idsOf(queue), <String>['b']);
      expect(queue.index, 0);
    });

    test('没有当前曲时 clearUpcoming 清空队列', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a'), makeTrack('b')]);

      queue.clearUpcoming();
      expect(queue.items, isEmpty);
      expect(queue.index, -1);
    });

    test('clear 清空队列但保留模式', () {
      final queue = PlaybackQueue(mode: PlaybackMode.shuffle);
      queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));

      queue.clear();
      expect(queue.items, isEmpty);
      expect(queue.mode, PlaybackMode.shuffle);
    });
  });

  group('hasNext', () {
    test('反映队列边界与 off 模式末尾', () {
      final queue = PlaybackQueue();
      expect(queue.hasNext, isFalse);
      expect(queue.hasPrevious, isFalse);

      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b')],
        selected: makeTrack('b'),
      );
      expect(queue.hasNext, isTrue);
      expect(queue.hasPrevious, isTrue);

      queue.setMode(PlaybackMode.off);
      expect(queue.hasNext, isFalse);

      queue.select(0);
      expect(queue.hasNext, isTrue);
    });
  });

  group('navigate 模式导航', () {
    test('空队列返回 -1，0 方向回到当前行', () {
      expect(PlaybackQueue().navigate(1), -1);

      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));
      expect(queue.navigate(0), 0);
    });

    test('列表循环：末尾下一首回到开头，开头上一首绕到末尾', () {
      final queue = PlaybackQueue();
      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b'), makeTrack('c')],
        selected: makeTrack('c'),
      );

      expect(queue.navigate(1), 0);
      expect(queue.index, 0);
      expect(queue.navigate(-1), 2);
      expect(queue.index, 2);
    });

    test('顺序播放到底返回 -1 且不移动', () {
      final queue = PlaybackQueue(mode: PlaybackMode.off);
      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b')],
        selected: makeTrack('b'),
      );

      expect(queue.navigate(1), -1);
      expect(queue.index, 1);
    });

    test('单曲循环前后都停在当前曲', () {
      final queue = PlaybackQueue(mode: PlaybackMode.one);
      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b')],
        selected: makeTrack('b'),
      );

      expect(queue.navigate(1), 1);
      expect(queue.navigate(-1), 1);
      expect(queue.index, 1);
    });

    test('随机前进落在其它行并移动', () {
      final queue = PlaybackQueue(
        mode: PlaybackMode.shuffle,
        random: Random(7),
      );
      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b'), makeTrack('c'), makeTrack('d'), makeTrack('e')],
        selected: makeTrack('a'),
      );

      final row = queue.navigate(1);
      expect(row, inInclusiveRange(1, 4));
      expect(queue.index, row);
    });

    test('随机后退按真实播放历史', () {
      final queue = PlaybackQueue(mode: PlaybackMode.shuffle);
      queue.replace(
        <Object?>[makeTrack('a'), makeTrack('b'), makeTrack('c'), makeTrack('d')],
        selected: makeTrack('a'),
      );
      queue.select(2);

      expect(queue.navigate(-1), 0);
      expect(queue.index, 0);

      // 历史耗尽后退回线性回绕。
      expect(queue.navigate(-1), 3);
      expect(queue.index, 3);
    });

    test('setMode 相同值返回 false，不同值生效', () {
      final queue = PlaybackQueue();
      expect(queue.setMode(PlaybackMode.all), isFalse);
      expect(queue.setMode(PlaybackMode.shuffle), isTrue);
      expect(queue.mode, PlaybackMode.shuffle);
    });
  });

  group('QueueState 快照', () {
    test('相等性与 canRemove/currentTrack', () {
      final queue = PlaybackQueue();
      queue.replace(<Object?>[makeTrack('a'), makeTrack('b')], selected: makeTrack('a'));

      final first = queue.state;
      final second = queue.state;
      expect(first, second);
      expect(first.currentTrack?.id, 'a');
      expect(first.canRemove(0), isFalse);
      expect(first.canRemove(1), isTrue);
      expect(first.canRemove(2), isFalse);

      queue.select(1);
      expect(queue.state, isNot(first));
    });

    test('onChanged 在每次状态变化时回调', () {
      final queue = PlaybackQueue();
      final snapshots = <QueueState>[];
      queue.onChanged = snapshots.add;

      queue.replace(<Object?>[makeTrack('a')], selected: makeTrack('a'));
      queue.enqueue(makeTrack('b'));
      queue.select(1);

      expect(snapshots.length, 3);
      expect(snapshots.last.index, 1);
      expect(snapshots.last.items.length, 2);
    });
  });

  test('batchSize 默认值合法且可显式下界', () {
    expect(PlaybackQueue().batchSize, PlaybackQueue.defaultBatchSize);
    expect(PlaybackQueue(batchSize: 1).batchSize, 1);
  });

  test('batchSize 必须大于 0', () {
    expect(() => PlaybackQueue(batchSize: 0), throwsArgumentError);
    expect(() => PlaybackQueue(batchSize: -5), throwsArgumentError);
  });
}
