/// 歌词仓储。
library;

import '../models/library_item.dart';
import '../models/lyrics.dart';

abstract class LyricsRepository {
  Future<LyricDocument> lyrics(Track track);
}
