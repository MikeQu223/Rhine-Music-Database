/// 面向可重建 JSON 响应的 scoped read-through 缓存。
///
/// 只包裹已审查的 [JsonCacheStore]：LRU、TTL、容量与底层统计仍由 store
/// 负责；本类只增加调用方可见的 typed 读写、同键 load 去重、失效代数与
/// 失败隔离。缓存值必须是可 JSON 编码的公开响应；播放 URL、账号身份、
/// cookie、token 等凭据不得写入。
///
/// [scopeKey] 由调用方提供，必须包含 provider/edition/uid 等隔离维度；
/// 它不参与哈希，而是以长度前缀写入底层 key，因此不同 scope 不会碰撞。
library;

import 'dart:async';

import '../data/cache_store.dart';

/// 一个 scope 内的 typed read-through 缓存。
class ScopedResponseCache {
  ScopedResponseCache(this._store, {void Function(String message)? log})
      : _logSink = log;

  /// 底层 key 的稳定前缀；版本化以便未来键格式变化时自然失效。
  static const String _keyPrefix = 'scoped-response:v1';

  /// 与 [JsonCacheStore] 的文件实现保持一致的上界。
  static const int _maxStorageKeyLength = 1024;

  final JsonCacheStore _store;
  final void Function(String message)? _logSink;

  /// 同 (scope, key) 正在进行的 load；完成后即移除。
  final Map<String, _Flight> _flights = <String, _Flight>{};

  /// clear() 每调用一次同步递增，旧 load 据此拒绝写回。
  int _clearGeneration = 0;

  /// invalidate() 针对单个 key 递增，避免只失效一个 key 时误伤其它在途 load。
  final Map<String, int> _keyGenerations = <String, int>{};

  /// 底层 store 的统计。
  JsonCacheStats get stats => _store.stats;

  /// 底层 store 的日志；本类的失败事件只发送给构造参数 [log]。
  List<String> get log => _store.log;

  /// 读取 [scopeKey] 下 [key] 的缓存；未命中或缓存不可用时调用 [load]。
  ///
  /// - [scopeKey] 必须包含 provider/edition/uid 等隔离维度，不得包含 cookie
  ///   或 token；[key] 是 scope 内的稳定业务键。
  /// - [decode] 收到的是上次 [encode] 的 JSON 值；反序列化失败按 miss 处理。
  /// - 并发相同 (scopeKey, key) 的调用在 key 未超长且首个调用者的 [encode]
  ///   返回非 null 时共享一次 [load]；超长 key 或不可共享结果由各调用者
  ///   独立 [load]。不同 T/decoder 的等待者只复用类型安全的值，否则解码
  ///   共享 JSON，绝不 unsafe cast。
  /// - [load] 抛错会原样传给所有等待者；缓存写失败或日志接收方失败不会
  ///   改变成功结果。
  Future<T> readThrough<T>({
    required String scopeKey,
    required String key,
    required Duration ttl,
    required T Function(Object? json) decode,
    required Object? Function(T value) encode,
    required Future<T> Function() load,
  }) async {
    final storageKey = _storageKey(scopeKey, key);
    if (storageKey.length > _maxStorageKeyLength) {
      // 底层 store 对超长 key 会静默 miss；这里直接绕过缓存，避免把缓存
      // 契约错误变成请求失败。
      _log('scoped-response.key-too-long');
      return Future<T>.sync(load);
    }
    final clearGeneration = _clearGeneration;
    final keyGeneration = _keyGenerations[storageKey] ?? 0;
    final existing = _flights[storageKey];
    if (existing != null) {
      return _join<T>(
        existing,
        storageKey: storageKey,
        ttl: ttl,
        decode: decode,
        encode: encode,
        load: load,
        clearGeneration: clearGeneration,
        keyGeneration: keyGeneration,
      );
    }
    final flight = _Flight();
    _flights[storageKey] = flight;
    unawaited(_populate<T>(
      flight,
      storageKey: storageKey,
      ttl: ttl,
      decode: decode,
      encode: encode,
      load: load,
      clearGeneration: clearGeneration,
      keyGeneration: keyGeneration,
    ));
    return _join<T>(
      flight,
      storageKey: storageKey,
      ttl: ttl,
      decode: decode,
      encode: encode,
      load: load,
      clearGeneration: clearGeneration,
      keyGeneration: keyGeneration,
    );
  }

  /// 删除单个 (scopeKey, key) 的缓存并推进该 key 的代数；尚未进入
  /// store.put 的在途 load 不能写回。已经开始的底层写入能否被清除取决于
  /// store 的序列化语义（FileJsonCacheStore 会先完成已有 put 再执行删除）。
  ///
  /// 删除失败会向调用方上抛；store 内部吞掉的单文件删除失败不在本方法
  /// 可观测范围内。
  Future<void> invalidate({
    required String scopeKey,
    required String key,
  }) async {
    final storageKey = _storageKey(scopeKey, key);
    _keyGenerations[storageKey] = (_keyGenerations[storageKey] ?? 0) + 1;
    _flights.remove(storageKey);
    _log('scoped-response.invalidate');
    try {
      await _store.remove(storageKey);
    } catch (_) {
      _log('scoped-response.invalidate-failed');
      rethrow;
    }
  }

  /// 清空底层 store，并在方法体第一个 await 之前推进代数、清空在途表。
  /// 尚未进入 store.put 的旧 load 不能写回；已经开始的底层写入是否落在
  /// 清理之后取决于 store 的序列化语义（FileJsonCacheStore 会先完成已有
  /// put 再清理）。清理失败会向调用方上抛，但底层单文件删除失败可能被
  /// store 吞掉。
  Future<void> clear() async {
    _clearGeneration++;
    _flights.clear();
    _keyGenerations.clear();
    _log('scoped-response.clear');
    try {
      await _store.clear();
    } catch (_) {
      _log('scoped-response.clear-failed');
      rethrow;
    }
  }

  Future<void> _populate<T>(
    _Flight flight, {
    required String storageKey,
    required Duration ttl,
    required T Function(Object?) decode,
    required Object? Function(T) encode,
    required Future<T> Function() load,
    required int clearGeneration,
    required int keyGeneration,
  }) async {
    try {
      final result = await _fetch<T>(
        storageKey: storageKey,
        ttl: ttl,
        decode: decode,
        encode: encode,
        load: load,
        clearGeneration: clearGeneration,
        keyGeneration: keyGeneration,
      );
      flight.completer.complete(result);
    } catch (error, stackTrace) {
      flight.completer.completeError(error, stackTrace);
    } finally {
      if (identical(_flights[storageKey], flight)) {
        _flights.remove(storageKey);
      }
    }
  }

  Future<T> _join<T>(
    _Flight flight, {
    required String storageKey,
    required Duration ttl,
    required T Function(Object?) decode,
    required Object? Function(T) encode,
    required Future<T> Function() load,
    required int clearGeneration,
    required int keyGeneration,
  }) async {
    final _FlightResult result;
    try {
      result = await flight.completer.future;
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(error, stackTrace);
    }
    try {
      return result.resolve<T>(decode);
    } on _UnshareableFlight {
      _log('scoped-response.decode-collision');
    } on Object {
      _log('scoped-response.cache-decode-failed');
    }
    // 共享值属于另一套 decoder 且没有可解码 JSON：独立回源，绝不 unsafe cast。
    final fallback = await _fetch<T>(
      storageKey: storageKey,
      ttl: ttl,
      decode: decode,
      encode: encode,
      load: load,
      clearGeneration: clearGeneration,
      keyGeneration: keyGeneration,
    );
    return fallback.resolve<T>(decode);
  }

  Future<_FlightResult> _fetch<T>({
    required String storageKey,
    required Duration ttl,
    required T Function(Object?) decode,
    required Object? Function(T) encode,
    required Future<T> Function() load,
    required int clearGeneration,
    required int keyGeneration,
  }) async {
    Object? cached;
    var cacheRead = false;
    try {
      cached = await _store.get(storageKey);
      cacheRead = true;
    } catch (_) {
      _log('scoped-response.cache-read-failed');
    }
    if (cacheRead &&
        cached != null &&
        _isCurrent(storageKey, clearGeneration, keyGeneration)) {
      try {
        final decoded = decode(cached);
        return _FlightResult.shared(value: decoded, raw: cached);
      } catch (_) {
        _log('scoped-response.cache-decode-failed');
      }
    }
    // JsonCacheStore 用 null 表示 miss，因此 null 响应无法区分，按 miss 处理。
    final loaded = await Future<T>.sync(load);
    Object? encoded;
    var encodable = false;
    try {
      encoded = encode(loaded);
      encodable = true;
    } catch (_) {
      _log('scoped-response.encode-failed');
    }
    // 编码结果为 null 时同样无法与 miss 区分，跳过写入；同 T 的等待者
    // 仍可在本次 singleflight 中共享已加载的值。
    if (encodable &&
        encoded != null &&
        _isCurrent(storageKey, clearGeneration, keyGeneration)) {
      try {
        await _store.put(storageKey, encoded, ttl: ttl);
      } catch (_) {
        _log('scoped-response.cache-write-failed');
      }
    }
    return encoded != null
        ? _FlightResult.shared(value: loaded, raw: encoded)
        : _FlightResult.unshareable(value: loaded);
  }

  bool _isCurrent(String storageKey, int clearGeneration, int keyGeneration) =>
      _clearGeneration == clearGeneration &&
      (_keyGenerations[storageKey] ?? 0) == keyGeneration;

  static String _storageKey(String scopeKey, String key) {
    if (scopeKey.isEmpty) {
      throw ArgumentError.value(scopeKey, 'scopeKey', 'must not be empty');
    }
    if (key.isEmpty) {
      throw ArgumentError.value(key, 'key', 'must not be empty');
    }
    return '$_keyPrefix:${scopeKey.length}:$scopeKey:$key';
  }

  void _log(String message) {
    final sink = _logSink;
    if (sink == null) {
      return;
    }
    try {
      sink(message);
    } catch (_) {
      // 日志接收方失败不能改变缓存或请求结果。
    }
  }
}

class _Flight {
  final Completer<_FlightResult> completer = Completer<_FlightResult>();
}

class _FlightResult {
  _FlightResult.shared({required this.value, required this.raw})
      : hasRaw = true;

  _FlightResult.unshareable({required this.value})
      : hasRaw = false,
        raw = null;

  final Object? value;
  final Object? raw;
  final bool hasRaw;

  T resolve<T>(T Function(Object?) decode) {
    final Object? value = this.value;
    if (value is T) {
      return value;
    }
    if (hasRaw) {
      return decode(raw);
    }
    throw const _UnshareableFlight();
  }
}

class _UnshareableFlight implements Exception {
  const _UnshareableFlight();
}
