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

  /// 写盘前确保目录存在（Qt 端同样在保存前 mkpath）。
  Future<File> _prepare(MusicProvider provider) async {
    final dir = await directory();
    await dir.create(recursive: true);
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
    final file = await _prepare(collections.provider);
    // 唯一临时名，避免并发写共用同一个 .tmp。
    final temp = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      await temp.writeAsString(codec.encode(collections), flush: true);
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) {
        await temp.delete();
      }
      rethrow;
    }
  }
}
