/// 应用偏好；键名与 Qt 版保持一致，便于迁移既有用户数据。
library;

import 'dart:convert';

import '../domain/provider.dart';
import 'key_value_store.dart';

class AppSettings {
  const AppSettings({
    this.provider = MusicProvider.netease,
    this.kugouEdition = 'standard',
    this.quality = AudioQuality.defaultQuality,
    this.alternateSource = false,
    this.localCoverCache = true,
    this.theme = 'light',
    this.motion = true,
    this.startupAnimation = false,
  });

  final MusicProvider provider;
  final String kugouEdition;
  final AudioQuality quality;
  final bool alternateSource;
  final bool localCoverCache;

  /// system / light / dark，沿用 Qt 版主题枚举；Qt 缺省回落 light。
  final String theme;
  final bool motion;
  final bool startupAnimation;

  AppSettings copyWith({
    MusicProvider? provider,
    String? kugouEdition,
    AudioQuality? quality,
    bool? alternateSource,
    bool? localCoverCache,
    String? theme,
    bool? motion,
    bool? startupAnimation,
  }) =>
      AppSettings(
        provider: provider ?? this.provider,
        kugouEdition: kugouEdition ?? this.kugouEdition,
        quality: quality ?? this.quality,
        alternateSource: alternateSource ?? this.alternateSource,
        localCoverCache: localCoverCache ?? this.localCoverCache,
        theme: theme ?? this.theme,
        motion: motion ?? this.motion,
        startupAnimation: startupAnimation ?? this.startupAnimation,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'provider': provider.wire,
        'kugouEdition': kugouEdition,
        'quality': quality.wire,
        'alternateSource': alternateSource,
        'localCoverCache': localCoverCache,
        'theme': theme,
        'motion': motion,
        'startupAnimation': startupAnimation,
      };

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.provider == provider &&
      other.kugouEdition == kugouEdition &&
      other.quality == quality &&
      other.alternateSource == alternateSource &&
      other.localCoverCache == localCoverCache &&
      other.theme == theme &&
      other.motion == motion &&
      other.startupAnimation == startupAnimation;

  @override
  int get hashCode => Object.hash(provider, kugouEdition, quality, alternateSource,
      localCoverCache, theme, motion, startupAnimation);
}

/// 偏好读写；单个 setter 只改一个键，避免整表覆盖造成并发丢更新。
class SettingsStore {
  SettingsStore(this._store);

  static const String keyProvider = 'provider';
  static const String keyEdition = 'kugou-edition';
  static const String keyQuality = 'quality';
  static const String keyAlternate = 'alternate-source';

  /// Qt 的 local-cover-cache 键存封面 URL 映射 JSON（MusicPlayer.cpp 写 "{}"），
  /// 不是布尔开关；Flutter 的封面缓存开关另用 -enabled 后缀，避免覆盖 Qt 数据。
  static const String keyLocalCover = 'local-cover-cache-enabled';
  static const String keyTheme = 'theme';
  static const String keyMotion = 'motion';
  static const String keyStartup = 'startup-animation';
  static const String keySearchHistory = 'search-history';

  final KeyValueStore _store;

  Future<AppSettings> load() async {
    final provider = MusicProvider.tryParse(await _store.read(keyProvider)) ?? MusicProvider.netease;
    final edition = await _store.read(keyEdition) ?? 'standard';
    final quality = AudioQuality.tryParse(await _store.read(keyQuality)) ?? AudioQuality.defaultQuality;
    return AppSettings(
      provider: provider,
      kugouEdition: edition,
      quality: quality,
      // Qt 只认 on/off（SettingsSchema.cpp）；未写入视为关闭。
      alternateSource: (await _store.read(keyAlternate)) == 'on',
      localCoverCache: (await _store.read(keyLocalCover)) != 'off',
      theme: await _store.read(keyTheme) ?? 'light',
      // Qt 存 full/reduced（NativeHudController.cpp），未写入视为完整动效。
      motion: (await _store.read(keyMotion)) != 'reduced',
      startupAnimation: (await _store.read(keyStartup)) == 'on',
    );
  }

  Future<void> save(AppSettings settings) async {
    await _store.write(keyProvider, settings.provider.wire);
    await _store.write(keyEdition, settings.kugouEdition);
    await _store.write(keyQuality, settings.quality.wire);
    await _store.write(keyAlternate, settings.alternateSource ? 'on' : 'off');
    await _store.write(keyLocalCover, settings.localCoverCache ? 'on' : 'off');
    await _store.write(keyTheme, settings.theme);
    await _store.write(keyMotion, settings.motion ? 'full' : 'reduced');
    await _store.write(keyStartup, settings.startupAnimation ? 'on' : 'off');
  }

  Future<void> saveTheme(String theme) => _store.write(keyTheme, theme);

  Future<void> saveQuality(AudioQuality quality) => _store.write(keyQuality, quality.wire);

  Future<void> saveProvider(MusicProvider provider) => _store.write(keyProvider, provider.wire);

  Future<void> saveKugouEdition(String edition) => _store.write(keyEdition, edition);

  Future<String?> accountId(String accountKey) => _store.read('account-id-' + accountKey);

  Future<void> saveAccount(String accountKey, {required String uid, required String nickname}) async {
    await _store.write('account-id-' + accountKey, uid);
    await _store.write('welcome-name-' + accountKey, nickname);
  }

  Future<void> clearAccount(String accountKey) async {
    await _store.remove('account-id-' + accountKey);
    await _store.remove('welcome-name-' + accountKey);
  }

  Future<List<String>> searchHistory() async {
    final raw = await _store.read(keySearchHistory);
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return List<String>.unmodifiable(decoded.whereType<String>());
      }
    } catch (_) {
      // 损坏的历史直接忽略，不阻塞启动。
    }
    return const <String>[];
  }

  Future<void> saveSearchHistory(List<String> values) =>
      _store.write(keySearchHistory, jsonEncode(values));
}
