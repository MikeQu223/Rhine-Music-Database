/// 文件后端 JSON LRU 缓存：实现既有 [JsonCacheStore] 契约。
///
/// 数据只写入调用方给定的 cache 根目录（通常来自
/// `PlatformCachePaths.cacheSubdirectory`）；索引为单个 `cache.json`，
/// 写入使用临时文件 + rename，键不会拼接为文件路径。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../../data/cache_store.dart';

class _FileCacheEntry {
  const _FileCacheEntry({
    required this.value,
    required this.expiresAt,
    required this.usedAt,
    required this.bytes,
  });

  final Object? value;
  final DateTime expiresAt;
  final DateTime usedAt;
  final int bytes;

  _FileCacheEntry withUsedAt(DateTime value) => _FileCacheEntry(
        value: this.value,
        expiresAt: expiresAt,
        usedAt: value,
        bytes: bytes,
      );
}

/// 文件 LRU 缓存；容量、TTL、统计与日志语义对齐 [MemoryJsonCacheStore]。
/// 只缓存可重建的公开数据；账号、令牌与主题等敏感/偏好数据不得写入这里。
class FileJsonCacheStore implements JsonCacheStore {
  FileJsonCacheStore(
    this.root, {
    this.maxEntries = 256,
    this.maxBytes = 8 * 1024 * 1024,
    DateTime Function()? clock,
    void Function(String message)? log,
  })  : _clock = clock ?? DateTime.now,
        _log = log;

  final Directory root;
  final int maxEntries;
  final int maxBytes;
  final DateTime Function() _clock;
  final void Function(String message)? _log;

  final LinkedHashMap<String, _FileCacheEntry> _entries =
      LinkedHashMap<String, _FileCacheEntry>();
  final List<String> _logLines = <String>[];
  int _hits = 0;
  int _misses = 0;
  int _evictions = 0;
  int _bytes = 0;
  bool _loaded = false;
  Future<void> _tail = Future<void>.value();

  static const String indexFileName = 'cache.json';

  /// DateTime 支持的毫秒时间戳范围是 ±8640000000000000；越界会抛错。
  static const int _maxEpochMilliseconds = 8640000000000000;
  static final RegExp _controlPattern = RegExp(r'[\x00-\x1F\x7F]');

  File get _file => File(_join(root.path, indexFileName));

  @override
  JsonCacheStats get stats => JsonCacheStats(
        hits: _hits,
        misses: _misses,
        entries: _entries.length,
        evictions: _evictions,
        bytes: _bytes,
      );

  @override
  List<String> get log => List<String>.unmodifiable(_logLines);

  @override
  Future<Object?> get(String key) => _serialize(() async {
        await _ensureLoaded();
        if (!_isValidKey(key)) {
          _misses++;
          _record('cache.bad-key');
          return null;
        }
        final entry = _entries.remove(key);
        if (entry == null) {
          _misses++;
          _record('cache.miss ' + _display(key));
          return null;
        }
        final now = _clock();
        if (!entry.expiresAt.isAfter(now)) {
          _bytes -= entry.bytes;
          _misses++;
          _evictions++;
          _record('cache.expired ' + _display(key));
          await _persist();
          return null;
        }
        _entries[key] = entry.withUsedAt(now);
        _hits++;
        _record('cache.hit ' + _display(key));
        return entry.value;
      });

  @override
  Future<void> put(
    String key,
    Object? value, {
    Duration ttl = const Duration(minutes: 15),
  }) =>
      _serialize(() async {
        await _ensureLoaded();
        if (!_isValidKey(key)) {
          _record('cache.bad-key');
          return;
        }
        final size = utf8.encode(jsonEncode(value)).length;
        if (size > maxBytes) {
          _record('cache.too-large ' + _display(key));
          return;
        }
        final previous = _entries.remove(key);
        if (previous != null) {
          _bytes -= previous.bytes;
        }
        final now = _clock();
        _entries[key] = _FileCacheEntry(
          value: value,
          expiresAt: now.add(ttl),
          usedAt: now,
          bytes: size,
        );
        _bytes += size;
        final evicted = _trim(now);
        _evictions += evicted;
        _record('cache.put ' + _display(key));
        await _persist();
      });

  @override
  Future<void> remove(String key) => _serialize(() async {
        await _ensureLoaded();
        if (!_isValidKey(key)) {
          _record('cache.bad-key');
          return;
        }
        final removed = _entries.remove(key);
        if (removed == null) {
          return;
        }
        _bytes -= removed.bytes;
        _record('cache.remove ' + _display(key));
        await _persist();
      });

  @override
  Future<void> clear() => _serialize(() async {
        await _ensureLoaded();
        _entries.clear();
        _bytes = 0;
        _record('cache.clear');
        await _deleteOwnFiles();
      });

  /// 丢弃内存镜像并从磁盘重新加载；缓存目录被外部清理后调用。
  Future<void> reset() => _serialize(() async {
        _entries.clear();
        _bytes = 0;
        _loaded = false;
      });

  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) {
      return;
    }
    final file = _file;
    if (!await file.exists()) {
      _loaded = true;
      return;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, Object?> || decoded['version'] != 1) {
        throw const FormatException('cache index version');
      }
      final entries = decoded['entries'];
      if (entries is! Map<String, Object?>) {
        throw const FormatException('cache index entries');
      }
      final loaded = <MapEntry<String, _FileCacheEntry>>[];
      var invalid = 0;
      for (final entry in entries.entries) {
        if (!_isValidKey(entry.key)) {
          invalid++;
          continue;
        }
        final value = entry.value;
        if (value is! Map<String, Object?>) {
          invalid++;
          continue;
        }
        final expiresAt = value['expiresAt'];
        final usedAt = value['usedAt'];
        final bytes = value['bytes'];
        if (expiresAt is! int ||
            usedAt is! int ||
            bytes is! int ||
            bytes < 0 ||
            !_isValidEpoch(expiresAt) ||
            !_isValidEpoch(usedAt)) {
          invalid++;
          continue;
        }
        loaded.add(MapEntry<String, _FileCacheEntry>(
          entry.key,
          _FileCacheEntry(
            value: value['value'],
            expiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt),
            usedAt: DateTime.fromMillisecondsSinceEpoch(usedAt),
            bytes: bytes,
          ),
        ));
      }
      loaded.sort((left, right) {
        final byUsed = left.value.usedAt.compareTo(right.value.usedAt);
        return byUsed != 0 ? byUsed : left.key.compareTo(right.key);
      });
      final now = _clock();
      for (final item in loaded) {
        if (!item.value.expiresAt.isAfter(now)) {
          _evictions++;
          continue;
        }
        _entries[item.key] = item.value;
        _bytes += item.value.bytes;
      }
      _evictions += invalid;
      if (invalid > 0) {
        _record('cache.index-invalid ' + invalid.toString());
      }
      final pruned = _trim(now);
      if (pruned > 0) {
        _evictions += pruned;
        _record('cache.index-pruned ' + pruned.toString());
      }
      if (_evictions > 0) {
        await _persist();
      }
      _loaded = true;
    } on FormatException {
      await _quarantine();
      _loaded = true;
    } on FileSystemException catch (error) {
      _record('cache.read-failed ' + (error.osError?.errorCode.toString() ?? 'io'));
      _loaded = true;
    }
  }

  int _trim(DateTime now) {
    var evicted = 0;
    final expired = _entries.entries
        .where((entry) => !entry.value.expiresAt.isAfter(now))
        .map((entry) => entry.key)
        .toList();
    for (final key in expired) {
      final entry = _entries.remove(key);
      if (entry != null) {
        _bytes -= entry.bytes;
        evicted++;
      }
    }
    while ((_entries.length > maxEntries || _bytes > maxBytes) && _entries.isNotEmpty) {
      final key = _entries.keys.first;
      final entry = _entries.remove(key);
      if (entry != null) {
        _bytes -= entry.bytes;
        evicted++;
      }
    }
    return evicted;
  }

  Future<void> _persist() async {
    final file = _file;
    try {
      await root.create(recursive: true);
      final temporary = File(file.path + '.tmp');
      await temporary.writeAsString(jsonEncode(_toJson()), flush: true);
      try {
        await temporary.rename(file.path);
      } on FileSystemException {
        if (await file.exists()) {
          await file.delete();
        }
        await temporary.rename(file.path);
      }
    } on FileSystemException catch (error) {
      _record('cache.persist-failed ' + (error.osError?.errorCode.toString() ?? 'io'));
    }
  }

  Map<String, Object?> _toJson() => <String, Object?>{
        'version': 1,
        'entries': <String, Object?>{
          for (final entry in _entries.entries)
            entry.key: <String, Object?>{
              'value': entry.value.value,
              'expiresAt': entry.value.expiresAt.millisecondsSinceEpoch,
              'usedAt': entry.value.usedAt.millisecondsSinceEpoch,
              'bytes': entry.value.bytes,
            },
        },
      };

  Future<void> _quarantine() async {
    _entries.clear();
    _bytes = 0;
    _record('cache.corrupt');
    final file = _file;
    try {
      if (await file.exists()) {
        await file.rename(
          file.path + '.corrupt-' + _clock().microsecondsSinceEpoch.toString(),
        );
      }
    } on FileSystemException {
      try {
        await file.delete();
      } on FileSystemException {
        // 损坏索引无法清理时也不能让读取崩溃。
      }
    }
  }

  Future<void> _deleteOwnFiles() async {
    if (!await root.exists()) {
      return;
    }
    await for (final entity in root.list(followLinks: false)) {
      final name = entity.path.substring(entity.path.lastIndexOf(Platform.pathSeparator) + 1);
      if (name != indexFileName &&
          name != indexFileName + '.tmp' &&
          !name.startsWith(indexFileName + '.corrupt-')) {
        continue;
      }
      try {
        await entity.delete();
      } on FileSystemException {
        _record('cache.clear-failed');
      }
    }
  }

  void _record(String message) {
    _logLines.add(message);
    if (_logLines.length > 200) {
      _logLines.removeRange(0, _logLines.length - 200);
    }
    final sink = _log;
    if (sink != null) {
      try {
        sink(message);
      } catch (_) {
        // 日志接收方失败不能影响缓存主流程。
      }
    }
  }

  static bool _isValidKey(String key) => key.isNotEmpty && key.length <= 1024;

  static bool _isValidEpoch(int milliseconds) =>
      milliseconds >= -_maxEpochMilliseconds && milliseconds <= _maxEpochMilliseconds;

  static String _display(String key) {
    final safe = key.replaceAll(_controlPattern, '?');
    return safe.length <= 120 ? safe : safe.substring(0, 120) + '...';
  }

  static String _join(String base, String name) =>
      base.endsWith(Platform.pathSeparator)
          ? base + name
          : base + Platform.pathSeparator + name;
}
