import 'package:flutter/material.dart';

import '../scene_backend.dart';
import '../scene_fixture.dart';
import '../scene_state.dart';
import '../scene_unavailable.dart';

/// 场景渲染区域：解析可用性、加载固定 fixture，再交给唯一注册的 Vulkan 后端。
///
/// 不可用时只显示 [SceneUnavailableView]，不切换到 GLES、2D 贴图或视频。
class SceneSurface extends StatefulWidget {
  const SceneSurface({
    super.key,
    required this.provider,
    required this.fixture,
    required this.state,
    this.disposeProvider = true,
  });

  final SceneBackendProvider provider;
  final SceneFixture fixture;
  final SceneState state;

  /// 默认由本 widget 释放 provider；外部共享时置 false。
  final bool disposeProvider;

  @override
  State<SceneSurface> createState() => _SceneSurfaceState();
}

class _SceneSurfaceState extends State<SceneSurface> {
  SceneBackend? _backend;
  SceneUnavailable? _unavailable;
  bool _loading = true;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    try {
      final availability = await widget.provider.resolve();
      final backend = availability.backend;
      if (backend != null) {
        await backend.load(widget.fixture);
      }
      if (_disposed) {
        return;
      }
      setState(() {
        _backend = backend;
        _unavailable = availability.reason;
        _loading = false;
      });
    } on SceneUnavailable catch (error) {
      if (_disposed) {
        return;
      }
      setState(() {
        _backend = null;
        _unavailable = error;
        _loading = false;
      });
    } catch (error) {
      if (_disposed) {
        return;
      }
      setState(() {
        _backend = null;
        _unavailable = SceneUnavailable(
          SceneUnavailableReason.fixtureInvalid,
          detail: error.toString(),
        );
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (widget.disposeProvider) {
      widget.provider.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SizedBox.expand(
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final backend = _backend;
    if (backend == null) {
      final unavailable = _unavailable;
      return SceneUnavailableView(
        reason: unavailable?.reason ?? SceneUnavailableReason.rendererNotWired,
        detail: unavailable?.diagnostic,
      );
    }
    return backend.build(widget.state);
  }
}
