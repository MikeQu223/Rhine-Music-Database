import 'package:flutter/material.dart';

import '../data/settings_store.dart';
import '../domain/provider.dart';

/// 组合根持有的运行时设置快照。
///
/// 这里只表达“已经应用到界面”的值；持久化仍由 [SettingsController] 通过
/// 偏好写入完成，两者不互相冒充。
class RhineSettingsState extends ChangeNotifier {
  RhineSettingsState({
    ThemeMode themeMode = ThemeMode.system,
    bool reducedMotion = false,
    bool startupAnimation = false,
    AudioQuality quality = AudioQuality.defaultQuality,
    bool alternativeSource = false,
    bool detailAutoplay = false,
    String singlePlayMode = 'replace',
    int archiveMask = 50,
    bool discRotation = false,
  })  : _themeMode = themeMode,
        _reducedMotion = reducedMotion,
        _startupAnimation = startupAnimation,
        _quality = quality,
        _alternativeSource = alternativeSource,
        _detailAutoplay = detailAutoplay,
        _singlePlayMode = singlePlayMode,
        _archiveMask = archiveMask,
        _discRotation = discRotation;

  factory RhineSettingsState.fromAppSettings(AppSettings settings) {
    return RhineSettingsState(
      themeMode: themeModeOf(settings.theme),
      reducedMotion: !settings.motion,
      startupAnimation: settings.startupAnimation,
      quality: settings.quality,
      alternativeSource: settings.alternateSource,
    );
  }

  ThemeMode _themeMode;
  bool _reducedMotion;
  bool _startupAnimation;
  AudioQuality _quality;
  bool _alternativeSource;
  bool _detailAutoplay;
  String _singlePlayMode;
  int _archiveMask;
  bool _discRotation;
  int _startupReplayToken = 0;

  ThemeMode get themeMode => _themeMode;

  bool get reducedMotion => _reducedMotion;

  bool get startupAnimation => _startupAnimation;

  AudioQuality get quality => _quality;

  bool get alternativeSource => _alternativeSource;

  bool get detailAutoplay => _detailAutoplay;

  String get singlePlayMode => _singlePlayMode;

  int get archiveMask => _archiveMask;

  bool get discRotation => _discRotation;

  int get startupReplayToken => _startupReplayToken;

  static ThemeMode themeModeOf(String value) {
    switch (value) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      case 'system':
        return ThemeMode.system;
      default:
        return ThemeMode.system;
    }
  }

  void applyTheme(String value) {
    _setThemeMode(themeModeOf(value));
  }

  void _setThemeMode(ThemeMode next) {
    if (_themeMode == next) {
      return;
    }
    _themeMode = next;
    notifyListeners();
  }

  void applyMotion(String value) {
    _setReducedMotion(value == 'reduced');
  }

  void _setReducedMotion(bool next) {
    if (_reducedMotion == next) {
      return;
    }
    _reducedMotion = next;
    notifyListeners();
  }

  void applyStartupAnimation(String value) {
    _setStartupAnimation(value == 'on');
  }

  void _setStartupAnimation(bool next) {
    if (_startupAnimation == next) {
      return;
    }
    _startupAnimation = next;
    notifyListeners();
  }

  void applyDetailAutoplay(String value) {
    final bool next = value == 'on';
    if (_detailAutoplay == next) {
      return;
    }
    _detailAutoplay = next;
    notifyListeners();
  }

  void applySinglePlayMode(String value) {
    if (_singlePlayMode == value) {
      return;
    }
    _singlePlayMode = value;
    notifyListeners();
  }

  void applyAlternative(String value) {
    final bool next = value == 'on';
    if (_alternativeSource == next) {
      return;
    }
    _alternativeSource = next;
    notifyListeners();
  }

  void applyQuality(AudioQuality quality) {
    if (_quality == quality) {
      return;
    }
    _quality = quality;
    notifyListeners();
  }

  void applyArchiveMask(int value) {
    final int next = value < 0 ? 0 : (value > 100 ? 100 : value);
    if (_archiveMask == next) {
      return;
    }
    _archiveMask = next;
    notifyListeners();
  }

  void applyDiscRotation(String value) {
    final bool next = value == 'on';
    if (_discRotation == next) {
      return;
    }
    _discRotation = next;
    notifyListeners();
  }

  void replayStartupAnimation() {
    _startupReplayToken += 1;
    notifyListeners();
  }
}
