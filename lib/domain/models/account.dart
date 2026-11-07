/// 账号模型；凭据本身只存在于 CredentialStore，不进入账号对象。
library;

import '../../core/json.dart';
import '../provider.dart';

class Account {
  const Account({
    required this.provider,
    this.uid = '',
    this.nickname = '',
    this.authenticated = false,
    this.vipLevel = 'unknown',
    this.capabilities = const <String, Object?>{},
  });

  final MusicProvider provider;
  final String uid;
  final String nickname;
  final bool authenticated;
  final String vipLevel;
  final Map<String, Object?> capabilities;

  factory Account.guest(MusicProvider provider) => Account(
        provider: provider,
        nickname: provider == MusicProvider.local
            ? '本地音乐'
            : provider == MusicProvider.siren
                ? '本地收藏'
                : '未登录',
      );

  factory Account.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    return Account(
      provider: MusicProvider.parse(map['provider']),
      uid: asString(map['uid']),
      nickname: asString(map['nickname']),
      authenticated: asBool(map['authenticated']),
      vipLevel: asString(map['vipLevel'], 'unknown'),
      capabilities: Map<String, Object?>.unmodifiable(
        asJsonMap(map['capabilities']) ?? const <String, Object?>{},
      ),
    );
  }

  bool get isSignedIn => authenticated && uid.isNotEmpty;

  String get displayName => nickname.isEmpty ? '未登录' : nickname;

  Map<String, Object?> toJson() => <String, Object?>{
        'provider': provider.wire,
        'uid': uid,
        'nickname': nickname,
        'authenticated': authenticated,
        'vipLevel': vipLevel,
        'capabilities': capabilities,
      };

  Account copyWith({
    MusicProvider? provider,
    String? uid,
    String? nickname,
    bool? authenticated,
    String? vipLevel,
    Map<String, Object?>? capabilities,
  }) =>
      Account(
        provider: provider ?? this.provider,
        uid: uid ?? this.uid,
        nickname: nickname ?? this.nickname,
        authenticated: authenticated ?? this.authenticated,
        vipLevel: vipLevel ?? this.vipLevel,
        capabilities: capabilities ?? this.capabilities,
      );

  @override
  bool operator ==(Object other) =>
      other is Account &&
      other.provider == provider &&
      other.uid == uid &&
      other.nickname == nickname &&
      other.authenticated == authenticated &&
      other.vipLevel == vipLevel &&
      deepEquals(other.capabilities, capabilities);

  @override
  int get hashCode =>
      Object.hash(provider, uid, nickname, authenticated, vipLevel, deepHash(capabilities));

  @override
  String toString() => 'Account(${provider.wire}, $uid, $nickname, signedIn: $isSignedIn)';
}
