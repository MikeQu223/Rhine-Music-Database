/// 生产 3D 后端工厂：唯一后端是 Flutter GPU / Vulkan（flutter_scene）。
///
/// 这里只做同步装配：不初始化 `Scene`、不探测 GPU、不读取 fixture。真正的
/// 可用性探测发生在 [SceneBackendProvider.resolve]，fixture 加载发生在
/// `load`；两者都不在本工厂内执行。
///
/// 失败即关闭：入口显式启用 `rejectIncompleteFixture`，fixture 缺少实例
/// 矩阵或 draw 几何映射时直接失败，不生成 identity 伪布局；不注册 GLES
/// 后端，也不提供 2D 贴图或 Qt 回退。
library;

import '../scene/flutter_scene_vulkan_entry.dart';
import '../scene/scene_backend.dart';

/// 构造生产场景后端提供者。
///
/// 返回的 [SceneBackendProvider] 只注册一个 Vulkan 后端；Vulkan 不可用时由
/// [SceneBackendProvider.resolve] 返回不可用原因，UI 显示「3D 不可用」，不会
/// 尝试其它后端。每次调用返回新实例，不缓存全局单例；调用方持有并在
/// [SceneBackendProvider.dispose] 释放。
SceneBackendProvider createProductionSceneBackendProvider() {
  return SceneBackendProvider(
    entry: FlutterSceneVulkanEntry(rejectIncompleteFixture: true),
    probe: const FlutterGpuVulkanProbe(),
  );
}
