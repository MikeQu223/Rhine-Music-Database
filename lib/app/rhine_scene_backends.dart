import 'package:flutter/material.dart';

import '../scene/scene.dart';
import '../ui/core/components/rhine_components.dart';

/// 首版只登记 Vulkan 后端；GLES 不在注册表里，也不提供 2D/Qt 回退。
class RhineSceneBackends {
  RhineSceneBackends({
    VulkanSceneEntry? entry,
    SceneVulkanProbe probe = const UnsupportedSceneVulkanProbe(),
  }) : _provider = SceneBackendProvider(entry: entry, probe: probe);

  final SceneBackendProvider _provider;

  List<SceneBackend> get registeredBackends => _provider.registeredBackends;

  Future<SceneAvailability> resolve() => _provider.resolve();

  void dispose() => _provider.dispose();
}

/// 舞台区域的可用性展示。
///
/// “渲染入口未接线”是工程缺口，不是设备没有 Vulkan，所以不能显示
/// “3D 不可用”；只有设备/驱动/Flutter GPU 原因才交给 [SceneUnavailableView]。
class RhineSceneStage extends StatefulWidget {
  const RhineSceneStage({super.key, required this.backends});

  final RhineSceneBackends backends;

  @override
  State<RhineSceneStage> createState() => _RhineSceneStageState();
}

class _RhineSceneStageState extends State<RhineSceneStage> {
  late Future<SceneAvailability> _availability;

  @override
  void initState() {
    super.initState();
    _availability = widget.backends.resolve();
  }

  void _reload() {
    setState(() {
      _availability = widget.backends.resolve();
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<SceneAvailability>(
      future: _availability,
      builder: (BuildContext context, AsyncSnapshot<SceneAvailability> snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const RhineLoadingState(label: '检查 3D 后端');
        }
        if (snapshot.hasError) {
          return RhineErrorState(
            title: '3D 状态未知',
            message: '查询 Vulkan 后端失败：${snapshot.error}',
            onRetry: _reload,
          );
        }
        final SceneAvailability? availability = snapshot.data;
        if (availability == null) {
          return const RhineLoadingState(label: '检查 3D 后端');
        }
        if (availability.isAvailable) {
          final SceneBackend backend = availability.backend!;
          return RhineEmptyState(
            title: '${backend.kind.label} 后端已注册',
            message: '渲染入口已就绪，等待 M0.5 载入 SceneFixture；本入口不会退回 GLES 或 2D。',
            icon: Icons.view_in_ar_outlined,
          );
        }
        final SceneUnavailable reason = availability.reason!;
        if (reason.reason == SceneUnavailableReason.rendererNotWired) {
          return const RhineEmptyState(
            title: '3D 渲染器尚未接入',
            message: 'M0.5 在设备上确认 flutter_scene API 之前，舞台保持空白；不会降级为 GLES 或 2D 贴图。',
            icon: Icons.view_in_ar_outlined,
          );
        }
        return SceneUnavailableView(
          reason: reason.reason,
          detail: reason.detail.isEmpty ? null : reason.detail,
        );
      },
    );
  }
}
