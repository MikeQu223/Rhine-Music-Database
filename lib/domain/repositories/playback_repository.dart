/// 播放仓储：播放地址、试听与分页曲目。
library;

import '../models/library_item.dart';
import '../models/page_result.dart';
import '../models/playback_source.dart';
import '../provider.dart';

abstract class PlaybackRepository {
  Future<PlaybackSource> playback(Track track, {AudioQuality quality = AudioQuality.defaultQuality, bool alternative = false});

  Future<PlaybackSource> preview(Track track, {AudioQuality quality = AudioQuality.defaultQuality, bool alternative = false});

  Future<PageResult<Track>> trackPage(MediaItem item, int offset);
}
