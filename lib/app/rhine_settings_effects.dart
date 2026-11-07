import '../domain/provider.dart';
import '../features/settings/settings_controller.dart';
import 'rhine_settings_state.dart';

/// 把设置页的副作用接到组合根的实际能力上。
///
/// 主题/动效等纯界面开关立即生效；账号、平台切换和启动动画重播需要真实
/// 网关或页面，未注入时返回明确错误，不伪造成功。
class RhineSettingsEffects implements SettingsEffects {
  RhineSettingsEffects({
    required RhineSettingsState state,
    required Future<void> Function() clearCache,
    Future<void> Function()? switchProvider,
    Future<void> Function()? login,
    Future<void> Function()? logout,
    void Function()? replayStartupAnimation,
  })  : _state = state,
        _clearCache = clearCache,
        _switchProvider = switchProvider,
        _login = login,
        _logout = logout,
        _replayStartup = replayStartupAnimation;

  final RhineSettingsState _state;
  final Future<void> Function() _clearCache;
  final Future<void> Function()? _switchProvider;
  final Future<void> Function()? _login;
  final Future<void> Function()? _logout;
  final void Function()? _replayStartup;

  @override
  void applyTheme(String value) => _state.applyTheme(value);

  @override
  void applyMotion(String value) => _state.applyMotion(value);

  @override
  void applyStartupAnimation(String value) =>
      _state.applyStartupAnimation(value);

  @override
  void applyDetailAutoplay(String value) => _state.applyDetailAutoplay(value);

  @override
  void applySinglePlayMode(String value) => _state.applySinglePlayMode(value);

  @override
  void applyAlternative(String value) => _state.applyAlternative(value);

  @override
  void applyQuality(AudioQuality quality) => _state.applyQuality(quality);

  @override
  void applyArchiveMask(int strength) => _state.applyArchiveMask(strength);

  @override
  void applyDiscRotation(String value) => _state.applyDiscRotation(value);

  @override
  void replayStartupAnimation() {
    final void Function()? replay = _replayStartup;
    if (replay != null) {
      replay();
      return;
    }
    _state.replayStartupAnimation();
  }

  @override
  Future<void> clearCache() => _clearCache();

  @override
  Future<void> switchProvider() => _invoke(_switchProvider, '切换平台');

  @override
  Future<void> login() => _invoke(_login, '登录');

  @override
  Future<void> logout() => _invoke(_logout, '退出登录');

  Future<void> _invoke(Future<void> Function()? action, String label) {
    if (action == null) {
      return Future<void>.error(
        UnsupportedError('$label 尚未接入组合根'),
      );
    }
    return action();
  }
}
