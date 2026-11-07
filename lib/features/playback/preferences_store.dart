/// 偏好存储端口：为 shared_preferences 预留的可替换抽象。
///
/// M4 自身不引入依赖，只定义最小键值接口；真实实现由 M2/shell 注入。
/// 返回值一律可空，读取失败按「未设置」处理，避免损坏的偏好阻断启动。
library;

/// 最小键值偏好接口，只覆盖播放、队列、歌词用到的类型。
abstract interface class PreferencesStore {
  String? getString(String key);

  int? getInt(String key);

  bool? getBool(String key);

  Future<void> setString(String key, String value);

  Future<void> setInt(String key, int value);

  Future<void> setBool(String key, bool value);

  Future<void> remove(String key);
}

/// 内存实现：测试与「偏好层不可用」降级共用。
class MemoryPreferencesStore implements PreferencesStore {
  MemoryPreferencesStore([Map<String, Object?>? initial])
      : _values = <String, Object?>{...?initial};

  final Map<String, Object?> _values;

  Map<String, Object?> get values => Map<String, Object?>.unmodifiable(_values);

  @override
  String? getString(String key) {
    final value = _values[key];
    return value is String ? value : null;
  }

  @override
  int? getInt(String key) {
    final value = _values[key];
    return value is int ? value : null;
  }

  @override
  bool? getBool(String key) {
    final value = _values[key];
    return value is bool ? value : null;
  }

  @override
  Future<void> setString(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> setInt(String key, int value) async {
    _values[key] = value;
  }

  @override
  Future<void> setBool(String key, bool value) async {
    _values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _values.remove(key);
  }
}
