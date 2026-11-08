/// `flutter_secure_storage` 后端的安全凭据仓库。
///
/// 设计约束：
/// - 每条记录按 provider + edition 使用独立稳定的 secure-storage 键；
/// - 读取时校验记录自身的 provider/edition，绝不把一条记录还原到另一个账号；
/// - 损坏/不可解密的数据按“未登录”返回 null，不崩溃、不泄露原文；
/// - cookie、token、uid 与序列化 JSON 不进入文件、偏好或日志。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show MissingPluginException, PlatformException;

import '../../data/credential_store.dart';
import '../../domain/music_failure.dart';
import '../../domain/provider.dart';
import 'secure_vault.dart';

/// 版本名只允许一个安全路径段/键段；拒绝分隔符、点段和空白。
final RegExp _editionPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');

/// 使用平台安全存储实现 [CredentialStore]。
class FlutterSecureCredentialStore implements CredentialStore {
  FlutterSecureCredentialStore({
    SecureVault? vault,
    void Function(String message)? log,
  })  : _vault = vault ?? FlutterSecureVault(),
        _log = log;

  final SecureVault _vault;
  final void Function(String message)? _log;

  /// 稳定键命名空间；provider/edition 同时进入键，互不覆盖。
  static const String keyPrefix = 'credential.v1';

  @override
  Future<CredentialRecord?> read(
    MusicProvider provider, {
    String edition = 'standard',
  }) async {
    if (!_isValidEdition(edition)) {
      _record('credentials.invalid-edition');
      return null;
    }
    final key = storageKeyFor(provider, edition);
    final String? raw;
    try {
      raw = await _vault.read(key);
    } on PlatformException catch (error) {
      _record('credentials.unreadable ' + _scope(provider, edition) + ' ' + error.code);
      return null;
    } on MissingPluginException {
      _record('credentials.unavailable ' + _scope(provider, edition));
      return null;
    }
    if (raw == null) {
      _record('credentials.miss ' + _scope(provider, edition));
      return null;
    }
    final record = _decode(raw, provider, edition);
    if (record != null) {
      _record('credentials.hit ' + _scope(provider, edition));
    }
    return record;
  }

  @override
  Future<void> write(CredentialRecord record) async {
    final edition = record.edition;
    if (!_isValidEdition(edition)) {
      _record('credentials.invalid-edition');
      throw ArgumentError.value(edition, 'record.edition', '凭据版本名非法');
    }
    final key = storageKeyFor(record.provider, edition);
    final String encoded;
    try {
      encoded = jsonEncode(record.toJson());
    } on JsonUnsupportedObjectError catch (error) {
      _record('credentials.encode-failed ' + _scope(record.provider, edition));
      throw MusicFailure(
        kind: MusicFailureKind.unsupported,
        message: '凭据数据无法序列化，未保存登录凭据',
        // 只保留异常类型，避免把 JsonUnsupportedObjectError 携带的
        // partialResult/原始记录对象挂到 MusicFailure 上延长明文生命周期。
        cause: error.runtimeType,
      );
    }
    try {
      await _vault.write(key, encoded);
    } on PlatformException catch (error) {
      _record('credentials.write-failed ' + _scope(record.provider, edition) + ' ' + error.code);
      throw _failure('保存登录凭据', error);
    } on MissingPluginException catch (error) {
      _record('credentials.unavailable ' + _scope(record.provider, edition));
      throw _failure('保存登录凭据', error);
    }
    _record('credentials.write ' + _scope(record.provider, edition));
  }

  @override
  Future<void> delete(
    MusicProvider provider, {
    String edition = 'standard',
  }) async {
    if (!_isValidEdition(edition)) {
      _record('credentials.invalid-edition');
      throw ArgumentError.value(edition, 'edition', '凭据版本名非法');
    }
    final key = storageKeyFor(provider, edition);
    try {
      await _vault.delete(key);
    } on PlatformException catch (error) {
      _record('credentials.delete-failed ' + _scope(provider, edition) + ' ' + error.code);
      throw _failure('删除登录凭据', error);
    } on MissingPluginException catch (error) {
      _record('credentials.unavailable ' + _scope(provider, edition));
      throw _failure('删除登录凭据', error);
    }
    _record('credentials.delete ' + _scope(provider, edition));
  }

  @override
  Future<void> clear() async {
    try {
      await _vault.deleteAll();
    } on PlatformException catch (error) {
      _record('credentials.clear-failed ' + error.code);
      throw _failure('清除登录凭据', error);
    } on MissingPluginException catch (error) {
      _record('credentials.unavailable');
      throw _failure('清除登录凭据', error);
    }
    _record('credentials.clear');
  }

  /// 稳定键：`credential.v1.<provider.wire>.<edition>`。
  ///
  /// 暴露给测试与迁移诊断；生产调用方应只依赖 [CredentialStore]。
  @visibleForTesting
  static String storageKeyFor(MusicProvider provider, String edition) {
    if (!_isValidEdition(edition)) {
      throw ArgumentError.value(edition, 'edition', '凭据版本名非法');
    }
    return keyPrefix + '.' + provider.wire + '.' + edition;
  }

  CredentialRecord? _decode(String raw, MusicProvider provider, String edition) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      _record('credentials.malformed ' + _scope(provider, edition));
      return null;
    }
    if (decoded is! Map<String, Object?>) {
      _record('credentials.malformed ' + _scope(provider, edition));
      return null;
    }
    // 先校验原始作用域字段，避免 fromJson 的 edition 默认值掩盖缺失字段。
    if (decoded['provider'] != provider.wire || decoded['edition'] != edition) {
      _record('credentials.scope-mismatch ' + _scope(provider, edition));
      return null;
    }
    final record = CredentialRecord.fromJson(decoded);
    if (record == null || record.provider != provider || record.edition != edition) {
      _record('credentials.scope-mismatch ' + _scope(provider, edition));
      return null;
    }
    return record;
  }

  MusicFailure _failure(String action, Object cause) => MusicFailure(
        kind: MusicFailureKind.unsupported,
        message: '安全存储不可用，无法' + action,
        cause: cause,
      );

  void _record(String message) {
    final sink = _log;
    if (sink == null) {
      return;
    }
    try {
      sink(message);
    } catch (_) {
      // 日志接收方失败不能破坏凭据读写/删除主流程。
    }
  }

  static String _scope(MusicProvider provider, String edition) =>
      provider.wire + '/' + edition;

  static bool _isValidEdition(String edition) => _editionPattern.hasMatch(edition);
}
