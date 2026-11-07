/// 设置控制器：读取偏好、即时应用效果、持久化并支持恢复默认。
library;

import 'package:flutter/foundation.dart';

import '../../domain/domain.dart';
import 'settings_catalog.dart';
import 'settings_models.dart';

/// 设置页依赖的宿主能力。仓储、播放器、缓存与平台通道由组合根实现，
/// M5 不重复建设，只声明自己需要的动作。
abstract class SettingsEffects {
  void applyTheme(String value);
  void applyMotion(String value);
  void applyStartupAnimation(String value);
  void applyDetailAutoplay(String value);
  void applySinglePlayMode(String value);
  void applyAlternative(String value);
  void applyQuality(AudioQuality quality);
  void applyArchiveMask(int strength);
  void applyDiscRotation(String value);
  void replayStartupAnimation();
  Future<void> clearCache();
  Future<void> switchProvider();
  Future<void> login();
  Future<void> logout();
}

typedef PreferenceReader = Future<String?> Function(String key);
typedef PreferenceWriter = Future<void> Function(String key, String value);

class SettingsController extends ChangeNotifier {
  SettingsController({
    required PreferenceReader readPreference,
    required PreferenceWriter writePreference,
    required SettingsEffects effects,
    MusicProvider provider = MusicProvider.netease,
    Account? account,
    String version = '',
    String commitTitle = '',
  })  : _readPreference = readPreference,
        _writePreference = writePreference,
        _effects = effects,
        _provider = provider,
        _account = account,
        _version = version,
        _commitTitle = commitTitle;

  static const String saveFailureStatus = '未能保存设置';

  final PreferenceReader _readPreference;
  final PreferenceWriter _writePreference;
  final SettingsEffects _effects;
  final String _version;
  final String _commitTitle;

  MusicProvider _provider;
  Account? _account;
  final Map<String, String> _values = <String, String>{};
  bool _loading = true;
  bool _loaded = false;
  bool _clearingCache = false;
  String _status = '';
  String _cacheMessage = '';

  MusicProvider get provider => _provider;

  Account? get account => _account;

  String get version => _version;

  String get commitTitle => _commitTitle;

  bool get loading => _loading;

  bool get loaded => _loaded;

  bool get clearingCache => _clearingCache;

  String get status => _status;

  String get cacheMessage => _cacheMessage;

  bool get isDevelopmentBuild => _commitTitle.isNotEmpty;

  bool get signedIn => _account?.isSignedIn ?? false;

  List<SettingsSection> get sections => SettingsCatalog.sections;

  /// 塞壬没有账号体系，因此不渲染登录/退出按钮。
  bool get canToggleAccount => _provider != MusicProvider.siren;

  String get providerTitle => _provider.name.toUpperCase() + ' · ' + _provider.displayName;

  String get accountLabel {
    if (_provider == MusicProvider.siren) {
      return '塞壬唱片';
    }
    final account = _account;
    if (account == null || !account.isSignedIn) {
      return '未登录';
    }
    final nickname = account.nickname.trim();
    return nickname.isEmpty ? account.displayName : nickname;
  }

  String get providerNote {
    switch (_provider) {
      case MusicProvider.siren:
        return '官网曲库 / 无需登录';
      case MusicProvider.qq:
        switch (_account?.vipLevel) {
          case 'free':
            return '免费账号';
          case 'green':
            return '绿钻会员';
          case 'super':
            return '超级会员';
          default:
            return '会员状态未知';
        }
      case MusicProvider.netease:
      case MusicProvider.kugou:
      case MusicProvider.local:
        return '各平台账号独立保存';
    }
  }

  SettingDescriptor? descriptorOf(String id) {
    for (final descriptor in SettingsCatalog.descriptors) {
      if (descriptor.id == id) {
        return descriptor;
      }
    }
    return null;
  }

  List<SettingDescriptor> rowsOf(SettingsSectionId section) =>
      SettingsCatalog.descriptorsFor(section, _provider);

  String valueOf(String id) => _values[id] ?? '';

  int intValueOf(String id) => int.tryParse(_values[id] ?? '') ?? 0;

  bool isOn(String id) => valueOf(id) == settingOn;

  List<SettingChoice> choicesOf(String id) {
    final descriptor = descriptorOf(id);
    if (descriptor == null) {
      return const <SettingChoice>[];
    }
    return SettingsCatalog.choicesFor(descriptor, _provider);
  }

  String labelOf(String id) {
    final descriptor = descriptorOf(id);
    if (descriptor == null) {
      return '';
    }
    return SettingsCatalog.labelForValue(descriptor, _provider, valueOf(id));
  }

  Future<void> load() async {
    if (_loaded) {
      return;
    }
    _loading = true;
    notifyListeners();
    for (final descriptor in SettingsCatalog.descriptors) {
      if (!descriptor.persists) {
        continue;
      }
      String? stored;
      try {
        stored = await _readPreference(descriptor.preferenceKey);
      } catch (_) {
        stored = null;
      }
      final fallback = SettingsCatalog.defaultValueFor(descriptor, _provider);
      _values[descriptor.id] =
          SettingsCatalog.normalizeValue(descriptor, _provider, stored ?? fallback);
    }
    _loading = false;
    _loaded = true;
    notifyListeners();
  }

  Future<void> setValue(String id, String value) async {
    final descriptor = descriptorOf(id);
    if (descriptor == null) {
      return;
    }
    final normalized = SettingsCatalog.normalizeValue(descriptor, _provider, value);
    _values[id] = normalized;
    notifyListeners();
    _apply(descriptor, normalized);
    await _persist(descriptor, normalized);
  }

  Future<void> setStepper(String id, int value) => setValue(id, value.toString());

  Future<void> replayStartup() async {
    _effects.replayStartupAnimation();
  }

  Future<void> clearCache() async {
    if (_clearingCache) {
      return;
    }
    _clearingCache = true;
    _status = '';
    notifyListeners();
    try {
      await _effects.clearCache();
      _cacheMessage = '已清除';
      _status = '缓存已清除';
    } on MusicFailure catch (failure) {
      _status = '清除缓存失败：' + (failure.message.isEmpty ? failure.kind.name : failure.message);
    } catch (_) {
      _status = '清除缓存失败';
    } finally {
      _clearingCache = false;
      notifyListeners();
    }
  }

  /// 10-12：只重置终端偏好；平台、账号、更新状态与自定义区块保持不变。
  Future<void> restoreDefaults() async {
    for (final descriptor in SettingsCatalog.restorableDescriptors(_provider)) {
      final value = SettingsCatalog.defaultValueFor(descriptor, _provider);
      _values[descriptor.id] = value;
      _apply(descriptor, value);
      await _persist(descriptor, value);
    }
    _status = '已恢复默认设置';
    notifyListeners();
  }

  Future<void> switchProvider() => _effects.switchProvider();

  Future<void> login() => _effects.login();

  Future<void> logout() => _effects.logout();

  /// 平台切换后按新 provider 重新归一化既有偏好（音质候选会变化）。
  void updateProvider(MusicProvider provider, {Account? account}) {
    if (provider == _provider && account == _account) {
      return;
    }
    _provider = provider;
    if (account != null) {
      _account = account;
    }
    for (final descriptor in SettingsCatalog.descriptors) {
      if (!descriptor.persists) {
        continue;
      }
      final current = _values[descriptor.id];
      if (current == null) {
        continue;
      }
      _values[descriptor.id] = SettingsCatalog.normalizeValue(descriptor, provider, current);
    }
    _status = '';
    notifyListeners();
  }

  void acknowledgeStatus() {
    if (_status.isEmpty) {
      return;
    }
    _status = '';
    notifyListeners();
  }

  void _apply(SettingDescriptor descriptor, String value) {
    switch (descriptor.id) {
      case 'theme':
        _effects.applyTheme(value);
        return;
      case 'motion':
        _effects.applyMotion(value);
        return;
      case 'startup-animation':
        _effects.applyStartupAnimation(value);
        return;
      case 'detail-autoplay':
        _effects.applyDetailAutoplay(value);
        return;
      case 'single-play-mode':
        _effects.applySinglePlayMode(value);
        return;
      case 'alternative':
        _effects.applyAlternative(value);
        return;
      case 'disc-rotation':
        _effects.applyDiscRotation(value);
        return;
      case 'archive-mask':
        _effects.applyArchiveMask(int.tryParse(value) ?? 0);
        return;
      case 'quality':
        _effects.applyQuality(AudioQuality.parse(value));
        return;
      default:
        return;
    }
  }

  Future<void> _persist(SettingDescriptor descriptor, String value) async {
    if (!descriptor.persists) {
      return;
    }
    try {
      await _writePreference(descriptor.preferenceKey, value);
    } catch (_) {
      _status = saveFailureStatus;
      notifyListeners();
    }
  }
}
