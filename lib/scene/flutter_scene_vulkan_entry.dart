import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart'
    show BoxDecoration, Color, DecoratedBox, EdgeInsets, IgnorePointer, Padding, Positioned, Stack, StackFit, Text, TextStyle, Widget;
import 'package:flutter_gpu/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'flutter_scene_fixture_camera.dart';
import 'scene_backend.dart';
import 'scene_fixture.dart';
import 'scene_input.dart';
import 'scene_state.dart';
import 'scene_unavailable.dart';

/// 仅 Android + Flutter GPU 的 Vulkan 代理探测。
///
/// SDK 没有 backend 枚举；doesSupportFramebufferRenderMipmap 只是当前
/// Flutter GPU 上下文能力，不能证明 release Vulkan 后端。非 Android 直接
/// false，异常也 false。构造本对象不访问 GPU。
final class FlutterGpuVulkanProbe implements SceneVulkanProbe {
  const FlutterGpuVulkanProbe();

  @override
  Future<bool> supportsVulkan() async {
    if (!Platform.isAndroid) {
      return false;
    }
    try {
      return gpu.gpuContext.doesSupportFramebufferRenderMipmap;
    } catch (_) {
      return false;
    }
  }
}

/// 一条 draw 的实际候选映射；只记录已构造的 node，不声称实例矩阵完整。
final class SceneDrawBinding {
  SceneDrawBinding({
    required this.draw,
    required this.asset,
    required this.mesh,
    required this.node,
    required this.matrixCount,
  });

  final SceneDrawRecord draw;
  final String asset;
  final int mesh;
  final Node node;
  final int matrixCount;
}

/// flutter_scene 0.24.3 的真实候选入口。
///
/// 构造不触碰 GPU；只有 [initialize] 才创建 Scene 并加载共享 shader。
/// [load] 只导入两个固定 GLB，按 fixture draw 表构造 per-draw 节点，
/// 不把 imported GLB root 当作 fixture 布局。[build] 只修改已有
/// Scene/Camera，不按 moment 重建 GPU engine。
final class FlutterSceneVulkanEntry implements VulkanSceneEntry, SceneInputSink {
  FlutterSceneVulkanEntry({
    SceneVulkanProbe? probe,
    this.rejectIncompleteFixture = true,
  }) : _probe = probe ?? const FlutterGpuVulkanProbe();

  final SceneVulkanProbe _probe;

  /// 为 true（默认，fail-closed）时，fixture 缺少实例矩阵或 draw 几何
  /// 映射会在 load 明确失败；只有显式传 false 才进入候选检查视图，
  /// 且 build 会持续显示不完整数据提示，生产组合根不得使用该模式。
  final bool rejectIncompleteFixture;

  Future<void>? _initializeFuture;
  Scene? _scene;
  SceneView? _view;
  FixtureCamera? _camera;
  Node? _modelRoot;
  Node? _cassetteRoot;
  Node? _assemblyRoot;
  Node? _coverPivot;
  Node? _discPivot;
  final List<SceneDrawBinding> _bindings = <SceneDrawBinding>[];
  final List<SceneDrawRecord> _unmappedDraws = <SceneDrawRecord>[];
  String? _selectedSlotId;
  int _loadGeneration = 0;
  bool _disposed = false;
  bool _loaded = false;
  bool _fixtureComplete = false;

  @override
  String get engineName => 'flutter_scene 0.24.3 / Flutter GPU (Vulkan proxy)';

  bool get isLoaded => _loaded;

  /// 只有每条 draw 都有几何映射、且要求的实例矩阵都存在时才为 true。
  bool get isFixtureComplete => _loaded && _fixtureComplete;

  /// 仍被映射但没有输入实例矩阵的 draw；build 不会把它说成完整 fixture。
  List<SceneDrawBinding> get missingInstanceMatrixDraws =>
      List<SceneDrawBinding>.unmodifiable(
        _bindings.where(
          (binding) => binding.draw.instanced && binding.matrixCount == 0,
        ),
      );

  String get fixtureDiagnostic {
    if (!_loaded) {
      return '候选入口尚未 load fixture';
    }
    if (isFixtureComplete) {
      return 'fixture draw 映射完整';
    }
    return '候选检查视图：'
        '${missingInstanceMatrixDraws.length} 条 draw 缺少实例矩阵，'
        '${_unmappedDraws.length} 条 draw 缺少几何映射；不是正式 fixture 渲染';
  }

  /// 已映射到真实 Scene node 的 draw；不包含 sentinel/其他 asset 条目。
  List<SceneDrawBinding> get drawBindings =>
      List<SceneDrawBinding>.unmodifiable(_bindings);

  /// 无法按当前静态输入映射的 draw（mesh sentinel、非 cassette 等）。
  List<SceneDrawRecord> get unmappedDraws =>
      List<SceneDrawRecord>.unmodifiable(_unmappedDraws);

  /// 最近一次 build 的 selectedSlot；当前没有可证明的 slot->node 映射。
  String? get selectedSlotId => _selectedSlotId;

  @override
  Future<void> initialize() async {
    if (_disposed) {
      throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    }
    final existing = _initializeFuture;
    if (existing != null) {
      await existing;
      return;
    }
    final future = _initialize();
    _initializeFuture = future;
    try {
      await future;
    } catch (_) {
      _initializeFuture = null;
      rethrow;
    }
  }

  Future<void> _initialize() async {
    final supported = await _probe.supportsVulkan();
    if (_disposed) {
      throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    }
    if (!supported) {
      throw const SceneUnavailable(
        SceneUnavailableReason.deviceWithoutVulkan,
        detail: 'Flutter GPU/Vulkan 代理返回 false；SDK 无精确 backend 枚举',
      );
    }
    final scene = Scene();
    try {
      await Scene.preload(physicalMaterials: true);
    } catch (_) {
      scene.dispose();
      rethrow;
    }
    if (_disposed) {
      scene.dispose();
      throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    }
    _scene = scene;
  }

  @override
  Future<void> load(SceneFixture fixture) async {
    await initialize();
    if (_disposed) {
      throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    }
    final scene = _scene;
    if (scene == null) {
      throw const SceneUnavailable(SceneUnavailableReason.rendererNotWired);
    }
    final generation = ++_loadGeneration;
    final assemblyBytes = await fixture.assets.read(SceneAssetPaths.assembly);
    final cassetteBytes = await fixture.assets.read(SceneAssetPaths.cassette);
    if (_disposed) {
      throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    }
    if (generation != _loadGeneration) {
      return;
    }
    final assemblyLayout = _GlbLayout.parse(
      assemblyBytes,
      SceneAssetPaths.assembly,
    );
    final cassetteLayout = _GlbLayout.parse(
      cassetteBytes,
      SceneAssetPaths.cassette,
    );
    final importedAssembly = await Node.fromGlbBytes(
      assemblyBytes,
      onWarning: _ignoreImportWarning,
    );
    final importedCassette = await Node.fromGlbBytes(
      cassetteBytes,
      onWarning: _ignoreImportWarning,
    );
    if (_disposed) {
      throw const SceneUnavailable(SceneUnavailableReason.backendDisposed);
    }
    if (generation != _loadGeneration) {
      return;
    }

    final bindings = <SceneDrawBinding>[];
    final unmapped = <SceneDrawRecord>[];
    final cassetteRoot = Node(name: 'fixture-cassette');
    final assemblyRoot = Node(name: 'fixture-assembly');
    final coverPivot = Node(name: 'fixture-cover');
    final discPivot = Node(name: 'fixture-disc');
    final otherAssembly = Node(name: 'fixture-assembly-other');

    _buildAssemblyParts(
      importedAssembly,
      assemblyLayout,
      coverPivot: coverPivot,
      discPivot: discPivot,
      other: otherAssembly,
    );
    assemblyRoot.add(coverPivot);
    assemblyRoot.add(discPivot);
    assemblyRoot.add(otherAssembly);
    assemblyRoot.visible = false;

    final cassetteByMesh = _meshSources(importedCassette, cassetteLayout);
    for (final draw in fixture.frame.draws) {
      if (draw.asset != 'cassette') {
        unmapped.add(draw);
        continue;
      }
      final source = cassetteByMesh[draw.mesh];
      if (source == null) {
        unmapped.add(draw);
        continue;
      }
      final node = _buildDrawNode(draw, source);
      cassetteRoot.add(node);
      bindings.add(
        SceneDrawBinding(
          draw: draw,
          asset: draw.asset,
          mesh: draw.mesh,
          node: node,
          matrixCount: draw.matrices.length,
        ),
      );
    }

    final fixtureComplete = unmapped.isEmpty &&
        bindings.every(
          (binding) => !binding.draw.instanced || binding.matrixCount > 0,
        );
    if (rejectIncompleteFixture && !fixtureComplete) {
      throw SceneUnavailable(
        SceneUnavailableReason.fixtureInvalid,
        detail: 'fixture 缺少 draw 实例矩阵或几何映射：'
            '${bindings.where((binding) => binding.draw.instanced && binding.matrixCount == 0).length} 条实例矩阵缺失，'
            '${unmapped.length} 条无映射；拒绝把 identity 当正式布局',
      );
    }

    final modelRoot = Node(name: 'fixture-model');
    modelRoot.add(cassetteRoot);
    modelRoot.add(assemblyRoot);
    final oldModel = _modelRoot;
    if (oldModel != null) {
      scene.remove(oldModel);
    }
    scene.add(modelRoot);

    final camera = FixtureCamera(fixture.frame);
    _modelRoot = modelRoot;
    _cassetteRoot = cassetteRoot;
    _assemblyRoot = assemblyRoot;
    _coverPivot = coverPivot;
    _discPivot = discPivot;
    _bindings
      ..clear()
      ..addAll(bindings);
    _unmappedDraws
      ..clear()
      ..addAll(unmapped);
    _camera = camera;
    _view = SceneView(scene, camera: camera);
    _selectedSlotId = null;
    _fixtureComplete = fixtureComplete;
    _loaded = true;
  }

  @override
  Widget build(SceneState state) {
    if (!_loaded) {
      throw StateError(
        'FlutterSceneVulkanEntry.load 必须先完成，不能直接 build',
      );
    }
    final camera = _camera;
    final view = _view;
    if (camera == null || view == null) {
      throw StateError('FlutterSceneVulkanEntry 资源已被释放');
    }
    camera.applyMoment(state.moment, state.transition);
    final discPivot = _discPivot;
    if (discPivot != null) {
      discPivot.localTransform = Matrix4.rotationY(state.discAngle);
    }
    final isCover = state.moment == SceneMoment.coverFront ||
        state.moment == SceneMoment.coverBack;
    final coverPivot = _coverPivot;
    if (coverPivot != null) {
      coverPivot.localTransform = state.moment == SceneMoment.coverBack
          ? Matrix4.rotationY(math.pi)
          : Matrix4.identity();
    }
    final assemblyRoot = _assemblyRoot;
    if (assemblyRoot != null) {
      assemblyRoot.visible = isCover;
    }
    final cassetteRoot = _cassetteRoot;
    if (cassetteRoot != null) {
      cassetteRoot.visible = !isCover;
    }
    _selectedSlotId = state.selectedSlotId;
    if (isFixtureComplete) {
      return view;
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        view,
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: const BoxDecoration(color: Color(0xCC000000)),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  fixtureDiagnostic,
                  style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 12),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  void onSceneInput(SceneInputEvent event, SceneViewport viewport) {
    final camera = _camera;
    if (camera == null) {
      return;
    }
    switch (event) {
      case SceneRotateInput(:final dx, :final dy):
        camera.rotate(dx, dy, viewport.height);
      case SceneZoomInput(:final scale):
        camera.zoom(SceneInputContract.radiusFactorForVisualScale(scale));
      case ScenePanInput(:final dx, :final dy):
        camera.pan(dx, dy, viewport.height);
      case SceneResetInput():
        camera.reset();
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _loadGeneration++;
    _loaded = false;
    _fixtureComplete = false;
    _view = null;
    _camera = null;
    _modelRoot = null;
    _cassetteRoot = null;
    _assemblyRoot = null;
    _coverPivot = null;
    _discPivot = null;
    _bindings.clear();
    _unmappedDraws.clear();
    _scene?.dispose();
    _scene = null;
  }

  static Map<int, Node> _meshSources(Node importedRoot, _GlbLayout layout) {
    final children = importedRoot.children;
    if (children.length != layout.nodeMesh.length) {
      throw const SceneUnavailable(
        SceneUnavailableReason.fixtureInvalid,
        detail: 'GLB imported root 的子节点数与 JSON node 数不一致',
      );
    }
    final result = <int, Node>{};
    for (var index = 0; index < children.length; index += 1) {
      final mesh = layout.nodeMesh[index];
      if (mesh != null) {
        result.putIfAbsent(mesh, () => children[index]);
      }
    }
    return result;
  }

  static void _buildAssemblyParts(
    Node importedRoot,
    _GlbLayout layout, {
    required Node coverPivot,
    required Node discPivot,
    required Node other,
  }) {
    final children = importedRoot.children;
    if (children.length != layout.nodeMesh.length) {
      throw const SceneUnavailable(
        SceneUnavailableReason.fixtureInvalid,
        detail: 'assembly imported root 的子节点数与 JSON node 数不一致',
      );
    }
    for (var index = 0; index < children.length; index += 1) {
      final node = children[index].clone(recursive: false);
      node.name = 'assembly-${layout.nodePart[index] ?? 'unknown'}-$index';
      node.localTransform = _glbRootMirror * node.localTransform;
      final part = layout.nodePart[index] ?? '';
      if (part == 'cover') {
        coverPivot.add(node);
      } else if (part.startsWith('optical')) {
        discPivot.add(node);
      } else {
        other.add(node);
      }
    }
  }

  static Node _buildDrawNode(SceneDrawRecord draw, Node sourceNode) {
    final sourceMesh = sourceNode.mesh;
    if (sourceMesh == null || sourceMesh.primitives.isEmpty) {
      throw const SceneUnavailable(
        SceneUnavailableReason.fixtureInvalid,
        detail: 'draw 指向的 GLB node 没有 mesh primitive',
      );
    }
    final material = _materialFor(draw);
    final node = Node(
      name: 'draw-${draw.id}-${draw.name}',
      localTransform: _glbRootMirror * sourceNode.localTransform,
    );
    node.renderOrder = draw.order.toDouble();
    node.castsShadows = draw.castShadow;
    if (draw.matrices.isNotEmpty) {
      final geometry = sourceMesh.primitives.first.geometry;
      final instanced = InstancedMesh(geometry: geometry, material: material);
      for (final matrix in draw.matrices) {
        instanced.addInstance(Matrix4.fromList(matrix));
      }
      node.addComponent(InstancedMeshComponent(instanced));
    } else {
      node.mesh = Mesh.primitives(
        primitives: [
          for (final primitive in sourceMesh.primitives)
            MeshPrimitive(primitive.geometry, material)
              ..visible = !draw.shadowOnly
              ..castsShadow = draw.castShadow,
        ],
      );
    }
    return node;
  }

  static PhysicallyBasedMaterial _materialFor(SceneDrawRecord draw) {
    final material = PhysicallyBasedMaterial();
    material.baseColorFactor = Vector4(
      draw.color[0],
      draw.color[1],
      draw.color[2],
      draw.opacity.clamp(0.0, 1.0).toDouble(),
    );
    material.metallicFactor = draw.metalness;
    material.roughnessFactor = draw.roughness;
    material.alphaMode =
        draw.transparent ? AlphaMode.blend : AlphaMode.opaque;
    material.ior = draw.ior;
    material.clearcoat = draw.clearcoat;
    material.clearcoatRoughness = draw.clearcoatRoughness;
    material.transmission = draw.transmission;
    material.thickness = draw.thickness;
    material.attenuationDistance = draw.attenuationDistance;
    material.attenuationColor = Vector4(
      draw.attenuation[0],
      draw.attenuation[1],
      draw.attenuation[2],
      1.0,
    );
    return material;
  }

  static final Matrix4 _glbRootMirror = Matrix4.identity()
    ..setEntry(2, 2, -1.0);

  static void _ignoreImportWarning(String message) {
    // 候选入口不把 importer 警告变成静默成功；当前仅保留一个可审计空实现。
  }
}

/// 仅解析 GLB JSON chunk 的 node->mesh/assemblyPart 表，用于按 draw 映射几何。
final class _GlbLayout {
  const _GlbLayout(this.nodeMesh, this.nodePart);

  factory _GlbLayout.parse(Uint8List bytes, String assetPath) {
    if (bytes.length < 20) {
      throw SceneFixtureException('GLB 太短，无法读取 JSON chunk', assetPath: assetPath);
    }
    final data = ByteData.sublistView(bytes);
    final jsonLength = data.getUint32(12, Endian.little);
    if (jsonLength == 0 || 20 + jsonLength > bytes.length) {
      throw SceneFixtureException('GLB JSON chunk 越界', assetPath: assetPath);
    }
    final jsonBytes = Uint8List.sublistView(bytes, 20, 20 + jsonLength);
    final decoded = jsonDecode(utf8.decode(jsonBytes));
    if (decoded is! Map) {
      throw SceneFixtureException('GLB JSON 根不是对象', assetPath: assetPath);
    }
    final nodes = decoded['nodes'];
    if (nodes is! List) {
      throw SceneFixtureException('GLB 缺少 nodes', assetPath: assetPath);
    }
    final meshes = <int?>[];
    final parts = <String?>[];
    for (final rawNode in nodes) {
      if (rawNode is! Map) {
        throw SceneFixtureException('GLB node 不是对象', assetPath: assetPath);
      }
      final rawMesh = rawNode['mesh'];
      meshes.add(rawMesh is int ? rawMesh : null);
      final extras = rawNode['extras'];
      final rawPart = extras is Map ? extras['assemblyPart'] : null;
      parts.add(rawPart is String ? rawPart : null);
    }
    return _GlbLayout(
      List<int?>.unmodifiable(meshes),
      List<String?>.unmodifiable(parts),
    );
  }

  final List<int?> nodeMesh;
  final List<String?> nodePart;
}