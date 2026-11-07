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
    this.viewport,
    this.disposeProvider = true,
  });

  final SceneBackendProvider provider;
  final SceneFixture fixture;
  final SceneState state;

  /// 显式视口；为 null 时由 [LayoutBuilder] 的实际约束推导。
  final SceneViewport? viewport;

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
  int _resolveToken = 0;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant SceneSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.provider, widget.provider)) {
      if (oldWidget.disposeProvider) {
        oldWidget.provider.dispose();
      }
      _restart();
      return;
    }
    if (!identical(oldWidget.fixture, widget.fixture)) {
      _restart();
    }
  }

  void _restart() {
    _backend = null;
    _unavailable = null;
    _loading = true;
    _resolve();
  }

  Future<void> _resolve() async {
    final token = ++_resolveToken;
    try {
      final availability = await widget.provider.resolve();
      if (_disposed || token != _resolveToken) {
        return;
      }
      final backend = availability.backend;
      if (backend != null) {
        await backend.load(widget.fixture);
        if (_disposed || token != _resolveToken) {
          return;
        }
      }
      setState(() {
        _backend = backend;
        _unavailable = availability.reason;
        _loading = false;
      });
    } on SceneUnavailable catch (error) {
      if (_disposed || token != _resolveToken) {
        return;
      }
      setState(() {
        _backend = null;
        _unavailable = error;
        _loading = false;
      });
    } on SceneFixtureException catch (error) {
      _showError(token, SceneUnavailableReason.fixtureInvalid, error.toString());
    } on StateError catch (error) {
      _showError(token, SceneUnavailableReason.fixtureInvalid, error.toString());
    } catch (error) {
      _showError(token, SceneUnavailableReason.rendererNotWired, error.toString());
    }
  }

  void _showError(int token, SceneUnavailableReason reason, String detail) {
    if (_disposed || token != _resolveToken) {
      return;
    }
    setState(() {
      _backend = null;
      _unavailable = SceneUnavailable(reason, detail: detail);
      _loading = false;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _resolveToken++;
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
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final viewport = widget.viewport ??
            _viewportFrom(constraints) ??
            _viewportFromMediaQuery(context);
        final state = viewport == null
            ? widget.state
            : widget.state.copyWith(viewport: viewport);
        return backend.build(state);
      },
    );
  }

  SceneViewport? _viewportFrom(BoxConstraints constraints) {
    if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight) {
      return null;
    }
    final width = constraints.maxWidth;
    final height = constraints.maxHeight;
    if (width <= 0 || height <= 0 || !width.isFinite || !height.isFinite) {
      return null;
    }
    return SceneViewport(width: width, height: height);
  }

  SceneViewport? _viewportFromMediaQuery(BuildContext context) {
    final size = MediaQuery.maybeOf(context)?.size;
    if (size == null || size.width <= 0 || size.height <= 0) {
      return null;
    }
    return SceneViewport(width: size.width, height: size.height);
  }
}
