/// 会话快照持久化；与 Qt 版 data/session.json 对齐，超过 64MB 放弃新档。
library;

import 'dart:convert';
import 'dart:io';

import '../domain/models/session.dart';

abstract class SessionDocumentStore {
  Future<String?> read();

  Future<void> write(String content);

  Future<void> delete();
}

class FileSessionDocumentStore implements SessionDocumentStore {
  FileSessionDocumentStore(this.file);

  final File file;

  @override
  Future<String?> read() async {
    if (!await file.exists()) {
      return null;
    }
    return file.readAsString();
  }

  @override
  Future<void> write(String content) async {
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final temporary = File(file.path + '.tmp');
    await temporary.writeAsString(content, flush: true);
    await temporary.rename(file.path);
  }

  @override
  Future<void> delete() async {
    if (await file.exists()) {
      await file.delete();
    }
  }
}

class SessionStore {
  SessionStore(
    this._document, {
    this.maxBytes = 64 * 1024 * 1024,
    void Function(String message)? log,
  }) : _log = log;

  static const int version = 1;

  final SessionDocumentStore _document;
  final int maxBytes;
  final void Function(String message)? _log;

  Future<SessionSnapshot?> load({int expectedVersion = version}) async {
    final raw = await _document.read();
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      final storedVersion = decoded['version'];
      // 按值比较：1.0 与 1 相等；字符串 "2"、布尔、非整数 1.5 与非有限数字
      // （JSON 的 1e401 解成 Infinity）都按不符拒收，避免绕过版本门或 toInt
      // 抛 UnsupportedError 后被误记为 session.corrupt。缺失 version 仍按旧档容忍。
      if (storedVersion != null && storedVersion != expectedVersion) {
        _log?.call('session.version-mismatch ' + storedVersion.toString());
        return null;
      }
      return SessionSnapshot.fromJson(decoded);
    } catch (error) {
      _log?.call('session.corrupt ' + error.toString());
      return null;
    }
  }

  /// 保存前检查体积；超限时保留旧档而不是覆盖成半截文件。
  Future<bool> save(SessionSnapshot snapshot) async {
    final encoded = jsonEncode(snapshot.toJson());
    if (encoded.length > maxBytes) {
      _log?.call('session.too-large ' + encoded.length.toString());
      return false;
    }
    await _document.write(encoded);
    return true;
  }

  Future<void> clear() => _document.delete();
}
