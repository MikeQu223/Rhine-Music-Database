/// 设置控制器：读取偏好、即时应用效果、持久化并支持恢复默认。
library;

import 'dart:async';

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

  /// 下发的是运行时生效值：motion=reduced 时为 off，但偏好仍可保持 on
  /// （Qt Engine.cpp:1236）。宿主不得把这里的值反写偏好。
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
        _account = account != null && account.provider == provider
            ? account
            : null,
        _version = version,
        _commitTitle = commitTitle;

  static const String saveFailureStatus = '未能保存设置';
  static const String effectFailureStatus = '设置未能立即生效，请稍后重试';
  static const String restoreFailureStatus = '已恢复默认设置，但部分设置未能保存';
  static const String restoreEffectFailureStatus =
      '已恢复默认设置，但部分设置未能保存或立即生效';
  static const Duration loadTimeout = Duration(seconds: 8);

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
  Future<void>? _loadFuture;
  bool _clearingCache = false;
  bool _restoring = false;
  bool _disposed = false;
  String _status = '';
  String _cacheMessage = '';
  final Map<String, Future<void>> _writeQueues = <String, Future<void>>{};

  MusicProvider get provider => _provider;

  Account? get account => _account;

  String get version => _version;

  String get commitTitle => _commitTitle;

  bool get loading => _loading;

  bool get loaded => _loaded;

  bool get clearingCache => _clearingCache;

  bool get restoring => _restoring;

  String get status => _status;

  String get cacheMessage => _cacheMessage;

  bool get isDevelopmentBuild => _commitTitle.isNotEmpty;

  bool get signedIn => _account?.isSignedIn ?? false;

  List<SettingsSection> get sections => SettingsCatalog.sections;

  /// 塞壬与本地来源没有账号体系，因此不渲染登录/退出按钮。
  bool get canToggleAccount => _provider.supportsLogin;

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
        final account = _account;
        if (account == null || !account.isSignedIn) {
          return '各平台账号独立保存';
        }
        switch (account.vipLevel) {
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

  Future<void> load() {
    if (_loaded) {
      return Future<void>.value();
    }
    final inFlight = _loadFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final completer = Completer<void>();
    _loadFuture = completer.future;
    final watchdog = Timer(loadTimeout, () {
      if (completer.isCompleted) {
        return;
      }
      _fillMissingDefaults();
      _loading = false;
      _loaded = true;
      _status = '部分设置读取失败，已使用默认值';
      _notify();
      completer.complete();
    });
    unawaited(_runLoad().whenComplete(() {
      watchdog.cancel();
      _loadFuture = null;
      if (!completer.isCompleted) {
        completer.complete();
      }
    }));
    return completer.future;
  }

  Future<void> _runLoad() async {
    _loading = true;
    _notify();
    var readFailed = false;
    try {
      for (final descriptor in SettingsCatalog.descriptors) {
        if (!descriptor.persists) {
          continue;
        }
        String? stored;
        try {
          stored = await _readPreference(descriptor.preferenceKey);
        } catch (_) {
          stored = null;
          readFailed = true;
        }
        final fallback = SettingsCatalog.defaultValueFor(descriptor, _provider);
        _values[descriptor.id] = SettingsCatalog.normalizeValue(
          descriptor,
          _provider,
          stored ?? fallback,
        );
      }
    } catch (_) {
      readFailed = true;
    } finally {
      _loading = false;
      _loaded = true;
      if (readFailed) {
        _fillMissingDefaults();
        _status = '部分设置读取失败，已使用默认值';
      }
      _notify();
    }
  }

  void _fillMissingDefaults() {
    for (final descriptor in SettingsCatalog.descriptors) {
      if (!descriptor.persists || _values.containsKey(descriptor.id)) {
        continue;
      }
      _values[descriptor.id] =
          SettingsCatalog.defaultValueFor(descriptor, _provider);
    }
  }

  Future<void> setValue(String id, String value, {bool force = false}) async {
    final descriptor = descriptorOf(id);
    if (descriptor == null) {
      return;
    }
    final normalized = SettingsCatalog.normalizeValue(descriptor, _provider, value);
    if (!force && _values[id] == normalized) {
      return;
    }
    _values[id] = normalized;
    _notify();
    _apply(descriptor, normalized);
    await _persist(descriptor, normalized);
  }

  /// 拖动滑杆时只预览数值，松手后再应用与写盘。
  void previewStepper(String id, int value) {
    final descriptor = descriptorOf(id);
    if (descriptor == null) {
      return;
    }
    final normalized = SettingsCatalog.normalizeValue(descriptor, _provider, value.toString());
    if (_values[id] == normalized) {
      return;
    }
    _values[id] = normalized;
    _notify();
  }

  Future<void> setStepper(String id, int value) =>
      setValue(id, value.toString(), force: true);

  Future<void> replayStartup() async {
    try {
      _effects.replayStartupAnimation();
    } catch (_) {
      _status = effectFailureStatus;
      _notify();
    }
  }

  Future<void> clearCache() async {
    if (_clearingCache) {
      return;
    }
    _clearingCache = true;
    _status = '';
    _cacheMessage = '';
    _notify();
    try {
      await _effects.clearCache();
      _cacheMessage = '已清除';
      _status = '缓存已清除';
    } on MusicFailure catch (failure) {
      _cacheMessage = '';
      _status = '清除缓存失败：' + (failure.message.isEmpty ? failure.kind.name : failure.message);
    } catch (_) {
      _cacheMessage = '';
      _status = '清除缓存失败';
    } finally {
      _clearingCache = false;
      _notify();
    }
  }

  /// 10-12：只重置终端偏好；平台、账号、更新状态与自定义区块保持不变。
  Future<void> restoreDefaults() async {
    if (_restoring) {
      return;
    }
    _restoring = true;
    _status = '';
    _notify();
    var persistenceFailed = false;
    var effectsFailed = false;
    try {
      for (final descriptor in SettingsCatalog.restorableDescriptors(_provider)) {
        final value = SettingsCatalog.defaultValueFor(descriptor, _provider);
        _values[descriptor.id] = value;
        try {
          if (!_apply(descriptor, value)) {
            effectsFailed = true;
          }
        } catch (_) {
          effectsFailed = true;
        }
        try {
          if (!await _persist(descriptor, value)) {
            persistenceFailed = true;
          }
        } catch (_) {
          persistenceFailed = true;
        }
      }
    } finally {
      _restoring = false;
    }
    if (persistenceFailed && effectsFailed) {
      _status = restoreEffectFailureStatus;
    } else if (persistenceFailed) {
      _status = restoreFailureStatus;
    } else if (effectsFailed) {
      _status = effectFailureStatus;
    } else {
      _status = '已恢复默认设置';
    }
    _notify();
  }

  Future<void> switchProvider() => _runEffect(_effects.switchProvider);

  Future<void> login() => _runEffect(_effects.login);

  /// 登出成功后清空账号，避免卡片继续显示旧昵称与会员档位。
  /// 登录后的账号回填由宿主调用 updateProvider(provider, account: ...) 完成。
  Future<void> logout() async {
    try {
      await _effects.logout();
      if (_account == null) {
        return;
      }
      _account = null;
      _notify();
    } catch (_) {
      _status = effectFailureStatus;
      _notify();
    }
  }

  Future<void> _runEffect(Future<void> Function() effect) async {
    try {
      await effect();
    } catch (_) {
      _status = effectFailureStatus;
      _notify();
    }
  }

  /// 平台切换后清空或替换账号，并按新 provider 归一化既有偏好（音质候选会变化）。
  Future<void> updateProvider(MusicProvider provider, {Account? account}) async {
    final providerChanged = provider != _provider;
    if (!providerChanged && account == null) {
      return;
    }
    Account? nextAccount;
    if (account == null) {
      nextAccount = null;
    } else if (account.provider == provider) {
      nextAccount = account;
    } else if (!providerChanged) {
      return;
    } else {
      nextAccount = null;
    }
    if (!providerChanged && nextAccount == _account) {
      return;
    }
    _provider = provider;
    _account = nextAccount;
    _status = '';
    final pending = <Future<bool>>[];
    for (final descriptor in SettingsCatalog.descriptors) {
      if (!descriptor.persists) {
        continue;
      }
      final current = _values[descriptor.id];
      if (current == null) {
        continue;
      }
      final normalized = SettingsCatalog.normalizeValue(descriptor, provider, current);
      if (normalized.isEmpty || normalized == current) {
        continue;
      }
      _values[descriptor.id] = normalized;
      if (descriptor.providerScopedChoices) {
        _apply(descriptor, normalized);
        pending.add(_persist(descriptor, normalized));
      }
    }
    _notify();
    await Future.wait(pending);
  }

  void acknowledgeStatus() {
    if (_status.isEmpty) {
      return;
    }
    _status = '';
    _notify();
  }

  /// 应用单项设置；宿主效果异常时给出通用状态并继续完成持久化。
  bool _apply(SettingDescriptor descriptor, String value) {
    try {
      switch (descriptor.id) {
        case 'theme':
          _effects.applyTheme(value);
          return true;
        case 'motion':
          _effects.applyMotion(value);
          final discRotation = _values['disc-rotation'];
          if (discRotation != null && discRotation.isNotEmpty) {
            _effects.applyDiscRotation(_effectiveDiscRotation(discRotation));
          }
          return true;
        case 'startup-animation':
          _effects.applyStartupAnimation(value);
          return true;
        case 'detail-autoplay':
          _effects.applyDetailAutoplay(value);
          return true;
        case 'single-play-mode':
          _effects.applySinglePlayMode(value);
          return true;
        case 'alternative':
          _effects.applyAlternative(value);
          return true;
        case 'disc-rotation':
          _effects.applyDiscRotation(_effectiveDiscRotation(value));
          return true;
        case 'archive-mask':
          _effects.applyArchiveMask(int.tryParse(value) ?? 0);
          return true;
        case 'quality':
          _effects.applyQuality(AudioQuality.parse(value));
          return true;
        default:
          return true;
      }
    } catch (_) {
      _status = effectFailureStatus;
      _notify();
      return false;
    }
  }

  /// 减少动效时偏好可以保持 on，但宿主不应旋转（Qt Engine.cpp:1236）。
  String _effectiveDiscRotation(String stored) {
    if (stored != settingOn) {
      return settingOff;
    }
    return _values['motion'] == 'reduced' ? settingOff : settingOn;
  }

  Future<bool> _persist(SettingDescriptor descriptor, String value) {
    if (!descriptor.persists) {
      return Future<bool>.value(true);
    }
    final key = descriptor.preferenceKey;
    final completer = Completer<bool>();
    final previous = _writeQueues[key] ?? Future<void>.value();
    final next = previous.then((_) async {
      try {
        await _writePreference(key, value);
        completer.complete(true);
      } catch (_) {
        _status = saveFailureStatus;
        _notify();
        completer.complete(false);
      }
    });
    _writeQueues[key] = next;
    return completer.future;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }
}
