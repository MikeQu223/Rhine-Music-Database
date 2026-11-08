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
      // 非有限数字（JSON 的 1e401）toInt 会抛 UnsupportedError，若不在此拦下
      // 会被外层误记为 session.corrupt，把版本不符伪装成整档损坏。
      if (storedVersion is num &&
          (!storedVersion.isFinite || storedVersion.toInt() != expectedVersion)) {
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
    // 上限对齐 Qt 的 64MB 文件字节；Dart 的 String.length 是 UTF-16 码元数，
    // 中文/emoji 会少算，必须按 UTF-8 字节判断。
    final bytes = utf8.encode(encoded).length;
    if (bytes > maxBytes) {
      _log?.call('session.too-large ' + bytes.toString());
      return false;
    }
    await _document.write(encoded);
    return true;
  }

  Future<void> clear() => _document.delete();
}
