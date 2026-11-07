/// 歌词拉取端口：M1 LibrarySource.lyrics 没有来源参数，这里保留来源位以便 M2/M5 注入。
library;

import '../../domain/domain.dart';

/// 歌词提供方。真实实现由 M1 的 LibrarySource 承担，测试可注入 fixture。
abstract interface class LyricsRepository {
  Future<LyricDocument?> fetch(Track track, {String? source});
}

class LibrarySourceLyricsRepository implements LyricsRepository {
  LibrarySourceLyricsRepository(this.source);

  final LibrarySource source;

  @override
  Future<LyricDocument?> fetch(Track track, {String? source}) {
    // TODO(m1): LibrarySource.lyrics 没有 source 参数；本地音乐来源切换需要 M1 扩展。
    return this.source.lyrics(track);
  }
}

class StaticLyricsRepository implements LyricsRepository {
  StaticLyricsRepository(this.document, {this.failure});

  LyricDocument? document;
  Object? failure;

  @override
  Future<LyricDocument?> fetch(Track track, {String? source}) async {
    final error = failure;
    if (error != null) {
      throw error;
    }
    return document;
  }
}

/// 与 Qt LyricsController::validDocument 对齐的最小校验。
bool isValidLyricDocument(LyricDocument document) {
  if (document.version != LyricDocument.schemaVersion) {
    return false;
  }
  if (document.lines.length > 5000) {
    return false;
  }
  if (document.offset.abs() > LyricDocument.maxOffset) {
    return false;
  }
  return true;
}
