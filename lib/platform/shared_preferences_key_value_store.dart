/// 宿主平台偏好（SharedPreferences）支撑的键值存储实现。
library;

import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/key_value_store.dart';

/// 把 [SharedPreferences] 适配为 [KeyValueStore]，供偏好、会话等轻量键值使用。
///
/// 语义约定：
/// - [read]：缺失键返回 `null`；空字符串是合法值，与缺失区分；
/// - [write]：平台确认落盘后才完成；平台返回失败或抛错时以 [StateError] 失败，
///   并用 `reload()` 把插件内存缓存同步回平台真实状态，避免"缓存有值、磁盘没有"；
/// - [remove]：删除缺失键是合法空操作，失败处理与 [write] 相同；
/// - 读写在内部串行化：先发起的调用先完成，同一键的写后读不会看到旧值。
///
/// 只处理字符串值；外部写入的非字符串值在 [read] 时按缺失处理并记录日志。
class SharedPreferencesKeyValueStore implements KeyValueStore {
  SharedPreferencesKeyValueStore(
    this._preferences, {
    void Function(String message)? log,
  }) : _log = log;

  /// 取插件单例后构造；宿主启动时调用一次即可。
  static Future<SharedPreferencesKeyValueStore> open({
    void Function(String message)? log,
  }) async =>
      SharedPreferencesKeyValueStore(
        await SharedPreferences.getInstance(),
        log: log,
      );

  final SharedPreferences _preferences;
  final void Function(String message)? _log;

  Future<void> _tail = Future<void>.value();

  @override
  Future<String?> read(String key) => _enqueue(() async {
        final Object? value = _preferences.get(key);
        if (value == null || value is String) {
          return value as String?;
        }
        _log?.call('prefs.type-mismatch ' + key);
        return null;
      });

  @override
  Future<void> write(String key, String value) => _enqueue(() async {
        try {
          final bool stored = await _preferences.setString(key, value);
          if (!stored) {
            throw StateError('shared_preferences write rejected: ' + key);
          }
        } catch (error) {
          await _resync(key, error);
          rethrow;
        }
      });

  @override
  Future<void> remove(String key) => _enqueue(() async {
        try {
          final bool removed = await _preferences.remove(key);
          if (!removed) {
            throw StateError('shared_preferences remove rejected: ' + key);
          }
        } catch (error) {
          await _resync(key, error);
          rethrow;
        }
      });

  /// setter 先改插件内存缓存再落盘，失败时缓存会留下未持久化的值。
  Future<void> _resync(String key, Object error) async {
    _log?.call('prefs.write-failed ' + key + ': ' + error.toString());
    try {
      await _preferences.reload();
    } catch (reloadError) {
      _log?.call('prefs.reload-failed ' + key + ': ' + reloadError.toString());
    }
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}
