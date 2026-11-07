/// 组合根的显式“未接线”适配器。
///
/// 每个适配器只有一种诚实状态：能力不存在。它们不返回假数据、不伪造成功，
/// 也不会静默降级到 GLES / 2D / Qt 或别的播放器。真实实现就位时，替换这里的
/// 类即可，页面与外壳不需要改。
library;

import '../domain/models/account.dart';
import '../domain/music_failure.dart';
import '../features/accounts/accounts.dart';
import '../features/playback/playback.dart';
import '../scene/scene.dart';

/// 账号：仓库里没有 LoginGateway，远端账号能力一律显式不支持。
final class UnsupportedAccountGateway implements AccountGateway {
  const UnsupportedAccountGateway();

  static const String reason = '账号后端尚未接入桥接运行时：仓库里没有 LoginGateway 实现';

  @override
  Future<Account> fetchAccount(AccountScope scope) async {
    throw MusicFailure.unsupported(reason);
  }

  /// 不做“静默成功”：远端会话没有失效，就不该报告已退出。
  @override
  Future<void> logout(AccountScope scope) async {
    throw MusicFailure.unsupported(reason);
  }
}

/// 播放：just_audio / audio_service 只在 pubspec 里占位，没有引擎可用。
final class UnsupportedAudioEngine implements AudioEngine {
  const UnsupportedAudioEngine();

  static const String reason =
      '播放引擎尚未接入：just_audio / audio_service 只有 pubspec 占位，没有适配器';

  /// 没有引擎就没有状态事件；上层不会收到伪造的 position / playing。
  @override
  Stream<AudioEngineStatus> get statusStream => Stream<AudioEngineStatus>.empty();

  @override
  Future<void> load(AudioRequest request) async {
    throw MusicFailure.unsupported(reason);
  }

  @override
  Future<void> play() async {
    throw MusicFailure.unsupported(reason);
  }

  @override
  Future<void> pause() async {
    throw MusicFailure.unsupported(reason);
  }

  @override
  Future<void> seek(Duration position) async {
    throw MusicFailure.unsupported(reason);
  }

  @override
  Future<void> stop() async {
    throw MusicFailure.unsupported(reason);
  }

  @override
  Future<void> dispose() async {}
}

/// 3D：首版唯一入口是 [SceneBackendProvider]，它只注册 Vulkan。
///
/// [SceneBackendKind.gles]、2D 贴图和 Qt 渲染都没有入口；需要别的后端时请显式
/// 失败，而不是回退。渲染入口（[VulkanSceneEntry]）尚未实现，所以
/// [resolve] 现在只会给出 rendererNotWired。
final class VulkanOnlySceneSelection {
  VulkanOnlySceneSelection({
    VulkanSceneEntry? entry,
    SceneVulkanProbe probe = const UnsupportedSceneVulkanProbe(),
  }) : provider = SceneBackendProvider(entry: entry, probe: probe);

  static const String fallbackPolicy = '仅 Vulkan：GLES、2D 贴图与 Qt 回退都是显式不支持';

  static const String reason =
      '首版没有 VulkanSceneEntry 实现：flutter_scene / Flutter GPU 的 API 未确认，'
      '渲染入口未接线';

  /// 交给 SceneSurface 的唯一后端提供者；组合根不缓存第二个后端。
  final SceneBackendProvider provider;

  SceneBackendKind get kind => SceneBackendKind.vulkan;

  /// 唯一可用的后端列表（恒为一个 Vulkan），供状态页如实展示。
  List<SceneBackend> get registeredBackends => provider.registeredBackends;

  Future<SceneAvailability> resolve() => provider.resolve();

  void dispose() => provider.dispose();
}
