/// 文件版本地收藏存储：<dir>/<provider>.json，与 Qt 的文件名和结构一致。
library;

import 'dart:io';

import '../../../domain/domain.dart';
import 'local_collections.dart';
import 'local_collections_codec.dart';
import 'local_collections_store.dart';

class FileLocalCollectionsStore implements LocalCollectionsStore {
  FileLocalCollectionsStore({
    required this.directory,
    this.codec = const LocalCollectionsCodec(),
  });

  /// 收藏文件所在目录；由宿主注入，避免模块自己决定应用数据路径。
  final Future<Directory> Function() directory;
  final LocalCollectionsCodec codec;

  Future<File> fileFor(MusicProvider provider) async {
    final dir = await directory();
    return File('${dir.path}/${provider.wire}.json');
  }

  @override
  Future<LocalCollections?> load(MusicProvider provider) async {
    final file = await fileFor(provider);
    if (!await file.exists()) {
      return null;
    }
    final payload = await file.readAsString();
    return codec.decode(payload, expectedProvider: provider);
  }

  @override
  Future<void> save(LocalCollections collections) async {
    final file = await fileFor(collections.provider);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(codec.encode(collections), flush: true);
    try {
      await temp.rename(file.path);
    } on FileSystemException {
      // Windows 上目标存在时 rename 会失败，退回“先删后改名”。
      if (await file.exists()) {
        await file.delete();
      }
      await temp.rename(file.path);
    }
  }
}