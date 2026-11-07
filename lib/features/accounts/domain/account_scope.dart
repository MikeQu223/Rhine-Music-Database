/// 账号作用域：在线平台 + 酷狗版本。
///
/// M1 的 [MusicProvider.accountKey] 只能表达 `kugou-standard`，而酷狗标准版
/// 与概念版必须使用两个互相隔离的凭据槽位，因此 M3 在 feature 层显式携带
/// edition，不修改 M1 模型。
library;

import '../../../domain/provider.dart';

/// 酷狗上游把概念版称为 `lite`；界面文案仍使用“概念版”。
enum KugouEdition {
  standard('standard', '标准版'),
  concept('lite', '概念版');

  const KugouEdition(this.wire, this.label);

  final String wire;
  final String label;

  static KugouEdition? tryParse(Object? value) {
    if (value is KugouEdition) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    for (final edition in KugouEdition.values) {
      if (edition.wire == value || edition.name == value) {
        return edition;
      }
    }
    return null;
  }

  static KugouEdition parse(Object? value, {KugouEdition fallback = KugouEdition.standard}) =>
      tryParse(value) ?? fallback;
}

/// 平台切换、登录、账号缓存与所有页面请求都使用同一个作用域对象。
class AccountScope {
  const AccountScope(this.provider, {this.edition = KugouEdition.standard});

  factory AccountScope.kugou(KugouEdition edition) =>
      AccountScope(MusicProvider.kugou, edition: edition);

  factory AccountScope.forProvider(
    MusicProvider provider, {
    KugouEdition edition = KugouEdition.standard,
  }) =>
      AccountScope(
        provider,
        edition: provider == MusicProvider.kugou ? edition : KugouEdition.standard,
      );

  final MusicProvider provider;
  final KugouEdition edition;

  bool get isKugou => provider == MusicProvider.kugou;

  bool get supportsLogin => provider.supportsLogin;

  /// 用于比较与页面缓存键；酷狗两个版本不会互相命中。
  String get key => isKugou ? 'kugou:${edition.wire}' : provider.wire;

  /// 账号/凭据存储键；与 Qt 的 `kugou-<edition>` 对齐。
  String get accountStorageKey =>
      isKugou ? 'kugou-${edition.wire}' : provider.wire;

  String get displayName =>
      isKugou ? '${provider.displayName} · ${edition.label}' : provider.displayName;

  /// 当前平台是否有独立的版本选择 UI。
  bool get hasEditions => isKugou;

  AccountScope copyWith({MusicProvider? provider, KugouEdition? edition}) =>
      AccountScope.forProvider(
        provider ?? this.provider,
        edition: edition ?? this.edition,
      );

  /// 解析持久化的作用域；未知值退回网易云，避免启动失败。
  ///
  /// 同时接受 [MusicProvider]、页面键（kugou:lite）与账号存储键
  /// （kugou-lite），因为 Qt 侧与页面缓存使用不同的编码形式。
  static AccountScope parse(Object? value, {AccountScope? fallback}) {
    if (value is AccountScope) {
      return value;
    }
    if (value is MusicProvider) {
      return AccountScope.forProvider(value);
    }
    final normalized = value is String ? value.trim().toLowerCase() : '';
    switch (normalized) {
      case 'netease':
        return const AccountScope(MusicProvider.netease);
      case 'qq':
        return const AccountScope(MusicProvider.qq);
      case 'siren':
        return const AccountScope(MusicProvider.siren);
      case 'kugou':
      case 'kugou:standard':
      case 'kugou-standard':
        return AccountScope.kugou(KugouEdition.standard);
      case 'kugou:lite':
      case 'kugou:concept':
      case 'kugou-lite':
        return AccountScope.kugou(KugouEdition.concept);
    }
    return fallback ?? const AccountScope(MusicProvider.netease);
  }

  @override
  bool operator ==(Object other) =>
      other is AccountScope &&
      other.provider == provider &&
      (other.isKugou ? other.edition : KugouEdition.standard) ==
          (isKugou ? edition : KugouEdition.standard);

  @override
  int get hashCode => Object.hash(
        provider,
        isKugou ? edition : KugouEdition.standard,
      );

  @override
  String toString() => 'AccountScope($key)';
}
