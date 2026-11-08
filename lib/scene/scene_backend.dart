import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'scene_fixture.dart';
import 'scene_input.dart';
import 'scene_state.dart';
import 'scene_unavailable.dart';

/// 首版只允许 Vulkan；GLES 仅保留接口和明确不支持的实现。
enum SceneBackendKind {
  vulkan('vulkan', 'Vulkan'),
  gles('gles', 'GLES');

  const SceneBackendKind(this.wireName, this.label);

  final String wireName;
  final String label;
}

/// 场景后端契约；与计划 §3.11 保持一致。
abstract interface class SceneBackend {
  SceneBackendKind get kind;

  Future<bool> isAvailable();

  /// 加载固定 fixture；实现会先检查可用性（也可显式先调用 [isAvailable]）。
  Future<void> load(SceneFixture fixture);

  Widget build(SceneState state);

  void dispose();
}

/// Vulkan 可用性探测；设备阶段注入真实探测，静态阶段保持未接线。
///
/// 布尔结果无法区分“设备无 Vulkan”与“Flutter GPU 未启用”，因此
/// [SceneUnavailableReason.flutterGpuDisabled] 仅作为设备探针的预留原因。
/// 只有探针显式返回 false 才归为 [SceneUnavailableReason.deviceWithoutVulkan]；
/// 未配置探针属于 [SceneUnavailableReason.rendererNotWired]，不能当成设备结论。
abstract interface class SceneVulkanProbe {
  Future<bool> supportsVulkan();
}

/// 显式占位探测：M0.5 静态阶段不猜测平台 SDK，统一返回不支持。
///
/// 它不是 [VulkanSceneBackend] 的默认值；未配置探针会归为
/// [SceneUnavailableReason.rendererNotWired]。只有显式传入本占位时，
/// 才表示“静态阶段按不支持处理”，仍不是设备结论。
final class UnsupportedSceneVulkanProbe implements SceneVulkanProbe {
  const UnsupportedSceneVulkanProbe();

  @override
  Future<bool> supportsVulkan() async => false;
}

/// 设备阶段由 flutter_scene / Flutter GPU 适配层实现的渲染入口。
///
/// 本接口故意不依赖 flutter_scene 的类型：其 API 未在 M0.5 静态阶段确认，
/// 猜测 SDK 会把依赖风险带进 M0。设备验证时只替换此入口，不改
/// SceneBackend 契约。
abstract interface class VulkanSceneEntry {
  String get engineName;

  Future<void> initialize();

  Future<void> load(SceneFixture fixture);

  Widget build(SceneState state);

  void dispose();
}

/// 首版唯一注册的 3D 后端；当前只负责可用性、生命周期和渲染入口 seam。
///
/// 入口同时实现 [SceneInputSink] 时，本后端暴露 [SceneInputTarget.inputSink]，
/// 让 `SceneSurface` 只对真正有 3D 消费者的后端安装手势层。
final class VulkanSceneBackend implements SceneBackend, SceneInputTarget {
  VulkanSceneBackend({
    VulkanSceneEntry? entry,
    SceneVulkanProbe? probe,
  })  : _entry = entry,
        _probe = probe;

  final VulkanSceneEntry? _entry;

  /// 为 null 表示设备探针尚未接线；这不能被解释为“设备无 Vulkan”。
  final SceneVulkanProbe? _probe;

  SceneFixture? _fixture;
  bool _available = false;
  bool _initialized = false;
  bool _disposed = false;
  SceneUnavailable? _unavailable;
  Future<void>? _inFlightLoad;

  @override
  SceneBackendKind get kind => SceneBackendKind.vulkan;

  @override
  SceneInputSink? get inputSink {
    if (_disposed || !_available || _fixture == null) {
      return null;
    }
    final entry = _entry;
    if (entry case final SceneInputSink sink) {
      return sink;
    }
    return null;
  }

  /// 诊断入口；在 [isAvailable] 返回 false 后说明具体原因。
  SceneUnavailable? get unavailableReason => _unavailable;

  @override
  Future<bool> isAvailable() async {
    if (_disposed) {
      _available = false;
      _unavailable = const SceneUnavailable(SceneUnavailableReason.backendDisposed);
      return false;
    }
    final entry = _entry;
    if (entry == null) {
      _available = false;
      _unavailable = const SceneUnavailable(SceneUnavailableReason.rendererNotWired);
      return false;
    }
    final probe = _probe;
    if (probe == null) {
      _available = false;
      _unavailable = const SceneUnavailable(
        SceneUnavailableReason.rendererNotWired,
        detail: '未配置 Vulkan probe；占位时不能断言设备没有 Vulkan',
      );
      return false;
    }
    bool supportsVulkan;
    try {
      supportsVulkan = await probe.supportsVulkan();
    } on SceneUnavailable catch (error) {
      _available = false;
      _unavailable = error;
      return false;
    } catch (error) {
      _available = false;
      _unavailable = SceneUnavailable(
        SceneUnavailableReason.rendererNotWired,
        detail: 'Vulkan 探测失败: ' + error.toString(),
      );
      return false;
    }
    if (!supportsVulkan) {
      _available = false;
      _unavailable = const SceneUnavailable(SceneUnavailableReason.deviceWithoutVulkan);
      return false;
    }
    _available = true;
    _unavailable = null;
    return true;
  }

  @override
  Future<void> load(SceneFixture fixture) {
    final previous = _inFlightLoad;
    final future = previous == null
        ? _load(fixture)
        : previous.then<void>(
            (_) => _load(fixture),
            onError: (Object _) => _load(fixture),
          );
    _inFlightLoad = future;
    return future.whenComplete(() {
      if (identical(_inFlightLoad, future)) {
        _inFlightLoad = null;
      }
    });
  }

  Future<void> _load(SceneFixture fixture) async {
    if (_disposed) {
      throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    }
    if (!_available) {
      final available = await isAvailable();
      if (!available) {
        throw _unavailable ??
            const SceneUnavailable(SceneUnavailableReason.rendererNotWired);
      }
    }
    final entry = _entry;
    if (entry == null) {
      throw const SceneUnavailable(SceneUnavailableReason.rendererNotWired);
    }
    if (!_initialized) {
      await entry.initialize();
      if (_disposed) {
        throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
      }
      _initialized = true;
    }
    _fixture = null;
    await entry.load(fixture);
    if (_disposed) {
      throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    }
    _fixture = fixture;
  }

  @override
  Widget build(SceneState state) {
    if (_disposed) {
      return const _SceneBackendErrorSurface(
        reason: SceneUnavailableReason.backendDisposed,
      );
    }
    if (!_available || _fixture == null) {
      return _SceneBackendErrorSurface(
        reason: _unavailable?.reason ?? SceneUnavailableReason.rendererNotWired,
      );
    }
    final entry = _entry;
    if (entry == null) {
      return const _SceneBackendErrorSurface(
        reason: SceneUnavailableReason.rendererNotWired,
      );
    }
    return entry.build(state);
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _available = false;
    _fixture = null;
    _unavailable = const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    final entry = _entry;
    final pending = _inFlightLoad;
    void disposeEntry() {
      try {
        entry?.dispose();
      } catch (_) {
        // 释放失败不能掩盖已经进入的 dispose 状态。
      }
    }

    if (pending == null) {
      disposeEntry();
    } else {
      pending.then<void>(
        (_) => disposeEntry(),
        onError: (Object _) => disposeEntry(),
      );
    }
  }
}

/// GLES 仅作为接口占位；首版不注册、不加载、不构建。
final class GlesSceneBackend implements SceneBackend {
  const GlesSceneBackend();

  @override
  SceneBackendKind get kind => SceneBackendKind.gles;

  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<void> load(SceneFixture fixture) {
    throw UnimplementedError('GLES 3D 回退未实现，首版仅 Vulkan');
  }

  @override
  Widget build(SceneState state) {
    throw UnimplementedError('GLES 3D 回退未实现，首版仅 Vulkan');
  }

  @override
  void dispose() {}
}

/// [SceneBackendProvider.resolve] 的结果；可用时带 backend，不可用时带原因。
final class SceneAvailability {
  const SceneAvailability.available(SceneBackend backend)
      : backend = backend,
        reason = null;

  const SceneAvailability.unavailable(SceneUnavailable reason)
      : backend = null,
        reason = reason;

  final SceneBackend? backend;
  final SceneUnavailable? reason;

  bool get isAvailable => backend != null;
}

/// 后端注册表；首版只注册 Vulkan，GLES 不在列表中。
final class SceneBackendProvider {
  SceneBackendProvider({
    VulkanSceneEntry? entry,
    SceneVulkanProbe? probe,
  }) : _vulkan = VulkanSceneBackend(entry: entry, probe: probe);

  final VulkanSceneBackend _vulkan;

  /// 只返回已注册的后端；当前恒为单个 Vulkan。
  List<SceneBackend> get registeredBackends =>
      List<SceneBackend>.unmodifiable(<SceneBackend>[_vulkan]);

  Future<SceneAvailability> resolve() async {
    if (await _vulkan.isAvailable()) {
      return SceneAvailability.available(_vulkan);
    }
    return SceneAvailability.unavailable(
      _vulkan.unavailableReason ??
          const SceneUnavailable(SceneUnavailableReason.rendererNotWired),
    );
  }

  void dispose() {
    _vulkan.dispose();
  }
}

/// 后端自身在不可用时也必须显示明确文案，避免空白或 2D 替代。
final class _SceneBackendErrorSurface extends StatelessWidget {
  const _SceneBackendErrorSurface({required this.reason});

  final SceneUnavailableReason reason;

  @override
  Widget build(BuildContext context) {
    return SceneUnavailableView(reason: reason);
  }
}

/// “3D 不可用”占位；不包含任何 GLES、2D 或 Qt 回退入口。
final class SceneUnavailableView extends StatelessWidget {
  const SceneUnavailableView({
    super.key,
    required this.reason,
    this.detail,
  });

  final SceneUnavailableReason reason;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final diagnostic = detail ?? reason.diagnostic;
    return Semantics(
      container: true,
      label: SceneUnavailable.userMessage,
      excludeSemantics: true,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.view_in_ar_outlined, size: 40),
              const SizedBox(height: 12),
              Text(
                SceneUnavailable.userMessage,
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              if (kDebugMode) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  diagnostic,
                  style: Theme.of(context).textTheme.bodySmall,
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
