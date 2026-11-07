import '../bridge/bridge.dart';
import '../bootstrap/bootstrap.dart';
import '../data/key_value_store.dart';
import '../data/settings_store.dart';
import '../domain/provider.dart';
import '../features/accounts/accounts.dart';
import '../features/settings/settings.dart';
import 'rhine_account_gateway.dart';
import 'rhine_playback_engine.dart';
import 'rhine_preferences.dart';
import 'rhine_scene_backends.dart';
import 'rhine_settings_effects.dart';
import 'rhine_settings_state.dart';

/// 应用组合根：只装配真实存在的接口，并明确标注尚未接线的能力。
///
/// 不自动启动 Node 桥接。原生 libnode 资源、插件版本与设备验证仍受 B1/B4
/// 约束；[startBridge] 留给后续 M0 接线，调用方必须处理
/// [BridgeStartException]。
class RhineComposition {
  RhineComposition._({
    required this.preferences,
    required this.initialSettings,
    required this.settingsState,
    required this.effects,
    required this.settings,
    required this.nodeHost,
    required this.bridgeChannel,
    required this.gateway,
    required this.playback,
    required this.scene,
    required this.accountGateway,
    required this.loginGateway,
    required this.edition,
  });

  static Future<RhineComposition> load({
    KeyValueStore? preferenceStore,
    NodeHostChannel? nodeHost,
    RhinePlaybackEngine playback = const UnavailablePlaybackEngine(),
    RhineSceneBackends? scene,
    AccountGateway? accountGateway,
    LoginGateway? loginGateway,
    String version = '',
    String commitTitle = '',
  }) async {
    final RhinePreferences preferences =
        RhinePreferences(store: preferenceStore);
    final AppSettings stored = await preferences.loadSettings();
    final RhineSettingsState state =
        RhineSettingsState.fromAppSettings(stored);

    final NodeHostChannel host = nodeHost ?? MethodChannelNodeHost();
    final KugouEdition edition = KugouEdition.parse(stored.kugouEdition);
    final NodeHostBridgeChannel bridge = NodeHostBridgeChannel(
      nodeHost: host,
      environment: (NodeHostPrepared prepared) => RhineEnvironment(
        tmpDir: prepared.tmpDir,
        qqDeviceStatePath: prepared.qqStatePath,
        kugouDeviceStatePath: prepared.kugouStatePath,
        kugouEdition: edition,
      ),
    );
    final MusicGateway gateway = MusicGateway(
      channel: bridge,
      provider: stored.provider,
      edition: stored.kugouEdition,
    );

    final RhineSettingsEffects effects = RhineSettingsEffects(
      state: state,
      clearCache: () async => gateway.clearCache('设置页清缓存'),
    );
    final SettingsController controller = SettingsController(
      readPreference: preferences.read,
      writePreference: preferences.write,
      effects: effects,
      provider: stored.provider,
      version: version,
      commitTitle: commitTitle,
    );

    // SettingsController.load() 只读取/归一化，不回调 effects；组合根显式把
    // 已载入值灌入运行时快照，避免界面默认值与持久化值分叉。
    await controller.load();
    state
      ..applyTheme(controller.valueOf('theme'))
      ..applyMotion(controller.valueOf('motion'))
      ..applyStartupAnimation(controller.valueOf('startup-animation'))
      ..applyDetailAutoplay(controller.valueOf('detail-autoplay'))
      ..applySinglePlayMode(controller.valueOf('single-play-mode'))
      ..applyAlternative(controller.valueOf('alternative'))
      ..applyQuality(AudioQuality.parse(controller.valueOf('quality')))
      ..applyArchiveMask(controller.intValueOf('archive-mask'))
      ..applyDiscRotation(controller.valueOf('disc-rotation'));

    return RhineComposition._(
      preferences: preferences,
      initialSettings: stored,
      settingsState: state,
      effects: effects,
      settings: controller,
      nodeHost: host,
      bridgeChannel: bridge,
      gateway: gateway,
      playback: playback,
      scene: scene ?? RhineSceneBackends(),
      accountGateway: accountGateway ?? const UnavailableAccountGateway(),
      loginGateway: loginGateway ?? const UnavailableLoginGateway(),
      edition: edition,
    );
  }

  final RhinePreferences preferences;
  final AppSettings initialSettings;
  final RhineSettingsState settingsState;
  final RhineSettingsEffects effects;
  final SettingsController settings;
  final NodeHostChannel nodeHost;
  final NodeHostBridgeChannel bridgeChannel;
  final MusicGateway gateway;
  final RhinePlaybackEngine playback;
  final RhineSceneBackends scene;
  final AccountGateway accountGateway;
  final LoginGateway loginGateway;
  final KugouEdition edition;

  /// 手动启动 Android NodeHost；未接入原生资源的设备会抛出明确异常。
  Future<void> startBridge() => gateway.start();

  /// 释放桥接、网关与 3D 后端；应用退出时调用。
  Future<void> dispose() async {
    await gateway.dispose();
    scene.dispose();
  }
}
