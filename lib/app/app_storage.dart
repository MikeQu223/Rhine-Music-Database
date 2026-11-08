/// 应用层存储适配器：把异步 [KeyValueStore] 桥接为同步偏好、账号缓存与作用域偏好。
///
/// 生产组合注入真实 KeyValueStore（SharedPreferences / 文件）；测试注入
/// [InMemoryKeyValueStore]。本文件不提供任何“内存默认值”给生产路径。
library;

import 'dart:async';
import 'dart:convert';

import '../core/json.dart';
import '../data/key_value_store.dart';
import '../domain/domain.dart';
import '../features/accounts/domain/account_scope.dart';
import '../features/accounts/domain/account_store.dart';
import '../features/accounts/domain/session_preferences.dart';
import '../features/playback/preferences_store.dart';

/// 同步 [PreferencesStore] 的异步落盘实现。
///
/// [PlaybackController] 与 [LyricsController] 在构造期同步读取偏好，因此这里
/// 先用 [hydrate] 把已知键读进内存，再以写穿（write-through）方式落盘：
/// 读永远同步，写异步串行，失败只记录日志，不阻断播放。
class KeyValuePreferencesStore implements PreferencesStore {
  KeyValuePreferencesStore(this._store, {void Function(String message)? log})
      : _log = log;

  /// 播放器质量偏好键。
  static const String qualityKey = 'quality';

  /// 替代音源偏好键（字符串 on/off，与 Qt 语义一致）。
  static const String alternativeKey = 'alternate-source';

  /// 歌词缓存键。
  static const String lyricsCacheKey = 'lyrics-cache';

  /// 歌词全局偏移键（毫秒整数）。
  static const String lyricsOffsetKey = 'lyrics-global-offset-ms';

  /// 构造期需要同步读取的键；新增同步读取点时必须同步扩展此列表。
  static const List<String> hydratedKeys = <String>[
    qualityKey,
    alternativeKey,
    lyricsCacheKey,
    lyricsOffsetKey,
  ];

  final KeyValueStore _store;
  final void Function(String message)? _log;
  final Map<String, Object?> _values = <String, Object?>{};
  Future<void> _tail = Future<void>.value();

  /// 读取已知键；单项失败按“未设置”处理并记录日志。
  Future<void> hydrate() async {
    for (final key in hydratedKeys) {
      try {
        final String? raw = await _store.read(key);
        if (raw == null) {
          continue;
        }
        if (key == lyricsOffsetKey) {
          final int? parsed = int.tryParse(raw);
          if (parsed != null) {
            _values[key] = parsed;
          }
        } else {
          _values[key] = raw;
        }
      } catch (error) {
        _log?.call('preferences.hydrate-failed ' + key + ': ' + error.toString());
      }
    }
  }

  /// 等待所有挂起的写入结束（退出、测试与迁移时使用）。
  Future<void> flush() => _tail;

  @override
  String? getString(String key) {
    final Object? value = _values[key];
    return value is String ? value : null;
  }

  @override
  int? getInt(String key) {
    final Object? value = _values[key];
    if (value is int) {
      return value;
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }

  @override
  bool? getBool(String key) {
    final Object? value = _values[key];
    if (value is bool) {
      return value;
    }
    if (value is String) {
      if (value == 'true' || value == 'on') {
        return true;
      }
      if (value == 'false' || value == 'off') {
        return false;
      }
    }
    return null;
  }

  @override
  Future<void> setString(String key, String value) async {
    _values[key] = value;
    _persist(key, value);
  }

  @override
  Future<void> setInt(String key, int value) async {
    _values[key] = value;
    _persist(key, value.toString());
  }

  @override
  Future<void> setBool(String key, bool value) async {
    _values[key] = value;
    _persist(key, value ? 'true' : 'false');
  }

  @override
  Future<void> remove(String key) async {
    _values.remove(key);
    _tail = _tail.then((_) async {
      try {
        await _store.remove(key);
      } catch (error) {
        _log?.call('preferences.remove-failed ' + key + ': ' + error.toString());
      }
    });
  }

  void _persist(String key, String encoded) {
    _tail = _tail.then((_) async {
      try {
        await _store.write(key, encoded);
      } catch (error) {
        _log?.call('preferences.write-failed ' + key + ': ' + error.toString());
      }
    });
  }
}

/// 账号元数据缓存：[AccountStore] 落在 [KeyValueStore]，键按作用域区分。
class KeyValueAccountStore implements AccountStore {
  KeyValueAccountStore(this._store, {void Function(String message)? log})
      : _log = log;

  static String keyFor(AccountScope scope) =>
      'account:' + scope.accountStorageKey;

  final KeyValueStore _store;
  final void Function(String message)? _log;

  @override
  Future<Account?> read(AccountScope scope) async {
    final String? raw;
    try {
      raw = await _store.read(keyFor(scope));
    } catch (error) {
      _log?.call('account-cache.read-failed: ' + error.toString());
      return null;
    }
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      return Account.fromJson(jsonDecode(raw));
    } catch (error) {
      _log?.call('account-cache.corrupt: ' + error.toString());
      return null;
    }
  }

  @override
  Future<void> write(AccountScope scope, Account account) async {
    try {
      await _store.write(keyFor(scope), jsonEncode(account.toJson()));
    } catch (error) {
      _log?.call('account-cache.write-failed: ' + error.toString());
      rethrow;
    }
  }

  @override
  Future<void> clear(AccountScope scope) async {
    try {
      await _store.remove(keyFor(scope));
    } catch (error) {
      _log?.call('account-cache.clear-failed: ' + error.toString());
    }
  }
}

/// 登录作用域偏好：写入 [AccountScope.accountStorageKey]，未知值安全回退为空。
class KeyValueSessionPreferences implements SessionPreferences {
  KeyValueSessionPreferences(this._store, {void Function(String message)? log})
      : _log = log;

  static const String scopeKey = 'account-scope';

  final KeyValueStore _store;
  final void Function(String message)? _log;

  @override
  Future<AccountScope?> readScope() async {
    final String? raw;
    try {
      raw = await _store.read(scopeKey);
    } catch (error) {
      _log?.call('session-scope.read-failed: ' + error.toString());
      return null;
    }
    return decodeScope(raw);
  }

  @override
  Future<void> writeScope(AccountScope scope) async {
    try {
      await _store.write(scopeKey, scope.accountStorageKey);
    } catch (error) {
      _log?.call('session-scope.write-failed: ' + error.toString());
    }
  }

  /// 解析 [AccountScope.accountStorageKey]；不使用网关的私有字段，避免耦合。
  static AccountScope? decodeScope(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    for (final MusicProvider provider in MusicProvider.values) {
      if (provider.hasEditions) {
        continue;
      }
      final AccountScope scope = AccountScope.forProvider(provider);
      if (scope.accountStorageKey == raw) {
        return scope;
      }
    }
    for (final KugouEdition edition in KugouEdition.values) {
      final AccountScope scope = AccountScope.kugou(edition);
      if (scope.accountStorageKey == raw) {
        return scope;
      }
    }
    return null;
  }
}
