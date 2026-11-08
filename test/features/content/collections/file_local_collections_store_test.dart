import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/content/collections/file_local_collections_store.dart';
import 'package:rhine_music_database/features/content/collections/local_collections.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('rhine_collections_');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  FileLocalCollectionsStore buildStore() =>
      FileLocalCollectionsStore(directory: () async => directory);

  test('文件名为 <provider>.json', () async {
    final store = buildStore();
    expect(
      (await store.fileFor(MusicProvider.siren)).path,
      '${directory.path}/siren.json',
    );
    expect(
      (await store.fileFor(MusicProvider.qq)).path,
      '${directory.path}/qq.json',
    );
  });

  test('目录不存在时会递归创建', () async {
    final nested = Directory('${directory.path}/a/b');
    final store = FileLocalCollectionsStore(directory: () async => nested);

    await store.save(LocalCollections(provider: MusicProvider.siren));

    expect(await nested.exists(), isTrue);
    expect(await (await store.fileFor(MusicProvider.siren)).exists(), isTrue);
  });

  test('保存后读取保留收藏与歌单，且不残留 .tmp', () async {
    final store = buildStore();
    final collections = LocalCollections(
      provider: MusicProvider.siren,
      liked: const <String>['a', 'b'],
      playlists: <LocalPlaylist>[
        LocalPlaylist(
          id: 'p1',
          name: '通勤',
          createdAt: 10,
          trackIds: const <String>['t1'],
        ),
      ],
    );
    await store.save(collections);

    final file = await store.fileFor(MusicProvider.siren);
    expect(await file.exists(), isTrue);
    final leftovers = await directory
        .list()
        .where((entity) => entity.path.endsWith('.tmp'))
        .toList();
    expect(leftovers, isEmpty);

    final loaded = await store.load(MusicProvider.siren);
    expect(loaded, isNotNull);
    expect(loaded!.likedInOrder, <String>['a', 'b']);
    expect(loaded.playlistById('p1')?.trackIds, <String>['t1']);
  });

  test('再次保存整体覆盖旧内容', () async {
    final store = buildStore();
    await store.save(
      LocalCollections(provider: MusicProvider.siren, liked: const <String>['a']),
    );
    await store.save(
      LocalCollections(provider: MusicProvider.siren, liked: const <String>['b']),
    );
    final loaded = await store.load(MusicProvider.siren);
    expect(loaded!.likedInOrder, <String>['b']);
  });

  test('文件不存在返回 null', () async {
    expect(await buildStore().load(MusicProvider.siren), isNull);
  });

  test('损坏 JSON 与来源不匹配返回 null', () async {
    final store = buildStore();
    final file = await store.fileFor(MusicProvider.siren);
    await file.writeAsString('{oops');
    expect(await store.load(MusicProvider.siren), isNull);

    final qq = LocalCollections(
      provider: MusicProvider.qq,
      liked: const <String>['a'],
    );
    await store.save(qq);
    final qqFile = await store.fileFor(MusicProvider.qq);
    await qqFile.copy(file.path);
    expect(await store.load(MusicProvider.siren), isNull);
  });
}