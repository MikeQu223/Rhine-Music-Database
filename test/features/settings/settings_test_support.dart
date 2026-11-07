/// 设置测试共用的偏好存储与效果替身。
library;

import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/settings/settings_controller.dart';

class MockPreferenceStore {
  MockPreferenceStore([Map<String, String>? initial])
      : values = Map<String, String>.from(initial ?? const <String, String>{});

  final Map<String, String> values;
  int reads = 0;
  int writes = 0;
  Object? readError;
  Object? writeError;

  Future<String?> read(String key) async {
    reads += 1;
    final error = readError;
    if (error != null) {
      throw error;
    }
    return values[key];
  }

  Future<void> write(String key, String value) async {
    writes += 1;
    final error = writeError;
    if (error != null) {
      throw error;
    }
    values[key] = value;
  }
}

class MockSettingsEffects implements SettingsEffects {
  final List<String> applied = <String>[];
  Object? cacheError;
  int replays = 0;
  int switches = 0;
  int logins = 0;
  int logouts = 0;
  int cacheClears = 0;

  @override
  void applyTheme(String value) => applied.add('theme:' + value);

  @override
  void applyMotion(String value) => applied.add('motion:' + value);

  @override
  void applyStartupAnimation(String value) => applied.add('startup:' + value);

  @override
  void applyDetailAutoplay(String value) => applied.add('autoplay:' + value);

  @override
  void applySinglePlayMode(String value) => applied.add('single:' + value);

  @override
  void applyAlternative(String value) => applied.add('alternative:' + value);

  @override
  void applyQuality(AudioQuality quality) => applied.add('quality:' + quality.wire);

  @override
  void applyArchiveMask(int strength) => applied.add('mask:' + strength.toString());

  @override
  void applyDiscRotation(String value) => applied.add('disc:' + value);

  @override
  void replayStartupAnimation() {
    replays += 1;
  }

  @override
  Future<void> clearCache() async {
    cacheClears += 1;
    final error = cacheError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<void> switchProvider() async {
    switches += 1;
  }

  @override
  Future<void> login() async {
    logins += 1;
  }

  @override
  Future<void> logout() async {
    logouts += 1;
  }
}

SettingsController buildSettingsController({
  required MockPreferenceStore store,
  required MockSettingsEffects effects,
  MusicProvider provider = MusicProvider.netease,
  Account? account,
}) =>
    SettingsController(
      readPreference: store.read,
      writePreference: store.write,
      effects: effects,
      provider: provider,
      account: account,
      version: '0.1.0',
      commitTitle: 'build: 初始化 Flutter 项目结构并配置 Android 平台',
    );
