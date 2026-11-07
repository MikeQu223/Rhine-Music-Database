/// 组合根的异步偏好入口。
///
/// 首版 `shared_preferences` 仍在 B1 阻塞清单中，因此默认只保存在内存里；
/// 只有显式传入 [JsonFileKeyValueStore] 才落盘。内存态不会被宣称为持久化。
library;

import '../data/key_value_store.dart';
import '../data/settings_store.dart';

class RhinePreferences {
  RhinePreferences({KeyValueStore? store})
      : _store = store ?? InMemoryKeyValueStore();

  final KeyValueStore _store;

  KeyValueStore get store => _store;

  bool get isPersistent => _store is! InMemoryKeyValueStore;

  String get storageLabel {
    if (_store is InMemoryKeyValueStore) {
      return '内存（重启后丢失）';
    }
    if (_store is JsonFileKeyValueStore) {
      return 'JSON 文件';
    }
    return '自定义 KeyValueStore';
  }

  Future<String?> read(String key) => _store.read(key);

  Future<void> write(String key, String value) => _store.write(key, value);

  Future<void> remove(String key) => _store.remove(key);

  Future<AppSettings> loadSettings() => SettingsStore(_store).load();

  SettingsStore get settings => SettingsStore(_store);
}
