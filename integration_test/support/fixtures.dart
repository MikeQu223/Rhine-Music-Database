/// 集成测试共用的可替换端口与固定数据。
///
/// 这里只依赖生产代码的公开抽象，不触碰 app 组合根、平台通道或网络。
/// 所有 URL 都指向 example.com，避免测试意外命中真实 CDN。
library;

import 'dart:async';

import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/content/collections/collections.dart';
import 'package:rhine_music_database/features/lyrics/lyrics.dart';
import 'package:rhine_music_database/features/playback/playback.dart';
import 'package:rhine_music_database/features/search/search.dart';
import 'package:rhine_music_database/features/settings/settings.dart';

/// 一次检索请求的完整形状，供断言平台/类型/关键词/分页。
class FixtureSearchRequest {
  const FixtureSearchRequest({
    required this.provider,
    required this.kind,
    required this.query,
    required this.offset,
  });

  final MusicProvider provider;
  final MediaKind kind;
  final String query;
  final int offset;

  @override
  String toString() =>
      'FixtureSearchRequest(provider: ${provider.wire}, kind: ${kind.wire}, '
      'query: $query, offset: $offset)';
}

typedef FixtureSearchHandler = Future<PageResult<MediaItem>> Function(
  FixtureSearchRequest request,
);

/// 检索网关替身：记录每次请求，再交给用例提供的纯函数。
class FixtureSearchGateway implements SearchGateway {
  FixtureSearchGateway(this.handler);

  final FixtureSearchHandler handler;
  final List<FixtureSearchRequest> requests = <FixtureSearchRequest>[];

  @override
  Future<PageResult<MediaItem>> search({
    required MusicProvider provider,
    required MediaKind kind,
    required String query,
    int offset = 0,
  }) {
    final request = FixtureSearchRequest(
      provider: provider,
      kind: kind,
      query: query,
      offset: offset,
    );
    requests.add(request);
    return handler(request);
  }
}

/// 固定分页结果。
PageResult<MediaItem> fixturePage(
  List<MediaItem> items, {
  bool more = false,
}) {
  return PageResult<MediaItem>(
    items: List<MediaItem>.unmodifiable(items),
    total: items.length,
    rawCount: items.length,
    more: more,
  );
}

/// 构造一首只存在于 fixture 的歌曲。
Track fixtureTrack({
  String id = 'siren-1',
  MusicProvider provider = MusicProvider.siren,
  String title = '月光',
  String artist = '塞壬唱片',
  Duration duration = const Duration(minutes: 3),
}) {
  return Track(
    provider: provider.wire,
    id: id,
    title: title,
    artist: artist,
    album: 'Fixture 专辑',
    duration: duration,
    extra: <String, Object?>{'mediaId': 'fixture-$id'},
  );
}

/// 三行逐行歌词；第二行带翻译，便于断言同步与翻译展示。
LyricDocument fixtureLyrics({String source = 'local'}) {
  return LyricDocument(
    source: source,
    timing: LyricsTiming.line,
    lines: const <LyricLine>[
      LyricLine(start: Duration.zero, text: '第一句'),
      LyricLine(
        start: Duration(seconds: 5),
        text: '第二句',
        translation: 'second line',
      ),
      LyricLine(start: Duration(seconds: 10), text: '第三句'),
    ],
  );
}

/// 音频引擎替身：只记录请求并允许测试手动推送播放器快照。
class FixtureAudioEngine implements AudioEngine {
  final StreamController<AudioEngineStatus> _statuses =
      StreamController<AudioEngineStatus>.broadcast();
  final List<AudioRequest> loads = <AudioRequest>[];
  final List<Duration> seeks = <Duration>[];
  int playCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;
  bool loadFailure = false;
  bool _disposed = false;

  @override
  Stream<AudioEngineStatus> get statusStream => _statuses.stream;

  @override
  Future<void> load(AudioRequest request) async {
    loads.add(request);
    if (loadFailure) {
      throw StateError('fixture audio load failure');
    }
  }

  @override
  Future<void> play() async {
    playCalls += 1;
  }

  @override
  Future<void> pause() async {
    pauseCalls += 1;
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }

  @override
  Future<void> stop() async {
    stopCalls += 1;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await _statuses.close();
  }

  /// 把播放器状态送进 [PlaybackController] 的订阅流。
  void emit(AudioEngineStatus status) {
    if (_disposed || _statuses.isClosed) {
      return;
    }
    _statuses.add(status);
  }
}

/// 播放解析替身：默认返回一个 example.com 地址，绝不访问网络。
class FixturePlaybackResolver implements PlaybackResolver {
  FixturePlaybackResolver({PlaybackSource? source})
      : source = source ??
            const PlaybackSource(
              url: 'https://cdn.example.com/fixture.mp3',
              bitRate: 320000,
              extension: 'mp3',
            );

  final PlaybackSource? source;
  final List<Track> resolved = <Track>[];
  Object? failure;

  @override
  Future<PlaybackSource?> resolve(
    Track track, {
    required AudioQuality quality,
    bool alternative = false,
    bool preview = false,
  }) async {
    resolved.add(track);
    final error = failure;
    if (error != null) {
      throw error;
    }
    return source;
  }
}

/// 歌词仓储替身：每次 load 返回固定文档。
class FixtureLyricsRepository implements LyricsRepository {
  FixtureLyricsRepository([LyricDocument? document])
      : document = document ?? fixtureLyrics();

  LyricDocument? document;
  Object? failure;
  final List<String> requestedTrackKeys = <String>[];

  @override
  Future<LyricDocument?> fetch(Track track, {String? source}) async {
    requestedTrackKeys.add(track.key);
    final error = failure;
    if (error != null) {
      throw error;
    }
    return document;
  }
}

/// 收藏存储替身：内存保存，记录保存次数。
class FixtureCollectionsStore implements LocalCollectionsStore {
  LocalCollections? saved;
  int saves = 0;

  @override
  Future<LocalCollections?> load(MusicProvider provider) async => saved;

  @override
  Future<void> save(LocalCollections collections) async {
    saved = collections;
    saves += 1;
  }
}

/// 设置偏好替身：同步内存模型 + 设置控制器要求的异步读接口。
class FixtureSettingsPreferences {
  final MemoryPreferencesStore values = MemoryPreferencesStore();

  Future<String?> read(String key) async => values.getString(key);

  Future<void> write(String key, String value) => values.setString(key, value);
}

/// 设置效果替身：默认全部成功，可让 logout 失败以验证设置页错误可见。
class FixtureSettingsEffects implements SettingsEffects {
  final List<String> applied = <String>[];
  int switchProviderCalls = 0;
  int loginCalls = 0;
  int logoutCalls = 0;
  int cacheClearCalls = 0;
  bool failLogout = false;

  @override
  void applyTheme(String value) => applied.add('theme:$value');

  @override
  void applyMotion(String value) => applied.add('motion:$value');

  @override
  void applyStartupAnimation(String value) =>
      applied.add('startupAnimation:$value');

  @override
  void applyDetailAutoplay(String value) =>
      applied.add('detailAutoplay:$value');

  @override
  void applySinglePlayMode(String value) =>
      applied.add('singlePlayMode:$value');

  @override
  void applyAlternative(String value) => applied.add('alternative:$value');

  @override
  void applyQuality(AudioQuality quality) =>
      applied.add('quality:${quality.wire}');

  @override
  void applyArchiveMask(int strength) => applied.add('archiveMask:$strength');

  @override
  void applyDiscRotation(String value) => applied.add('discRotation:$value');

  @override
  void replayStartupAnimation() => applied.add('replayStartupAnimation');

  @override
  Future<void> clearCache() async {
    cacheClearCalls += 1;
  }

  @override
  Future<void> switchProvider() async {
    switchProviderCalls += 1;
  }

  @override
  Future<void> login() async {
    loginCalls += 1;
  }

  @override
  Future<void> logout() async {
    logoutCalls += 1;
    if (failLogout) {
      throw StateError('fixture logout failure');
    }
  }
}
