/// 组合根：把已提交的 M1/M3/M5 模块接成可运行的最小图。
///
/// 只组真实存在的东西：内存偏好、设置控制器与账号会话控制器。桥接运行时、
/// 播放引擎、3D 渲染和远端账号都只有显式的“未接线”适配器（见
/// app_adapters.dart 与 node_host_bridge.dart）。组合根不会启动它们，也不会
/// 伪造成功；未接入能力由外壳的「运行状态」页逐条声明。
library;

import 'dart:async';

import '../bridge/bridge_types.dart';
import '../data/key_value_store.dart';
import '../features/accounts/accounts.dart';
import '../features/settings/settings.dart';
import 'app_adapters.dart';
import 'app_effects.dart';
import 'node_host_bridge.dart';

class AppComposition {
  AppComposition._({
    required this.effects,
    required this.session,
    required this.settings,
    required this.preferences,
    required this.account,
    required this.playback,
    required this.scene,
    required this.nodeHost,
  });

  /// [nodeHost] 只按 [BridgeChannel] 契约接入；默认是未接线的占位通道。
  factory AppComposition.create({BridgeChannel? nodeHost}) {
    final AppSettingsEffects effects = AppSettingsEffects();
    final InMemoryKeyValueStore preferences = InMemoryKeyValueStore();
    final SettingsController settings = SettingsController(
      readPreference: preferences.read,
      writePreference: preferences.write,
      effects: effects,
    );
    const UnsupportedAccountGateway account = UnsupportedAccountGateway();
    late final SessionController session;
    session = SessionController(
      gateway: account,
      store: MemoryAccountStore(),
      preferences: MemorySessionPreferences(),
      onScopeChanged: (AccountScope previous, AccountScope next) {
        unawaited(settings.updateProvider(next.provider, account: session.account));
      },
      onAccountChanged: (AccountScope scope) {
        unawaited(settings.updateProvider(scope.provider, account: session.account));
      },
    );
    return AppComposition._(
      effects: effects,
      session: session,
      settings: settings,
      preferences: preferences,
      account: account,
      playback: const UnsupportedAudioEngine(),
      scene: VulkanOnlySceneSelection(),
      nodeHost: nodeHost ?? const NodeHostBridgeChannel(),
    );
  }

  final AppSettingsEffects effects;
  final SessionController session;
  final SettingsController settings;

  /// 账号能力：当前恒为“不支持”，登录/刷新会返回明确失败。
  final UnsupportedAccountGateway account;

  /// 播放引擎：当前恒为“不支持”，不产生任何状态事件。
  final UnsupportedAudioEngine playback;

  /// 3D 选择：只注册 Vulkan，没有 GLES/2D/Qt 回退。
  final VulkanOnlySceneSelection scene;

  /// NodeHost 通道：只按 [BridgeChannel] 契约持有，默认是未接线的占位通道。
  ///
  /// 宿主层的接线实现（`lib/bootstrap/node_host_bridge_channel.dart`，同为
  /// [NodeHostBridgeChannel] 这个名字）实现同一契约；该目录不在本分支时占位保持
  /// 默认，状态页因此只报“未接线”。组合根不调用 [BridgeChannel.start]，也不替
  /// 宿主声明连接成功；通道的生命周期由注入方持有，组合根既不 start 也不 close。
  final BridgeChannel nodeHost;

  /// 状态页可读的接线口径；通道没有实现 [NodeHostWiring] 时返回 null。
  NodeHostWiring? get nodeHostWiring {
    // [BridgeChannel] 与 [NodeHostWiring] 互不相关，is 提升只在被测类型是变量
    // 静态类型的子类型时发生，因此先退到 Object 再测类型，避免返回 BridgeChannel?。
    final Object channel = nodeHost;
    return channel is NodeHostWiring ? channel : null;
  }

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
    await settings.updateProvider(session.provider, account: session.account);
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
    scene.dispose();
    settings.dispose();
    session.dispose();
    effects.dispose();
  }
}
