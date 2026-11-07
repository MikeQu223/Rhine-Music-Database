/// 组合根对 M5 [SettingsEffects] 的实现。
///
/// 只落地本进程内真实生效的偏好；平台切换、登录与缓存目录尚未接线时，
/// 通过 [notice] 如实上报，不伪造成功结果。
library;

import 'package:flutter/foundation.dart';

import '../domain/music_failure.dart';
import '../domain/provider.dart';
import '../features/settings/settings_controller.dart';

class AppSettingsEffects implements SettingsEffects {
  /// 设置值口径与 M5 目录一致：开关为 'on' / 'off'。
  static const String settingOn = 'on';

  final ValueNotifier<String> theme = ValueNotifier<String>('light');
  final ValueNotifier<bool> reducedMotion = ValueNotifier<bool>(false);
  final ValueNotifier<bool> startupAnimation = ValueNotifier<bool>(false);
  final ValueNotifier<bool> detailAutoplay = ValueNotifier<bool>(false);
  final ValueNotifier<String> singlePlayMode = ValueNotifier<String>('replace');
  final ValueNotifier<bool> alternativeSource = ValueNotifier<bool>(false);
  final ValueNotifier<AudioQuality> quality =
      ValueNotifier<AudioQuality>(AudioQuality.defaultQuality);
  final ValueNotifier<int> archiveMask = ValueNotifier<int>(50);
  final ValueNotifier<bool> discRotation = ValueNotifier<bool>(false);
  final ValueNotifier<int> replayToken = ValueNotifier<int>(0);

  /// 组合根尚未实现的宿主动作；外壳以横幅展示，避免按钮静默失效。
  final ValueNotifier<String> notice = ValueNotifier<String>('');

  @override
  void applyTheme(String value) {
    theme.value = value;
  }

  @override
  void applyMotion(String value) {
    reducedMotion.value = value == 'reduced';
  }

  @override
  void applyStartupAnimation(String value) {
    startupAnimation.value = value == settingOn;
  }

  @override
  void applyDetailAutoplay(String value) {
    detailAutoplay.value = value == settingOn;
  }

  @override
  void applySinglePlayMode(String value) {
    singlePlayMode.value = value;
  }

  @override
  void applyAlternative(String value) {
    alternativeSource.value = value == settingOn;
  }

  @override
  void applyQuality(AudioQuality value) {
    quality.value = value;
  }

  @override
  void applyArchiveMask(int strength) {
    archiveMask.value = strength;
  }

  @override
  void applyDiscRotation(String value) {
    discRotation.value = value == settingOn;
  }

  @override
  void replayStartupAnimation() {
    replayToken.value = replayToken.value + 1;
  }

  @override
  Future<void> clearCache() async {
    throw MusicFailure.unsupported('缓存目录尚未接入，本机没有可清理的缓存');
  }

  @override
  Future<void> switchProvider() async {
    notice.value = '平台切换尚未接入桥接运行时';
  }

  @override
  Future<void> login() async {
    notice.value = '登录尚未接入桥接运行时';
  }

  @override
  Future<void> logout() async {
    notice.value = '退出登录尚未接入桥接运行时';
  }

  void dismissNotice() {
    notice.value = '';
  }

  void dispose() {
    theme.dispose();
    reducedMotion.dispose();
    startupAnimation.dispose();
    detailAutoplay.dispose();
    singlePlayMode.dispose();
    alternativeSource.dispose();
    quality.dispose();
    archiveMask.dispose();
    discRotation.dispose();
    replayToken.dispose();
    notice.dispose();
  }
}
