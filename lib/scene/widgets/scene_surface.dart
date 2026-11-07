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
    this.disposeProvider = false,
  });

  final SceneBackendProvider provider;
  final SceneFixture fixture;
  final SceneState state;

  /// 显式视口；为 null 时依次尝试 [SceneState.viewport]（非默认值）、
  /// [LayoutBuilder] 的实际约束、最后是 MediaQuery。
  ///
  /// [SceneState] 的默认 `landscape1920` 视为“未指定”，避免把 1920 当成固定宽度。
  final SceneViewport? viewport;

  /// 默认不释放外部注入的 provider；由本 widget 创建并希望随其释放时置 true。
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
  Future<void>? _resolveFuture;

  @override
  void initState() {
    super.initState();
    _resolveFuture = _resolve();
  }

  @override
  void didUpdateWidget(covariant SceneSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.provider, widget.provider)) {
      final oldProvider = oldWidget.provider;
      final oldResolve = _resolveFuture;
      _restart();
      if (oldWidget.disposeProvider) {
        _after(oldResolve, () => _disposeProvider(oldProvider));
      }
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
    _resolveFuture = _resolve();
  }

  void _after(Future<void>? future, void Function() action) {
    (future ?? Future<void>.value()).then<void>(
      (_) => action(),
      onError: (Object _) => action(),
    );
  }

  void _disposeProvider(SceneBackendProvider provider) {
    try {
      provider.dispose();
    } catch (_) {
      // 释放失败不应把已结束的 widget 生命周期变成未处理异常。
    }
  }

  Future<void> _resolve() async {
    final token = ++_resolveToken;
    final provider = widget.provider;
    final fixture = widget.fixture;
    SceneAvailability availability;
    try {
      availability = await provider.resolve();
    } on SceneUnavailable catch (error) {
      _showUnavailable(token, error);
      return;
    } on SceneFixtureException catch (error) {
      _showError(token, SceneUnavailableReason.fixtureInvalid, error.toString());
      return;
    } catch (error) {
      _showError(token, SceneUnavailableReason.rendererNotWired, error.toString());
      return;
    }
    if (_disposed || token != _resolveToken) {
      return;
    }
    final backend = availability.backend;
    if (backend == null) {
      _showUnavailable(
        token,
        availability.reason ??
            const SceneUnavailable(SceneUnavailableReason.rendererNotWired),
      );
      return;
    }
    try {
      await backend.load(fixture);
    } on SceneUnavailable catch (error) {
      _showUnavailable(token, error);
      return;
    } on SceneFixtureException catch (error) {
      _showError(token, SceneUnavailableReason.fixtureInvalid, error.toString());
      return;
    } catch (error) {
      _showError(token, SceneUnavailableReason.rendererNotWired, error.toString());
      return;
    }
    if (_disposed || token != _resolveToken) {
      return;
    }
    setState(() {
      _backend = backend;
      _unavailable = null;
      _loading = false;
    });
  }

  void _showUnavailable(int token, SceneUnavailable reason) {
    if (_disposed || token != _resolveToken) {
      return;
    }
    setState(() {
      _backend = null;
      _unavailable = reason;
      _loading = false;
    });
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
    final provider = widget.provider;
    final pending = _resolveFuture;
    _disposed = true;
    _resolveToken++;
    if (widget.disposeProvider) {
      _after(pending, () => _disposeProvider(provider));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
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
        // 显式参数 > SceneState 中非默认视口 > 实际约束 > MediaQuery。
        // 默认 landscape1920 视为“未指定”，避免把 1920 当成固定宽度。
        final stateViewport = widget.state.viewport;
        final explicitStateViewport =
            stateViewport == SceneViewport.landscape1920 ? null : stateViewport;
        final viewport = widget.viewport ??
            explicitStateViewport ??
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
