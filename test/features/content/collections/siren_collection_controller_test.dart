import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/content/collections/local_collections.dart';
import 'package:rhine_music_database/features/content/collections/local_collections_store.dart';
import 'package:rhine_music_database/features/content/collections/siren_collection_controller.dart';

class FakeStore implements LocalCollectionsStore {
  FakeStore({this.value});

  LocalCollections? value;
  Object? loadError;
  Object? saveError;
  int loads = 0;
  final List<LocalCollections> saves = <LocalCollections>[];

  @override
  Future<LocalCollections?> load(MusicProvider provider) async {
    loads++;
    final error = loadError;
    if (error != null) {
      throw error;
    }
    return value;
  }

  @override
  Future<void> save(LocalCollections collections) async {
    final error = saveError;
    if (error != null) {
      throw error;
    }
    value = collections;
    saves.add(collections);
  }
}

SirenCollectionController buildController(
  FakeStore store, {
  String Function()? idGenerator,
  int Function()? clock,
}) {
  return SirenCollectionController(
    store: store,
    idGenerator: idGenerator ?? () => 'x',
    clock: clock ?? () => 1000,
  );
}

void main() {
  group('load', () {
    test('读取已有收藏并按新到旧展示', () async {
      final store = FakeStore(
        value: LocalCollections(
          provider: MusicProvider.siren,
          liked: const <String>['a', 'b'],
          playlists: <LocalPlaylist>[
            LocalPlaylist(id: 'p1', name: '通勤', createdAt: 10),
          ],
        ),
      );
      final controller = buildController(store);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.loaded, isTrue);
      expect(controller.likedIds, <String>['b', 'a']);
      expect(controller.likedCount, 2);
      expect(controller.playlistCount, 1);
      expect(controller.status, '已载入 2 首收藏、1 个歌单');
      expect(controller.loading, isFalse);
      expect(controller.busy, isFalse);
    });

    test('没有文件时提示为空，不抛错', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.loaded, isTrue);
      expect(controller.likedCount, 0);
      expect(controller.status, '本地收藏为空');
      expect(controller.failure, isNull);
    });

    test('重复 load 复用结果，force 才会重新读盘', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);

      await controller.load();
      await controller.load();
      expect(store.loads, 1);

      await controller.load(force: true);
      expect(store.loads, 2);
    });

    test('读取失败落到 failure 与状态文案', () async {
      final store = FakeStore()..loadError = MusicFailure.network('离线');
      final controller = buildController(store);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.failure?.kind, MusicFailureKind.network);
      expect(controller.status, '离线');
      expect(controller.loaded, isFalse);
      expect(controller.loading, isFalse);
    });

    test('未知异常归一为 runtimeUnavailable', () async {
      final store = FakeStore()..loadError = StateError('坏文件');
      final controller = buildController(store);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.failure?.kind, MusicFailureKind.runtimeUnavailable);
      expect(controller.status, '本地收藏读取失败');
    });
  });

  group('收藏开关', () {
    test('toggleLike 写盘并给出提示', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);

      expect(await controller.toggleLike('t1'), isTrue);
      expect(controller.likedIds, <String>['t1']);
      expect(controller.status, '已收藏');
      expect(store.saves, hasLength(1));
      expect(store.value?.likedInOrder, <String>['t1']);

      expect(await controller.toggleLike('t1'), isTrue);
      expect(controller.likedIds, isEmpty);
      expect(controller.status, '已取消收藏');
      expect(store.saves, hasLength(2));
    });

    test('读取失败后不写盘，避免覆盖磁盘上的旧收藏', () async {
      final store = FakeStore()..loadError = MusicFailure.network('离线');
      final controller = buildController(store);
      addTearDown(controller.dispose);

      expect(await controller.toggleLike('t1'), isFalse);

      expect(store.saves, isEmpty);
      expect(controller.likedCount, 0);
      expect(controller.failure?.kind, MusicFailureKind.network);
    });

    test('并发写盘被拒绝，只有第一次生效', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);
      await controller.load();

      final first = controller.toggleLike('a');
      final second = controller.toggleLike('b');

      expect(await first, isTrue);
      expect(await second, isFalse);
      expect(controller.likedIds, <String>['a']);
      expect(store.saves, hasLength(1));
    });

    test('状态未变化不写盘', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);

      expect(await controller.setLiked('t1', false), isTrue);
      expect(store.saves, isEmpty);
      expect(await controller.setLiked('', true), isFalse);
    });

    test('保存失败回滚并保留 failure', () async {
      final store = FakeStore(
        value: LocalCollections(
          provider: MusicProvider.siren,
          liked: const <String>['a'],
        ),
      );
      final controller = buildController(store);
      addTearDown(controller.dispose);
      await controller.load();
      store.saveError = MusicFailure.network('写入失败');

      expect(await controller.toggleLike('b'), isFalse);

      expect(controller.likedIds, <String>['a']);
      expect(controller.failure?.kind, MusicFailureKind.network);
      expect(controller.status, '写入失败');
      expect(controller.saving, isFalse);
      expect(controller.busy, isFalse);
    });

    test('未知保存异常回滚并归一为 runtimeUnavailable', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);
      store.saveError = StateError('磁盘坏了');

      expect(await controller.toggleLike('t1'), isFalse);

      expect(controller.likedCount, 0);
      expect(controller.failure?.kind, MusicFailureKind.runtimeUnavailable);
      expect(controller.status, '本地收藏保存失败');
    });
  });

  group('歌单操作', () {
    test('createPlaylist 使用注入的 id 与时钟', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);

      final playlist = await controller.createPlaylist(' 通勤 ');

      expect(playlist, isNotNull);
      expect(playlist!.id, 'local-x');
      expect(playlist.name, '通勤');
      expect(playlist.createdAt, 1000);
      expect(controller.playlistById('local-x')?.name, '通勤');
      expect(controller.status, '已创建歌单「通勤」');
      expect(store.saves, hasLength(1));
    });

    test('歌单名过长或数量达到上限时拒绝', () async {
      final many = <LocalPlaylist>[
        for (var index = 0; index < 200; index += 1)
          LocalPlaylist(id: 'p$index', name: 'P$index', createdAt: index),
      ];
      final store = FakeStore(
        value: LocalCollections(provider: MusicProvider.siren, playlists: many),
      );
      final controller = buildController(store);
      addTearDown(controller.dispose);
      await controller.load();

      expect(await controller.createPlaylist(List<String>.filled(101, '长').join()), isNull);
      expect(controller.status, '歌单名过长');
      expect(await controller.createPlaylist('新歌单'), isNull);
      expect(controller.status, '歌单数量已达上限');
    });

    test('空名称与重复 id 不写盘', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);

      expect(await controller.createPlaylist('  '), isNull);
      expect(controller.status, '歌单名不能为空');
      expect(store.saves, isEmpty);

      await controller.createPlaylist('通勤', id: 'p1');
      expect(await controller.createPlaylist('别的', id: 'p1'), isNull);
      expect(controller.status, '歌单已存在');
      expect(store.saves, hasLength(1));
    });

    test('重命名与删除歌单', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);
      await controller.createPlaylist('通勤', id: 'p1');

      expect(await controller.renamePlaylist('p1', '夜间'), isTrue);
      expect(controller.playlistById('p1')?.name, '夜间');
      expect(controller.status, '已重命名为「夜间」');
      expect(await controller.renamePlaylist('missing', 'x'), isFalse);
      expect(controller.status, '歌单不存在');

      expect(await controller.deletePlaylist('p1'), isTrue);
      expect(controller.playlistCount, 0);
      expect(controller.status, '已删除歌单');
      expect(await controller.deletePlaylist('p1'), isFalse);
      expect(store.saves, hasLength(3));
    });

    test('加入与移出歌单，重复操作不写盘', () async {
      final store = FakeStore();
      final controller = buildController(store);
      addTearDown(controller.dispose);
      await controller.createPlaylist('通勤', id: 'p1');

      expect(await controller.addToPlaylist('p1', 't1'), isTrue);
      expect(controller.playlistById('p1')?.trackIds, <String>['t1']);
      expect(controller.status, '已加入歌单「通勤」');
      expect(await controller.addToPlaylist('p1', 't1'), isTrue);
      expect(store.saves, hasLength(2));

      expect(await controller.removeFromPlaylist('p1', 't1'), isTrue);
      expect(controller.playlistById('p1')?.trackIds, isEmpty);
      expect(controller.status, '已从歌单「通勤」移除');
      expect(await controller.removeFromPlaylist('p1', 't1'), isTrue);
      expect(store.saves, hasLength(3));
      expect(await controller.removeFromPlaylist('p1', ''), isFalse);
      expect(store.saves, hasLength(3));

      expect(await controller.addToPlaylist('missing', 't1'), isFalse);
      expect(controller.status, '歌单不存在');
    });
  });

  test('clearStatus 清空提示与失败', () async {
    final store = FakeStore()..loadError = MusicFailure.network('离线');
    final controller = buildController(store);
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.failure, isNotNull);

    controller.clearStatus();

    expect(controller.status, isNull);
    expect(controller.failure, isNull);
  });
}