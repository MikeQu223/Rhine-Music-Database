/// 歌词状态机：拉取、来源、缓存、逐句/双行同步与偏移。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/json.dart';
import '../../domain/domain.dart';
import '../playback/preferences_store.dart';
import 'lyrics_repository.dart';

enum LyricsStatus {
  idle('idle'),
  loading('loading'),
  ready('ready'),
  plain('plain'),
  empty('empty'),
  error('error');

  const LyricsStatus(this.wire);

  final String wire;
}

class LyricsController extends ChangeNotifier {
  LyricsController({
    LyricsRepository? repository,
    PreferencesStore? preferences,
  })  : _repository = repository,
        _preferences = preferences {
    _restoreGlobalOffset();
    _restoreCache();
  }

  static const int cacheLimit = 12;
  static const int cacheMaxCharacters = 240000;
  static const String cacheStorageKey = 'lyrics-cache';
  static const String globalOffsetKey = 'lyrics-global-offset-ms';
  static const int localSourceLimit = 200;
  static const Set<String> knownSources = <String>{
    'auto',
    'local',
    'netease',
    'qq',
    'kugou',
  };

  final LyricsRepository? _repository;
  final PreferencesStore? _preferences;

  final Map<String, LyricDocument> _cache = <String, LyricDocument>{};
  final Map<String, String> _cacheSources = <String, String>{};
  final Map<String, String> _sources = <String, String>{};
  Future<void> _writeChain = Future<void>.value();

  Track? _track;
  LyricDocument? _document;
  LyricsStatus _status = LyricsStatus.idle;
  String? _errorMessage;
  Duration? _lastPosition;
  int? _activeIndex;
  int _requestId = 0;
  Duration _offset = Duration.zero;
  Duration _globalOffset = Duration.zero;
  bool _offsetAdjusted = false;
  bool _disposed = false;

  Track? get track => _track;

  LyricDocument? get document => _document;

  LyricsStatus get status => _status;

  String? get errorMessage => _errorMessage;

  List<LyricLine> get lines =>
      _document?.lines ?? const <LyricLine>[];

  bool get hasTiming => _document?.hasTiming ?? false;

  bool get isLoading => _status == LyricsStatus.loading;

  Duration get offset => _offset;

  Duration get globalOffset => _globalOffset;

  String? get source =>
      _track == null ? null : (_sources[_trackKey(_track!)] ?? 'auto');

  int? get activeIndex => _activeIndex;

  LyricLine? get activeLine {
    final index = _activeIndex;
    final document = _document;
    if (index == null || document == null) {
      return null;
    }
    if (index < 0 || index >= document.lines.length) {
      return null;
    }
    return document.lines[index];
  }

  String get activeText => activeLine?.text ?? '';

  /// 双行歌词的第二行：解析侧已把翻译对齐到主行。
  String get activeTranslation => activeLine?.translation ?? '';

  String get statusMessage {
    switch (_status) {
      case LyricsStatus.loading:
        return '正在读取歌词…';
      case LyricsStatus.plain:
        return '此歌词没有时间信息';
      case LyricsStatus.empty:
        return '暂无歌词 / 纯音乐';
      case LyricsStatus.error:
        return _errorMessage ?? '歌词暂不可用，点击重试';
      case LyricsStatus.ready:
      case LyricsStatus.idle:
        return '';
    }
  }

  String get plainText => _document?.plainText ?? '';

  String trackKeyOf(Track track) => _trackKey(track);

  String? sourceFor(Track track) => _sources[_trackKey(track)] ?? 'auto';

  Future<void> load(Track track, {bool retry = false}) async {
    if (_disposed) {
      return;
    }
    final sameTrack = _track?.key == track.key;
    if (sameTrack && !retry && _status == LyricsStatus.ready) {
      return;
    }
    _track = track;
    _document = null;
    _activeIndex = null;
    _errorMessage = null;
    if (!sameTrack) {
      // Qt: 切歌清空位置并回到全局偏移；同曲重载保留位置与单曲偏移。
      _lastPosition = null;
      _offset = _globalOffset;
      _offsetAdjusted = false;
    }
    // 先占代数：缓存命中也要让更早的在途请求失效。
    final generation = ++_requestId;
    final key = _trackKey(track);
    final desiredSource = _sources[key];
    final cached = retry ? null : _cache[key];
    if (cached != null &&
        _matchesCacheSource(key, cached, desiredSource)) {
      _touchCache(key);
      _accept(cached);
      return;
    }
    _status = LyricsStatus.loading;
    _notify();

    final repository = _repository;
    if (repository == null) {
      _status = LyricsStatus.error;
      _errorMessage = '歌词服务不可用';
      _notify();
      return;
    }
    try {
      final document = await repository.fetch(
        track,
        source: desiredSource,
      );
      if (generation != _requestId || _disposed) {
        return;
      }
      if (document == null || document.isEmpty) {
        _status = LyricsStatus.empty;
        _notify();
        return;
      }
      if (!isValidLyricDocument(document)) {
        _status = LyricsStatus.error;
        _errorMessage = '歌词数据格式不正确';
        _notify();
        return;
      }
      _cachePut(key, document, source: desiredSource);
      _accept(document);
    } catch (error) {
      if (generation != _requestId || _disposed) {
        return;
      }
      final fallback = _cache[key];
      if (fallback != null) {
        // 来源切换/重载失败时保留旧歌词，不预删唯一缓存副本。
        _touchCache(key);
        _accept(fallback);
        return;
      }
      _status = LyricsStatus.error;
      _errorMessage = _messageFor(error);
      _notify();
    }
  }

  Future<void> retry() async {
    final track = _track;
    if (track == null) {
      return;
    }
    await load(track, retry: true);
  }

  Future<void> selectSource(String? source) async {
    final track = _track;
    if (track == null) {
      return;
    }
    if (source != null &&
        source.isNotEmpty &&
        !knownSources.contains(source)) {
      // 与 Qt 一致：只接受 auto/local/netease/qq/kugou。
      return;
    }
    final key = _trackKey(track);
    if (source == null || source.isEmpty || source == 'auto') {
      _sources.remove(key);
    } else {
      _sources[key] = source;
    }
    while (_sources.length > localSourceLimit) {
      _sources.remove(_sources.keys.first);
    }
    // 不预先删除唯一缓存副本：重载失败时仍可回退到旧歌词。
    await load(track, retry: true);
  }

  void sync(Duration position) {
    if (_disposed) {
      return;
    }
    _lastPosition = position;
    final document = _document;
    if (document == null || document.lines.isEmpty) {
      return;
    }
    final index = _indexAt(document, position);
    if (index == _activeIndex) {
      return;
    }
    _activeIndex = index;
    _notify();
  }

  void clear() {
    _requestId++;
    _track = null;
    _document = null;
    _status = LyricsStatus.idle;
    _errorMessage = null;
    _activeIndex = null;
    _lastPosition = null;
    _offset = _globalOffset;
    _offsetAdjusted = false;
    _notify();
  }

  void adjustOffset(Duration delta) {
    _offset = _clampOffset(_offset + delta);
    _offsetAdjusted = true;
    _refreshActiveLine();
    _notify();
  }

  void resetOffset() {
    if (_offset == Duration.zero && !_offsetAdjusted) {
      return;
    }
    _offset = Duration.zero;
    _offsetAdjusted = false;
    _refreshActiveLine();
    _notify();
  }

  Future<void> applyGlobalOffset(
    Duration value, {
    bool markTrackSynced = false,
  }) async {
    final clamped = _clampOffset(value);
    if (clamped == _globalOffset) {
      if (markTrackSynced) {
        _offsetAdjusted = false;
      }
      return;
    }
    _globalOffset = clamped;
    if (!_offsetAdjusted) {
      _offset = clamped;
    }
    if (markTrackSynced) {
      // 提升后本曲偏移就是新的全局基线，不再算“单曲调整”；
      // 否则之后设置页改全局偏移时本曲不会跟随同步。
      _offsetAdjusted = false;
    }
    _refreshActiveLine();
    _notify();
    final preferences = _preferences;
    if (preferences != null) {
      try {
        await preferences.setInt(globalOffsetKey, clamped.inMilliseconds);
      } catch (error) {
        debugPrint('保存歌词全局偏移失败: ' + error.toString());
      }
    }
  }

  /// 点击某句歌词时调用方应 seek 到的绝对位置；文档 offset 与用户偏移都会被扣回。
  Duration? seekPositionForLine(int index) {
    final document = _document;
    if (document == null || index < 0 || index >= document.lines.length) {
      return null;
    }
    final ms = document.lines[index].start.inMilliseconds -
        document.offset.inMilliseconds -
        _offset.inMilliseconds;
    return Duration(milliseconds: ms < 0 ? 0 : ms);
  }

  Duration? seekPositionForActiveLine() {
    final index = _activeIndex;
    if (index == null) {
      return null;
    }
    return seekPositionForLine(index);
  }

  List<String> get cachedKeys =>
      _cache.keys.toList(growable: false);

  void clearCache() {
    _cache.clear();
    _cacheSources.clear();
    unawaited(_persistCache());
  }

  int? _indexAt(LyricDocument document, Duration position) {
    final lines = document.lines;
    // 与 Qt 一致：position + documentOffset + userOffset；
    // seekPositionForLine 是它的逆运算。
    final target = position.inMilliseconds +
        document.offset.inMilliseconds +
        _offset.inMilliseconds;
    var low = 0;
    var high = lines.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (lines[middle].start.inMilliseconds <= target) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    final index = low - 1;
    return index < 0 ? null : index;
  }

  void _refreshActiveLine() {
    final position = _lastPosition;
    final document = _document;
    if (position == null || document == null || document.lines.isEmpty) {
      return;
    }
    _activeIndex = _indexAt(document, position);
  }

  void _accept(LyricDocument document) {
    _document = document;
    _errorMessage = null;
    _status = document.hasTiming ? LyricsStatus.ready : LyricsStatus.plain;
    _activeIndex = null;
    final position = _lastPosition;
    if (position != null) {
      _refreshActiveLine();
    }
    _notify();
  }

  void _cachePut(String key, LyricDocument document, {String? source}) {
    _cache.remove(key);
    _cache[key] = document;
    // 记录文档真实来源，而不是请求来源：M1 目前忽略 source 参数，
    // 若把请求的 qq 当成来源会让 netease 文档误命中。
    final provenance =
        document.source.isNotEmpty ? document.source : (source ?? '');
    if (provenance.isEmpty || provenance == 'auto') {
      _cacheSources.remove(key);
    } else {
      _cacheSources[key] = provenance;
    }
    while (_cache.length > cacheLimit) {
      final oldest = _cache.keys.first;
      _cache.remove(oldest);
      _cacheSources.remove(oldest);
    }
    unawaited(_persistCache());
  }

  bool _matchesCacheSource(
    String key,
    LyricDocument document,
    String? desired,
  ) {
    if (desired == null || desired.isEmpty || desired == 'auto') {
      return true;
    }
    final cached = _cacheSources[key];
    if (cached != null && cached.isNotEmpty) {
      return cached == desired;
    }
    return document.source == desired;
  }

  void _touchCache(String key) {
    final document = _cache.remove(key);
    if (document != null) {
      _cache[key] = document;
      unawaited(_persistCache());
    }
  }

  void _restoreCache() {
    final preferences = _preferences;
    if (preferences == null) {
      return;
    }
    final raw = preferences.getString(cacheStorageKey);
    if (raw == null || raw.isEmpty) {
      return;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (error) {
      debugPrint('读取歌词缓存失败: ' + error.toString());
      return;
    }
    if (decoded is! List) {
      return;
    }
    for (final entry in decoded) {
      final map = asJsonMap(entry);
      if (map == null) {
        continue;
      }
      final key = asString(map['key']);
      if (key.isEmpty) {
        continue;
      }
      final document = LyricDocument.fromJson(map['document']);
      if (document.isEmpty || !isValidLyricDocument(document)) {
        continue;
      }
      _cache.remove(key);
      _cache[key] = document;
      // 旧缓存可能把请求源误存为文档源；恢复时以文档真实来源为准，
      // 与 _cachePut 的写入口径保持一致。
      final source = asString(map['source']);
      final provenance =
          document.source.isNotEmpty ? document.source : source;
      if (provenance.isEmpty || provenance == 'auto') {
        _cacheSources.remove(key);
      } else {
        _cacheSources[key] = provenance;
      }
      if (_cache.length > cacheLimit) {
        final oldest = _cache.keys.first;
        _cache.remove(oldest);
        _cacheSources.remove(oldest);
      }
    }
  }

  Future<void> _persistCache() {
    final preferences = _preferences;
    if (preferences == null) {
      return Future<void>.value();
    }
    final entries = _cache.entries
        .map((entry) => <String, Object?>{
              'key': entry.key,
              'source': _cacheSources[entry.key] ?? '',
              'document': entry.value.toJson(),
            })
        .toList(growable: true);
    var trimmed = entries;
    var encoded = jsonEncode(trimmed);
    // _cache 是 oldest→newest，裁剪时必须丢最旧，保留最新歌词。
    while (encoded.length > cacheMaxCharacters && trimmed.length > 1) {
      trimmed = trimmed.sublist(1);
      encoded = jsonEncode(trimmed);
    }
    if (encoded.length > cacheMaxCharacters) {
      trimmed = <Map<String, Object?>>[];
      encoded = '[]';
    }
    final payload = encoded;
    _writeChain = _writeChain.then((_) async {
      try {
        await preferences.setString(cacheStorageKey, payload);
      } catch (error) {
        debugPrint('写入歌词缓存失败: ' + error.toString());
      }
    });
    return _writeChain;
  }

  void _restoreGlobalOffset() {
    final preferences = _preferences;
    if (preferences == null) {
      return;
    }
    var raw = preferences.getInt(globalOffsetKey);
    if (raw == null) {
      // Qt 以字符串写入 QString::number，读取时兼容旧偏好。
      final text = preferences.getString(globalOffsetKey);
      final parsed = double.tryParse(text ?? '');
      raw = parsed == null || !parsed.isFinite ? null : parsed.round();
    }
    _globalOffset = _clampOffset(Duration(milliseconds: raw ?? 0));
    _offset = _globalOffset;
  }

  Duration _clampOffset(Duration value) {
    if (value < -LyricDocument.maxOffset) {
      return -LyricDocument.maxOffset;
    }
    if (value > LyricDocument.maxOffset) {
      return LyricDocument.maxOffset;
    }
    return value;
  }

  String _messageFor(Object error) {
    if (error is MusicFailure && error.message.trim().isNotEmpty) {
      return error.message;
    }
    return '歌词暂不可用，点击重试';
  }

  String _trackKey(Track track) => track.provider + ':' + track.id;

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _requestId++;
    super.dispose();
  }
}
