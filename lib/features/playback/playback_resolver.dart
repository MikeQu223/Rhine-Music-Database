/// 播放地址解析端口：补齐 M1 LibrarySource.playback 缺失的 alternative/preview。
///
/// M1 的 LibrarySource.playback(track, {quality}) 无法表达 Qt 的
/// {track, quality, alternative} 与 QQ 试听的 preview operation，
/// 因此 M4 在此定义端口，Adapter 只调用 M1 现有方法；等 M1 扩参后替换。
library;

import '../../domain/domain.dart';

abstract interface class PlaybackResolver {
  Future<PlaybackSource?> resolve(
    Track track, {
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  });
}

/// 基于 M1 LibrarySource 的适配器。
class LibrarySourcePlaybackResolver implements PlaybackResolver {
  LibrarySourcePlaybackResolver(this.source);

  final LibrarySource source;

  @override
  Future<PlaybackSource?> resolve(
    Track track, {
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  }) {
    // TODO(m1): M1 的 playback 没有 alternative / preview 参数。
    // QQ 试听必须走 preview operation，替代音源必须透传 alternative，
    // 否则 M4 只能用正式音源并把试听状态判为未知。
    return source.playback(track, quality: quality);
  }
}

/// 固定返回一个地址的解析器，供设置页「测试音源」等场景使用。
class StaticPlaybackResolver implements PlaybackResolver {
  const StaticPlaybackResolver(this.source);

  final PlaybackSource? source;

  @override
  Future<PlaybackSource?> resolve(
    Track track, {
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  }) async =>
      source;
}
