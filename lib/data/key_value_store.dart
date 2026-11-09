/// 键值持久化抽象：宿主可注入 SharedPreferences 适配器，测试用内存实现。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

abstract class KeyValueStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> remove(String key);
}

/// 测试与预览用内存实现；不用于生产凭据。
class InMemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> _values = <String, String>{};

  Map<String, String> get values => Map<String, String>.unmodifiable(_values);

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _values.remove(key);
  }
}

/// 单个 JSON 对象文件承载所有偏好键；写入使用临时文件 + rename。
/// 打开目录由宿主提供（避免依赖 path_provider）。
class JsonFileKeyValueStore implements KeyValueStore {
  JsonFileKeyValueStore(this.file, {void Function(String message)? log}) : _log = log;

  final File file;
  final void Function(String message)? _log;
  Map<String, String>? _cache;
  Future<Map<String, String>>? _loading;

  Future<Map<String, String>> _load() {
    final cache = _cache;
    if (cache != null) {
      return Future<Map<String, String>>.value(cache);
    }
    return _loading ??= _readFile();
  }

  Future<Map<String, String>> _readFile() async {
    try {
      if (!await file.exists()) {
        return _cache = <String, String>{};
      }
      final text = await file.readAsString();
      if (text.trim().isEmpty) {
        return _cache = <String, String>{};
      }
      final decoded = jsonDecode(text);
      final result = <String, String>{};
      if (decoded is Map) {
        decoded.forEach((key, value) {
          if (value is String) {
            result[key.toString()] = value;
          }
        });
      }
      return _cache = result;
    } catch (error) {
      _log?.call('settings.corrupt ' + error.toString());
      await _backupCorrupt();
      return _cache = <String, String>{};
    }
  }

  Future<void> _backupCorrupt() async {
    try {
      if (await file.exists()) {
        await file.rename(file.path + '.corrupt');
      }
    } catch (_) {
      // 备份失败不阻塞启动。
    }
  }

  Future<void> _flush(Map<String, String> values) async {
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final temporary = File(file.path + '.tmp');
    await temporary.writeAsString(jsonEncode(values), flush: true);
    await temporary.rename(file.path);
    _cache = values;
  }

  @override
  Future<String?> read(String key) async => (await _load())[key];

  @override
  Future<void> write(String key, String value) async {
    final values = Map<String, String>.from(await _load());
    values[key] = value;
    await _flush(values);
  }

  @override
  Future<void> remove(String key) async {
    final values = Map<String, String>.from(await _load());
    values.remove(key);
    await _flush(values);
  }
}
