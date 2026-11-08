/// 作者测试（不执行）：生产 3D 工厂的延迟构造、Vulkan-only 注册与 strict seam。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_scene.dart';
import 'package:rhine_music_database/scene/flutter_scene_vulkan_entry.dart';
import 'package:rhine_music_database/scene/scene_backend.dart';
import 'package:rhine_music_database/scene/scene_unavailable.dart';

/// 只统计调用次数的探针；不访问 GPU，不创建 Scene。
final class _CountingProbe implements SceneVulkanProbe {
  _CountingProbe({this.result = false});

  final bool result;
  int calls = 0;

  @override
  Future<bool> supportsVulkan() async {
    calls += 1;
    return result;
  }
}

void main() {
  group('createProductionSceneBackendProvider', () {
    test('只注册一个 Vulkan 后端，不注册 GLES', () {
      final provider = createProductionSceneBackendProvider();
      addTearDown(provider.dispose);

      expect(provider, isA<SceneBackendProvider>());
      expect(provider.registeredBackends, hasLength(1));
      expect(provider.registeredBackends.single, isA<VulkanSceneBackend>());
      expect(
        provider.registeredBackends.single.kind,
        SceneBackendKind.vulkan,
      );
      expect(
        provider.registeredBackends.where(
          (backend) => backend.kind == SceneBackendKind.gles,
        ),
        isEmpty,
      );
    });

    test('每次调用返回独立 provider，不缓存全局单例', () {
      final first = createProductionSceneBackendProvider();
      final second = createProductionSceneBackendProvider();
      addTearDown(first.dispose);
      addTearDown(second.dispose);

      expect(identical(first, second), isFalse);
      expect(first.registeredBackends, hasLength(1));
      expect(second.registeredBackends, hasLength(1));
    });
  });

  group('延迟构造：不触碰 GPU 或 Scene', () {
    test('入口构造不采样探针，也不创建 Scene', () {
      final probe = _CountingProbe();
      final entry = FlutterSceneVulkanEntry(probe: probe);
      addTearDown(entry.dispose);

      // 构造只保存参数；supportsVulkan 是入口唯一会碰 GPU 上下文的路径。
      expect(probe.calls, 0);
      expect(entry.isLoaded, isFalse);
      expect(entry.drawBindings, isEmpty);
      expect(entry.missingInstanceMatrixDraws, isEmpty);
      expect(entry.rejectIncompleteFixture, isTrue);
      expect(probe.calls, 0);
    });

    test('provider 构造不探测；resolve 才调用 provider 级探针', () async {
      final entryProbe = _CountingProbe();
      final providerProbe = _CountingProbe();
      final entry = FlutterSceneVulkanEntry(probe: entryProbe);
      final provider = SceneBackendProvider(
        entry: entry,
        probe: providerProbe,
      );
      addTearDown(provider.dispose);

      expect(entryProbe.calls, 0);
      expect(providerProbe.calls, 0);

      final availability = await provider.resolve();

      // 假探针返回 false，是“探测结论”而不是设备结论；不创建 Scene。
      expect(availability.isAvailable, isFalse);
      expect(
        availability.reason?.reason,
        SceneUnavailableReason.deviceWithoutVulkan,
      );
      expect(providerProbe.calls, 1);
      expect(entryProbe.calls, 0);
      expect(entry.isLoaded, isFalse);
    });
  });

  group('strict fixture 配置 seam', () {
    test('入口 rejectIncompleteFixture 默认 true，显式 true 保持 fail-closed', () {
      final defaulted = FlutterSceneVulkanEntry();
      final explicit = FlutterSceneVulkanEntry(rejectIncompleteFixture: true);
      final inspection = FlutterSceneVulkanEntry(rejectIncompleteFixture: false);
      addTearDown(defaulted.dispose);
      addTearDown(explicit.dispose);
      addTearDown(inspection.dispose);

      expect(defaulted.rejectIncompleteFixture, isTrue);
      expect(explicit.rejectIncompleteFixture, isTrue);
      // false 只用于明确标注的候选检查视图，生产工厂不得使用。
      expect(inspection.rejectIncompleteFixture, isFalse);
    });

    test('工厂源码显式传入 strict 与真实 Vulkan 探针（静态源契约）', () {
      // provider 不暴露内部 entry，无法在不初始化 GPU/Scene 的前提下从返回值
      // 读到 rejectIncompleteFixture。因此这里断言工厂源码的构造参数，属于
      // 静态源契约，不能替代运行期行为验证。
      final source = File('lib/app/app_scene.dart').readAsStringSync();

      expect(source, contains('entry: FlutterSceneVulkanEntry('));
      expect(source, contains('rejectIncompleteFixture: true'));
      expect(source, contains('probe: const FlutterGpuVulkanProbe()'));
      expect(source, contains('return SceneBackendProvider('));

      final imports = source
          .split('\n')
          .where((line) => line.trimLeft().startsWith('import '))
          .toList();
      expect(
        imports,
        unorderedEquals(<String>[
          "import '../scene/flutter_scene_vulkan_entry.dart';",
          "import '../scene/scene_backend.dart';",
        ]),
      );

      // 不引入其它渲染后端、2D 图像或 Qt 场景入口。
      final forbidden = RegExp(
        r'GlesSceneBackend|UnsupportedSceneVulkanProbe|three_js|flutter_gl|'
        r'Image\.asset|AssetImage|RhiScene|OpticalScene',
      );
      expect(forbidden.hasMatch(source), isFalse);
    });
  });
}
