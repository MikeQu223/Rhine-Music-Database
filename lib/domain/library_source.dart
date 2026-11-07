/// 资料库来源抽象；本地音乐首版只有不可达的空实现（计划 §3.9）。
library;

import '../models/library_item.dart';
import '../models/lyrics.dart';
import '../models/page_result.dart';
import '../models/playback_source.dart';
import '../provider.dart';
import 'music_failure.dart';

/// 本地文件探测与权限申请的唯一入口；首版永远不应该被调用。
abstract class LocalFileProbe {
  void scanLibrary();

  void requestPermissions();
}

class DisabledLocalFileProbe implements LocalFileProbe {
  const DisabledLocalFileProbe();

  @override
  void scanLibrary() => throw StateError('本地音乐在首版不可用');

  @override
  void requestPermissions() => throw StateError('本地音乐在首版不可用');
}

abstract class LibrarySource {
  MusicProvider get provider;

  bool get requiresLogin;

  bool get supportsSearch;

  bool get supportsPlayback;

  Future<void> initialize();

  Future<PageResult<MediaItem>> search(
    String query, {
    MediaKind kind = MediaKind.song,
    int offset = 0,
  });

  Future<MediaItem?> detail(MediaItem item);

  Future<Track?> track(String id);

  Future<PlaybackSource?> playback(Track track, {AudioQuality quality = AudioQuality.defaultQuality});

  Future<LyricDocument?> lyrics(Track track);

  Future<void> dispose();
}

/// 首版禁用：不扫描文件、不申请权限、不建立任何目录监听。
class LocalLibrarySource implements LibrarySource {
  LocalLibrarySource({this.probe = const DisabledLocalFileProbe()});

  final LocalFileProbe probe;

  @override
  MusicProvider get provider => MusicProvider.local;

  @override
  bool get requiresLogin => false;

  @override
  bool get supportsSearch => false;

  @override
  bool get supportsPlayback => false;

  @override
  Future<void> initialize() async {
    // 计划 §3.9：首版不可达，初始化不接触文件系统或权限。
  }

  @override
  Future<PageResult<MediaItem>> search(
    String query, {
    MediaKind kind = MediaKind.song,
    int offset = 0,
  }) async =>
      throw MusicFailure.unsupported('当前版本不支持本地音乐');

  @override
  Future<MediaItem?> detail(MediaItem item) async =>
      throw MusicFailure.unsupported('当前版本不支持本地音乐');

  @override
  Future<Track?> track(String id) async =>
      throw MusicFailure.unsupported('当前版本不支持本地音乐');

  @override
  Future<PlaybackSource?> playback(Track track, {AudioQuality quality = AudioQuality.defaultQuality}) async =>
      throw MusicFailure.unsupported('当前版本不支持本地音乐');

  @override
  Future<LyricDocument?> lyrics(Track track) async =>
      throw MusicFailure.unsupported('当前版本不支持本地音乐');

  @override
  Future<void> dispose() async {}
}
