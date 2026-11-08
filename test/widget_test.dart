import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app.dart';
import 'package:rhine_music_database/domain/domain.dart';

/// 组合根尚未接入真实 transport 前，设置副作用必须显式失败而不是静默 no-op。
void main() {
  test('未挂载运行时：音质与替代音源设置抛错而非假装生效', () {
    final AppSettingsEffects effects = AppSettingsEffects();
    addTearDown(effects.dispose);
    expect(effects.theme.value, 'light');
    expect(effects.reducedMotion.value, isFalse);
    expect(
      () => effects.applyQuality(AudioQuality.lossless),
      throwsStateError,
    );
    expect(() => effects.applyAlternative('on'), throwsStateError);
    expect(effects.quality.value, AudioQuality.defaultQuality);
  });

  test('挂载运行时后回放当前音质与替代音源，并转发后续修改', () {
    final AppSettingsEffects effects = AppSettingsEffects();
    addTearDown(effects.dispose);
    final _RecordingRuntime runtime = _RecordingRuntime();
    effects.attach(runtime);
    expect(runtime.qualities, <AudioQuality>[AudioQuality.defaultQuality]);
    expect(runtime.alternatives, <bool>[false]);

    effects.applyQuality(AudioQuality.hires);
    effects.applyAlternative('on');
    expect(runtime.qualities.last, AudioQuality.hires);
    expect(runtime.alternatives.last, isTrue);

    effects.applyMotion('reduced');
    expect(effects.reducedMotion.value, isTrue);
    effects.applyStartupAnimation('on');
    expect(effects.startupAnimation.value, isTrue);
    effects.applyArchiveMask(480);
    expect(effects.archiveMask.value, 100);
  });

  test('缓存清理、切换平台与登录都转发到运行时', () async {
    final AppSettingsEffects effects = AppSettingsEffects();
    addTearDown(effects.dispose);
    final _RecordingRuntime runtime = _RecordingRuntime();
    effects.attach(runtime);
    await effects.clearCache();
    await effects.switchProvider();
    await effects.login();
    await effects.logout();
    expect(runtime.calls, <String>['clear', 'switch', 'login', 'logout']);
  });
}

class _RecordingRuntime implements SettingsRuntime {
  final List<AudioQuality> qualities = <AudioQuality>[];
  final List<bool> alternatives = <bool>[];
  final List<String> calls = <String>[];

  @override
  void applyQuality(AudioQuality quality) => qualities.add(quality);

  @override
  void applyAlternative(bool enabled) => alternatives.add(enabled);

  @override
  Future<void> clearCaches() async => calls.add('clear');

  @override
  Future<void> switchProvider() async => calls.add('switch');

  @override
  Future<void> login() async => calls.add('login');

  @override
  Future<void> logout() async => calls.add('logout');
}
