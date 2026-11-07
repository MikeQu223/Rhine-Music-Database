/// 队列依赖的最小端口：批量取歌。
///
/// Qt 的 loadQueue 走 songs operation 一次补 100 首；M1 的 LibrarySource 只有
/// 单条 track(id)，因此这里定义批量端口，等 M1 提供批量接口后替换适配器。
library;

import '../../domain/domain.dart';

/// 批量取歌端口；返回顺序不限，缺失歌曲直接跳过（Qt 同样不留占位）。
abstract interface class QueueTrackFetcher {
  Future<List<Track>> fetchTracks(
    List<String> ids, {
    MusicProvider provider = MusicProvider.netease,
  });
}

/// 函数式适配器：测试与上层桥接都用它包一层。
class CallbackQueueTrackFetcher implements QueueTrackFetcher {
  const CallbackQueueTrackFetcher(this._fetch);

  final Future<List<Track>> Function(List<String> ids, MusicProvider provider) _fetch;

  @override
  Future<List<Track>> fetchTracks(
    List<String> ids, {
    MusicProvider provider = MusicProvider.netease,
  }) =>
      _fetch(ids, provider);
}

/// 把 M1 单条查询包成批量接口：顺序请求，任一失败即抛出，与 Qt 的「整批中止」一致。
///
/// TODO(m1): LibrarySource 提供批量 songs 接口后删掉该适配器。
class LibrarySourceTrackFetcher implements QueueTrackFetcher {
  const LibrarySourceTrackFetcher(this.source);

  final LibrarySource source;

  @override
  Future<List<Track>> fetchTracks(
    List<String> ids, {
    MusicProvider provider = MusicProvider.netease,
  }) async {
    final result = <Track>[];
    for (final id in ids) {
      final track = await source.track(id);
      if (track == null || !track.isSong || track.id.isEmpty) {
        continue;
      }
      if (track.provider != provider.wire) {
        continue;
      }
      result.add(track);
    }
    return result;
  }
}
