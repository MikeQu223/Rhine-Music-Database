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

  final LyricsRepository? _repository;
  final PreferencesStore? _preferences;

  final Map<String, LyricDocument> _cache = <String, LyricDocument>{};
  final Map<String, String> _sources = <String, String>{};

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

  String? get source => _track == null ? null : _sources[_trackKey(_track!)];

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

  String? sourceFor(Track track) => _sources[_trackKey(track)];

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
    _lastPosition = null;
    _errorMessage = null;
    if (!sameTrack || !retry) {
      _offset = _globalOffset;
      _offsetAdjusted = false;
    }
    // 先占代数：缓存命中也要让更早的在途请求失效。
    final generation = ++_requestId;
    final cached = retry ? null : _cache[_trackKey(track)];
    if (cached != null) {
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
        source: _sources[_trackKey(track)],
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
      _cachePut(_trackKey(track), document);
      _accept(document);
    } catch (error) {
      if (generation != _requestId || _disposed) {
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
    _cache.remove(_trackKey(track));
    await load(track, retry: true);
  }

  Future<void> selectSource(String? source) async {
    final track = _track;
    if (track == null) {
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
    _cache.remove(key);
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

  Future<void> applyGlobalOffset(Duration value) async {
    final clamped = _clampOffset(value);
    if (clamped == _globalOffset) {
      return;
    }
    _globalOffset = clamped;
    if (!_offsetAdjusted) {
      _offset = clamped;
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
    unawaited(_persistCache());
  }

  int? _indexAt(LyricDocument document, Duration position) {
    final lines = document.lines;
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

  void _cachePut(String key, LyricDocument document) {
    _cache.remove(key);
    _cache[key] = document;
    while (_cache.length > cacheLimit) {
      _cache.remove(_cache.keys.first);
    }
    unawaited(_persistCache());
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
      _cache[key] = document;
      if (_cache.length >= cacheLimit) {
        break;
      }
    }
  }

  Future<void> _persistCache() async {
    final preferences = _preferences;
    if (preferences == null) {
      return;
    }
    var entries = _cache.entries
        .map((entry) => <String, Object?>{
              'key': entry.key,
              'document': entry.value.toJson(),
            })
        .toList(growable: false);
    var encoded = jsonEncode(entries);
    while (encoded.length > cacheMaxCharacters && entries.isNotEmpty) {
      entries = entries.sublist(0, entries.length - 1);
      encoded = jsonEncode(entries);
    }
    try {
      await preferences.setString(cacheStorageKey, encoded);
    } catch (error) {
      debugPrint('写入歌词缓存失败: ' + error.toString());
    }
  }

  void _restoreGlobalOffset() {
    final preferences = _preferences;
    final raw = preferences?.getInt(globalOffsetKey) ?? 0;
    _globalOffset = _clampOffset(Duration(milliseconds: raw));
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
    if (error is MusicFailure) {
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
