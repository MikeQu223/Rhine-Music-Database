/// 3D 场景不可用的原因与异常。
///
/// 首版仅 Vulkan。设备、驱动或 Flutter GPU 开关不满足时，UI 必须明确显示
/// [userMessage]（“3D 不可用”），而不是切换到 GLES、2D 贴图或视频。
enum SceneUnavailableReason {
  /// 设备或驱动不提供可用的 Vulkan。
  deviceWithoutVulkan('设备或驱动不提供可用的 Vulkan'),

  /// Flutter GPU 未启用，或没有强制到 Vulkan 后端。
  ///
  /// 预留：当前 [SceneVulkanProbe] 只有布尔结果，静态阶段没有产出路径；
  /// 设备探针接入后可区分该原因，不能把“未接线”误报成设备不支持。
  flutterGpuDisabled('Flutter GPU 未启用或未强制 Vulkan'),

  /// flutter_scene / Flutter GPU 的渲染入口尚未接线。
  ///
  /// M0.5 在设备上确认依赖 API 之前，保持该 seam，不猜测 SDK。
  rendererNotWired('Vulkan 渲染入口尚未接线（flutter_scene API 未确认）'),

  /// GLB、scene-fixture.json 或 slots.json 不满足固定契约。
  fixtureInvalid('3D 场景数据（GLB / fixture / slots）无效'),

  /// 后端已经释放。
  backendDisposed('3D 后端已释放');

  const SceneUnavailableReason(this.diagnostic);

  /// 供诊断面板/日志使用的说明，不替代 UI 上的“3D 不可用”。
  final String diagnostic;
}

/// 明确的 3D 不可用状态；既可作为返回值，也可作为异常抛出。
final class SceneUnavailable implements Exception {
  const SceneUnavailable(this.reason, {this.detail = ''});

  /// UI 唯一允许的 3D 缺失文案。
  static const String userMessage = '3D 不可用';

  final SceneUnavailableReason reason;

  /// 可选补充信息，例如具体缺失的 manifest 键或 fixture 字段。
  final String detail;

  String get diagnostic => detail.isEmpty ? reason.diagnostic : detail;

  @override
  String toString() => 'SceneUnavailable(${reason.name}): $diagnostic';
}
