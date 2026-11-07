/// 组合根：把已提交的 M1/M3/M5 模块接成可运行的最小图。
///
/// 当前只使用内存存储：宿主目录与桥接运行时尚不可用，因此偏好与账号
/// 不落盘，也不创建真实网关；未接入能力由外壳的「运行状态」页列出。
library;

import '../data/key_value_store.dart';
import '../domain/models/account.dart';
import '../domain/music_failure.dart';
import '../features/accounts/accounts.dart';
import '../features/settings/settings.dart';
import 'app_effects.dart';

/// 尚未接入真实桥接时的账号网关：恢复账号一律按“不支持”上报。
class AppAccountGateway implements AccountGateway {
  const AppAccountGateway();

  @override
  Future<Account> fetchAccount(AccountScope scope) async {
    throw MusicFailure.unsupported('账号后端尚未接入桥接运行时');
  }

  @override
  Future<void> logout(AccountScope scope) async {}
}

class AppComposition {
  AppComposition._({
    required this.effects,
    required this.session,
    required this.settings,
    required this.preferences,
  });

  factory AppComposition.create() {
    final AppSettingsEffects effects = AppSettingsEffects();
    final InMemoryKeyValueStore preferences = InMemoryKeyValueStore();
    final SettingsController settings = SettingsController(
      readPreference: preferences.read,
      writePreference: preferences.write,
      effects: effects,
    );
    late final SessionController session;
    session = SessionController(
      gateway: const AppAccountGateway(),
      store: MemoryAccountStore(),
      preferences: MemorySessionPreferences(),
      onScopeChanged: (AccountScope previous, AccountScope next) {
        settings.updateProvider(next.provider, account: session.account);
      },
      onAccountChanged: (AccountScope scope) {
        settings.updateProvider(scope.provider, account: session.account);
      },
    );
    return AppComposition._(
      effects: effects,
      session: session,
      settings: settings,
      preferences: preferences,
    );
  }

  final AppSettingsEffects effects;
  final SessionController session;
  final SettingsController settings;

  /// 组合根当前使用的键值存储；内存实现，宿主目录注入后可替换为文件实现。
  final InMemoryKeyValueStore preferences;

  bool _bootstrapped = false;

  Future<void> bootstrap() async {
    if (_bootstrapped) {
      return;
    }
    _bootstrapped = true;
    await session.initialize();
    await settings.load();
    settings.updateProvider(session.provider, account: session.account);
    await _syncVisualPreferences();
  }

  /// M5 的 [SettingsController.load] 只回填数值、不触发 apply；
  /// 组合根补一次，让已保存的主题/动效/开场动画在首帧就生效。
  Future<void> _syncVisualPreferences() async {
    for (final String id in const <String>['theme', 'motion', 'startup-animation']) {
      final String value = settings.valueOf(id);
      if (value.isNotEmpty) {
        await settings.setValue(id, value);
      }
    }
  }

  void dispose() {
    settings.dispose();
    session.dispose();
    effects.dispose();
  }
}
