/// 凭据只允许经由安全存储抽象读写；本文件不提供任何明文文件实现。
library;

import '../domain/music_failure.dart';
import '../domain/provider.dart';

/// 凭据快照。包含 cookie/令牌，调用方必须交给系统安全存储（Keychain/Keystore）。
class CredentialRecord {
  const CredentialRecord({
    required this.provider,
    required this.edition,
    required this.uid,
    this.cookies = const <String, String>{},
    this.qqSessions = const <Object?>[],
    this.kugouCredential,
    this.updatedAt,
  });

  final MusicProvider provider;
  final String edition;
  final String uid;
  final Map<String, String> cookies;
  final List<Object?> qqSessions;
  final Map<String, Object?>? kugouCredential;
  final DateTime? updatedAt;

  bool get hasLogin {
    if (provider == MusicProvider.qq) {
      return cookies['qqmusic_session']?.isNotEmpty ?? false;
    }
    if (provider == MusicProvider.kugou) {
      // 空对象只代表「没有可用凭据」，不能当作已登录，否则恢复时会拿空 token 去换账号。
      return kugouCredential?.isNotEmpty ?? false;
    }
    if (provider == MusicProvider.netease) {
      return cookies['MUSIC_U']?.isNotEmpty ?? false;
    }
    return false;
  }

  /// 仅用于日志；绝不包含 cookie/令牌值。
  Map<String, Object?> redactedSummary() => <String, Object?>{
        'provider': provider.wire,
        'edition': edition,
        'uid': uid,
        'hasLogin': hasLogin,
        'cookieCount': cookies.length,
      };

  Map<String, Object?> toJson() => <String, Object?>{
        'provider': provider.wire,
        'edition': edition,
        'uid': uid,
        'cookies': cookies,
        'qqSessions': qqSessions,
        'kugouCredential': kugouCredential,
        'updatedAt': updatedAt?.toIso8601String(),
      };

  static CredentialRecord? fromJson(Object? value) {
    if (value is! Map) {
      return null;
    }
    final provider = MusicProvider.tryParse(value['provider']);
    if (provider == null) {
      return null;
    }
    final cookies = <String, String>{};
    final rawCookies = value['cookies'];
    if (rawCookies is Map) {
      rawCookies.forEach((key, item) {
        if (item is String) {
          cookies[key.toString()] = item;
        }
      });
    }
    final sessions = <Object?>[];
    final rawSessions = value['qqSessions'];
    if (rawSessions is List) {
      sessions.addAll(rawSessions);
    }
    Map<String, Object?>? kugou;
    final rawKugou = value['kugouCredential'];
    if (rawKugou is Map) {
      kugou = <String, Object?>{};
      rawKugou.forEach((key, item) => kugou![key.toString()] = item);
    }
    final updated = value['updatedAt'];
    return CredentialRecord(
      provider: provider,
      edition: value['edition'] is String ? value['edition'] as String : 'standard',
      uid: value['uid'] is String ? value['uid'] as String : '',
      cookies: Map<String, String>.unmodifiable(cookies),
      qqSessions: List<Object?>.unmodifiable(sessions),
      kugouCredential: kugou == null ? null : Map<String, Object?>.unmodifiable(kugou),
      updatedAt: updated is String ? DateTime.tryParse(updated) : null,
    );
  }
}

/// 安全存储抽象。实现必须使用平台密钥库；禁止用 SharedPreferences/文件落地。
abstract class CredentialStore {
  Future<CredentialRecord?> read(MusicProvider provider, {String edition = 'standard'});

  Future<void> write(CredentialRecord record);

  Future<void> delete(MusicProvider provider, {String edition = 'standard'});

  Future<void> clear();
}

/// 安全存储不可用时的占位实现：读返回 null，写明确失败，避免静默降级到明文。
class UnsupportedCredentialStore implements CredentialStore {
  const UnsupportedCredentialStore();

  @override
  Future<CredentialRecord?> read(MusicProvider provider, {String edition = 'standard'}) async => null;

  @override
  Future<void> write(CredentialRecord record) async {
    throw MusicFailure.unsupported('安全存储不可用，无法保存登录凭据');
  }

  @override
  Future<void> delete(MusicProvider provider, {String edition = 'standard'}) async {}

  @override
  Future<void> clear() async {}
}
