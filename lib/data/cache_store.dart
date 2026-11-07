/// 通用 JSON LRU 缓存：用于歌词/详情等可重建数据，不缓存账号与主题。
library;

import 'dart:collection';
import 'dart:convert';

class JsonCacheStats {
  const JsonCacheStats({
    this.hits = 0,
    this.misses = 0,
    this.entries = 0,
    this.evictions = 0,
    this.bytes = 0,
  });

  final int hits;
  final int misses;
  final int entries;
  final int evictions;
  final int bytes;
}

class _CacheEntry {
  _CacheEntry(this.value, this.expiresAt, this.bytes);

  final Object? value;
  final DateTime expiresAt;
  final int bytes;
}

abstract class JsonCacheStore {
  Future<Object?> get(String key);

  Future<void> put(String key, Object? value, {Duration ttl = const Duration(minutes: 15)});

  Future<void> remove(String key);

  Future<void> clear();

  JsonCacheStats get stats;

  List<String> get log;
}

/// 内存 LRU；宿主可在后续里程碑换成磁盘实现，接口保持不变。
class MemoryJsonCacheStore implements JsonCacheStore {
  MemoryJsonCacheStore({
    this.maxEntries = 256,
    this.maxBytes = 8 * 1024 * 1024,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final int maxEntries;
  final int maxBytes;
  final DateTime Function() _clock;
  final LinkedHashMap<String, _CacheEntry> _entries = LinkedHashMap<String, _CacheEntry>();
  final List<String> _log = <String>[];

  int _hits = 0;
  int _misses = 0;
  int _evictions = 0;
  int _bytes = 0;

  @override
  JsonCacheStats get stats => JsonCacheStats(
        hits: _hits,
        misses: _misses,
        entries: _entries.length,
        evictions: _evictions,
        bytes: _bytes,
      );

  @override
  List<String> get log => List<String>.unmodifiable(_log);

  @override
  Future<Object?> get(String key) async {
    final entry = _entries.remove(key);
    if (entry == null) {
      _misses++;
      return null;
    }
    if (!entry.expiresAt.isAfter(_clock())) {
      _bytes -= entry.bytes;
      _misses++;
      _evictions++;
      _record('cache.expired ' + key);
      return null;
    }
    _entries[key] = entry;
    _hits++;
    _record('cache.hit ' + key);
    return entry.value;
  }

  @override
  Future<void> put(String key, Object? value, {Duration ttl = const Duration(minutes: 15)}) async {
    final size = utf8.encode(jsonEncode(value)).length;
    if (size > maxBytes) {
      _record('cache.too-large ' + key);
      return;
    }
    final previous = _entries.remove(key);
    if (previous != null) {
      _bytes -= previous.bytes;
    }
    _entries[key] = _CacheEntry(value, _clock().add(ttl), size);
    _bytes += size;
    _evictions += _trim();
    _record('cache.put ' + key);
  }

  void _record(String entry) {
    _log.add(entry);
    if (_log.length > 200) {
      _log.removeRange(0, _log.length - 200);
    }
  }

  int _trim() {
    var evicted = 0;
    final now = _clock();
    final expired = _entries.entries
        .where((entry) => !entry.value.expiresAt.isAfter(now))
        .map((entry) => entry.key)
        .toList();
    for (final key in expired) {
      final entry = _entries.remove(key)!;
      _bytes -= entry.bytes;
      evicted++;
    }
    while ((_entries.length > maxEntries || _bytes > maxBytes) && _entries.isNotEmpty) {
      final key = _entries.keys.first;
      final entry = _entries.remove(key)!;
      _bytes -= entry.bytes;
      evicted++;
    }
    return evicted;
  }

  @override
  Future<void> remove(String key) async {
    final entry = _entries.remove(key);
    if (entry != null) {
      _bytes -= entry.bytes;
    }
  }

  @override
  Future<void> clear() async {
    _entries.clear();
    _bytes = 0;
    _record('cache.clear');
  }
}
