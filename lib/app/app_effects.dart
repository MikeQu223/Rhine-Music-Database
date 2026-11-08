/// 设置的真实副作用：主题/动效/启动动画走通知器，播放器质量与替代音源、
/// 缓存清理、平台切换与登录都交给 [SettingsRuntime] 落到真实对象。
library;

import 'package:flutter/foundation.dart';

import '../domain/domain.dart';
import '../features/settings/settings_controller.dart';

/// 由组合根实现：设置项必须真的改到队列、播放器、歌词与缓存。
abstract interface class SettingsRuntime {
  /// 立即把音质应用到播放器与后续解析请求。
  void applyQuality(AudioQuality quality);

  /// 立即切换替代音源策略。
  void applyAlternative(bool enabled);

  /// 清空网关缓存、歌词缓存与封面缓存，并停止当前播放的缓冲。
  Future<void> clearCaches();

  /// 平台切换：重建网关作用域、清空队列与浏览状态。
  Future<void> switchProvider();

  /// 打开当前平台的登录流程。
  Future<void> login();

  /// 退出当前平台账号并清空用户相关状态。
  Future<void> logout();
}

/// 设置副作用实现；[runtime] 在组合根完成控制器构造后挂载。
class AppSettingsEffects implements SettingsEffects {
  AppSettingsEffects({this.runtime});

  /// 真实副作用出口；生产组合必须挂载，否则设置写操作会抛错而不是静默 no-op。
  SettingsRuntime? runtime;

  final ValueNotifier<String> theme = ValueNotifier<String>('light');
  final ValueNotifier<bool> reducedMotion = ValueNotifier<bool>(false);
  final ValueNotifier<bool> startupAnimation = ValueNotifier<bool>(false);
  final ValueNotifier<bool> detailAutoplay = ValueNotifier<bool>(false);
  final ValueNotifier<String> singlePlayMode = ValueNotifier<String>('replace');
  final ValueNotifier<bool> alternative = ValueNotifier<bool>(false);
  final ValueNotifier<AudioQuality> quality =
      ValueNotifier<AudioQuality>(AudioQuality.defaultQuality);
  final ValueNotifier<int> archiveMask = ValueNotifier<int>(50);
  final ValueNotifier<bool> discRotation = ValueNotifier<bool>(false);
  final ValueNotifier<int> replayToken = ValueNotifier<int>(0);
  final ValueNotifier<String?> notice = ValueNotifier<String?>(null);

  /// 挂载运行时并立刻回放当前已生效的音质/替代音源状态。
  void attach(SettingsRuntime next) {
    runtime = next;
    next.applyQuality(quality.value);
    next.applyAlternative(alternative.value);
  }

  @override
  void applyTheme(String value) {
    theme.value = switch (value) {
      'dark' => 'dark',
      'system' => 'system',
      _ => 'light',
    };
  }

  @override
  void applyMotion(String value) {
    reducedMotion.value = value == 'reduced';
  }

  @override
  void applyStartupAnimation(String value) {
    startupAnimation.value = _on(value);
  }

  @override
  void applyDetailAutoplay(String value) {
    detailAutoplay.value = _on(value);
  }

  @override
  void applySinglePlayMode(String value) {
    singlePlayMode.value = value == 'append' ? 'append' : 'replace';
  }

  @override
  void applyAlternative(String value) {
    final bool enabled = _on(value);
    alternative.value = enabled;
    _requireRuntime('替代音源').applyAlternative(enabled);
  }

  @override
  void applyQuality(AudioQuality value) {
    quality.value = value;
    _requireRuntime('音质').applyQuality(value);
  }

  @override
  void applyArchiveMask(int strength) {
    archiveMask.value = strength < 0 ? 0 : (strength > 100 ? 100 : strength);
  }

  @override
  void applyDiscRotation(String value) {
    discRotation.value = _on(value);
  }

  @override
  void replayStartupAnimation() {
    replayToken.value = replayToken.value + 1;
  }

  @override
  Future<void> clearCache() async {
    await _run('清理缓存', (SettingsRuntime runtime) => runtime.clearCaches());
  }

  @override
  Future<void> switchProvider() =>
      _run('切换平台', (SettingsRuntime runtime) => runtime.switchProvider());

  @override
  Future<void> login() =>
      _run('登录', (SettingsRuntime runtime) => runtime.login());

  @override
  Future<void> logout() =>
      _run('退出登录', (SettingsRuntime runtime) => runtime.logout());

  SettingsRuntime _requireRuntime(String action) {
    final SettingsRuntime? target = runtime;
    if (target == null) {
      throw StateError('设置副作用未挂载：无法执行「' + action + '」');
    }
    return target;
  }

  Future<void> _run(
    String action,
    Future<void> Function(SettingsRuntime runtime) operation,
  ) async {
    notice.value = null;
    try {
      await operation(_requireRuntime(action));
    } on MusicFailure catch (failure) {
      notice.value = failure.message;
      rethrow;
    } catch (error) {
      notice.value = '「' + action + '」失败：' + error.toString();
      rethrow;
    }
  }

  static bool _on(String value) => value == 'on' || value == 'true';

  void dispose() {
    theme.dispose();
    reducedMotion.dispose();
    startupAnimation.dispose();
    detailAutoplay.dispose();
    singlePlayMode.dispose();
    alternative.dispose();
    quality.dispose();
    archiveMask.dispose();
    discRotation.dispose();
    replayToken.dispose();
    notice.dispose();
  }
}
