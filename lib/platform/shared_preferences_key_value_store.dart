/// 宿主平台偏好（SharedPreferences）支撑的键值存储实现。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/key_value_store.dart';

/// 平台偏好后端的最小接口：适配器真正依赖的四个操作。
///
/// 生产实现只有私有类 `_PluginPreferencesBackend`（包一层
/// [SharedPreferences]）。抽出来是为了让测试注入"平台返回 false / 抛异常 /
/// reload 也失败"的后端，覆盖本适配器的失败分支；宿主代码不应实现或直接
/// 引用它。
@visibleForTesting
abstract interface class PreferencesBackend {
  Object? get(String key);

  Future<bool> setString(String key, String value);

  Future<bool> remove(String key);

  Future<void> reload();
}

/// [SharedPreferences] 之上的默认后端。
class _PluginPreferencesBackend implements PreferencesBackend {
  const _PluginPreferencesBackend(this._preferences);

  final SharedPreferences _preferences;

  @override
  Object? get(String key) => _preferences.get(key);

  @override
  Future<bool> setString(String key, String value) =>
      _preferences.setString(key, value);

  @override
  Future<bool> remove(String key) => _preferences.remove(key);

  @override
  Future<void> reload() => _preferences.reload();
}

/// 把 [SharedPreferences] 适配为 [KeyValueStore]，供偏好、会话等轻量键值使用。
///
/// 语义约定：
/// - [read]：缺失键返回 `null`；空字符串是合法值，与缺失区分；
/// - [write]：平台未报失败才完成。平台返回 `false` 时以 [StateError] 失败，
///   平台抛出的异常原样传出；两种情况都会调用 `reload()` 让插件缓存回到平台
///   真实状态，避免"缓存有值、磁盘没有"。若 `reload()` 也失败，缓存可能仍留着
///   那个未持久化的值——已记 `prefs.reload-failed`，且不会替换调用方看到的
///   原始错误。
/// - [remove]：删除缺失键是合法空操作，失败处理与 [write] 相同。
/// - 失败分支的日志（便于审计）：`prefs.write-failed` / `prefs.remove-failed`
///   后面跟键名与错误；`reload()` 自身失败再记一条 `prefs.reload-failed`，
///   同样带键名与错误，且不会替换原始错误——调用方拿到的始终是原始的失败原因。
/// - 日志回调由宿主提供，它抛错既不会改变结果，也不会跳过 `reload()`。
/// - 读写在本实例内串行化：同一实例上先发起的调用先完成，一次调用失败不会
///   中断后续排队调用；串行区里的 `reload()` 是直接 await 的、没有超时，
///   平台侧若一直不返回，后续调用会一起等待。多个实例之间不保证顺序——
///   Linux/Windows 的 setValue 是"读整文件、改内存、写回整文件"，跨实例
///   并发写同一键会互相覆盖，宿主应复用同一个实例。
///
/// 注意：legacy API 的 `true` 只表示"平台没有报错"，不等于"已落盘"（web 实现
/// 写 localStorage 后恒返回 true）；这里只能保证"平台未报失败"。
///
/// 只处理字符串值；外部写入的非字符串值在 [read] 时按缺失处理并记录日志。
class SharedPreferencesKeyValueStore implements KeyValueStore {
  SharedPreferencesKeyValueStore(
    SharedPreferences preferences, {
    void Function(String message)? log,
  })  : _backend = _PluginPreferencesBackend(preferences),
        _log = log;

  /// 仅供测试：注入可控后端以覆盖平台失败分支（返回 false、抛异常、
  /// `reload()` 失败）。生产路径请用默认构造函数或
  /// [SharedPreferencesKeyValueStore.open]。
  @visibleForTesting
  SharedPreferencesKeyValueStore.withBackend(
    PreferencesBackend backend, {
    void Function(String message)? log,
  })  : _backend = backend,
        _log = log;

  /// 取插件单例后构造；宿主启动时调用一次即可。
  static Future<SharedPreferencesKeyValueStore> open({
    void Function(String message)? log,
  }) async =>
      SharedPreferencesKeyValueStore(
        await SharedPreferences.getInstance(),
        log: log,
      );

  final PreferencesBackend _backend;
  final void Function(String message)? _log;

  Future<void> _tail = Future<void>.value();

  @override
  Future<String?> read(String key) => _enqueue(() async {
        final Object? value = _backend.get(key);
        if (value == null || value is String) {
          return value as String?;
        }
        _logLine('prefs.type-mismatch $key (${value.runtimeType})');
        return null;
      });

  @override
  Future<void> write(String key, String value) => _enqueue(() async {
        try {
          final bool stored = await _backend.setString(key, value);
          if (!stored) {
            throw StateError('shared_preferences rejected write: $key');
          }
        } catch (error) {
          await _resync(key, 'write', error);
          rethrow;
        }
      });

  @override
  Future<void> remove(String key) => _enqueue(() async {
        try {
          final bool removed = await _backend.remove(key);
          if (!removed) {
            throw StateError('shared_preferences rejected remove: $key');
          }
        } catch (error) {
          await _resync(key, 'remove', error);
          rethrow;
        }
      });

  /// setter 先改插件内存缓存再落盘，失败时缓存会留下未持久化的值。
  ///
  /// 插件的 `reload()` 是先取平台快照、再清空缓存；它自己失败时缓存原样
  /// 保留。所以 `reload()` 失败只记日志：此时缓存里可能仍有未持久化的值，
  /// 但调用方拿到的仍是原始错误，不会被这里的二次失败替换。
  Future<void> _resync(String key, String operation, Object error) async {
    _logLine('prefs.$operation-failed $key: $error');
    try {
      await _backend.reload();
    } catch (reloadError) {
      _logLine('prefs.reload-failed $key: $reloadError');
    }
  }

  /// 日志回调由宿主提供，它抛错不能改变持久化结果或掩盖原始错误。
  void _logLine(String message) {
    try {
      _log?.call(message);
    } catch (_) {
      // 忽略日志回调自身的问题。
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
