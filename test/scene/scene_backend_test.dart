import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/scene/scene.dart';

import 'scene_test_support.dart';

final class _ThrowingProbe implements SceneVulkanProbe {
  const _ThrowingProbe();

  @override
  Future<bool> supportsVulkan() async {
    throw StateError('probe-failed');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SceneFixture fixture;

  setUpAll(() async {
    fixture = await loadRepoSceneFixture();
  });

  group('SceneUnavailable', () {
    test('UI 文案固定为“3D 不可用”', () {
      expect(SceneUnavailable.userMessage, '3D 不可用');
      const unavailable = SceneUnavailable(
        SceneUnavailableReason.deviceWithoutVulkan,
      );
      expect(unavailable.diagnostic, contains('Vulkan'));
      expect(unavailable.toString(), contains('deviceWithoutVulkan'));
    });
  });

  group('MemorySceneAssetSource', () {
    test('内部字节不被调用方原地改写', () async {
      final original = Uint8List.fromList(<int>[1, 2, 3]);
      final source = MemorySceneAssetSource(<String, List<int>>{
        'x': original,
      });
      original[0] = 9;

      final first = await source.read('x');
      expect(first, <int>[1, 2, 3]);

      first[0] = 8;
      expect(await source.read('x'), <int>[1, 2, 3]);
    });
  });

  group('GlesSceneBackend', () {
    test('始终不可用且不会静默构建', () async {
      const gles = GlesSceneBackend();
      expect(gles.kind, SceneBackendKind.gles);
      expect(await gles.isAvailable(), isFalse);
      expect(
        () => gles.load(fixture),
        throwsA(isA<UnimplementedError>()),
      );
      expect(
        () => gles.build(SceneState.libraryIdle),
        throwsA(isA<UnimplementedError>()),
      );
      gles.dispose();
    });
  });

  group('VulkanSceneBackend', () {
    test('未接线时明确返回 rendererNotWired', () async {
      final backend = VulkanSceneBackend();
      expect(await backend.isAvailable(), isFalse);
      expect(
        backend.unavailableReason?.reason,
        SceneUnavailableReason.rendererNotWired,
      );
      await expectLater(
        backend.load(fixture),
        throwsA(isA<SceneUnavailable>()),
      );
      backend.dispose();
    });

    test('探测到无 Vulkan 时返回 deviceWithoutVulkan', () async {
      final backend = VulkanSceneBackend(
        entry: FakeVulkanSceneEntry(),
        probe: const StaticVulkanProbe(false),
      );
      expect(await backend.isAvailable(), isFalse);
      expect(
        backend.unavailableReason?.reason,
        SceneUnavailableReason.deviceWithoutVulkan,
      );
      backend.dispose();
    });

    test('探测抛错时归为 deviceWithoutVulkan，不向上抛裸异常', () async {
      final backend = VulkanSceneBackend(
        entry: FakeVulkanSceneEntry(),
        probe: const _ThrowingProbe(),
      );
      expect(await backend.isAvailable(), isFalse);
      expect(
        backend.unavailableReason?.reason,
        SceneUnavailableReason.deviceWithoutVulkan,
      );
      expect(backend.unavailableReason?.diagnostic, contains('probe-failed'));
      backend.dispose();
    });

    test('load 会自行探测，不要求先调用 isAvailable', () async {
      final entry = FakeVulkanSceneEntry();
      final backend = VulkanSceneBackend(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      await backend.load(fixture);
      expect(entry.initializeCalls, 1);
      expect(entry.loadCalls, 1);
      expect(entry.loadedFixture, same(fixture));
      backend.dispose();
    });

    test('可用时初始化、加载并构建入口 widget', () async {
      final entry = FakeVulkanSceneEntry();
      final backend = VulkanSceneBackend(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );

      expect(await backend.isAvailable(), isTrue);
      await backend.load(fixture);
      expect(entry.initializeCalls, 1);
      expect(entry.loadCalls, 1);
      expect(entry.loadedFixture, same(fixture));

      final widget = backend.build(SceneState.coverBack);
      expect(widget, isA<Text>());
      expect((widget as Text).data, 'fake-scene-cover-back');
      expect(entry.lastState?.moment, SceneMoment.coverBack);

      backend.dispose();
      expect(entry.disposeCalls, 1);
      expect(await backend.isAvailable(), isFalse);
      expect(
        backend.unavailableReason?.reason,
        SceneUnavailableReason.backendDisposed,
      );
    });
  });

  group('SceneBackendProvider', () {
    test('只注册 Vulkan，不把 GLES 放进 provider', () async {
      final provider = SceneBackendProvider();
      expect(
        provider.registeredBackends.map((backend) => backend.kind),
        <SceneBackendKind>[SceneBackendKind.vulkan],
      );
      final availability = await provider.resolve();
      expect(availability.isAvailable, isFalse);
      expect(
        availability.reason?.reason,
        SceneUnavailableReason.rendererNotWired,
      );
      provider.dispose();
    });

    test('可用时 resolve 返回同一个 Vulkan 后端', () async {
      final entry = FakeVulkanSceneEntry();
      final provider = SceneBackendProvider(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      final availability = await provider.resolve();
      expect(availability.isAvailable, isTrue);
      expect(availability.backend, isA<VulkanSceneBackend>());
      expect(availability.reason, isNull);
      await availability.backend!.load(fixture);
      expect(entry.initializeCalls, 1);
      provider.dispose();
    });
  });

  group('SceneSurface', () {
    testWidgets('无 Vulkan 时显示 3D 不可用且不出现降级/GLES/2D 文案', (tester) async {
      final provider = SceneBackendProvider();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SceneSurface(
              provider: provider,
              fixture: fixture,
              state: SceneState.libraryIdle,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('3D 不可用'), findsOneWidget);
      expect(find.textContaining('降级'), findsNothing);
      expect(find.textContaining('GLES'), findsNothing);
      expect(find.textContaining('2D'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('可用时渲染 Vulkan 入口 widget', (tester) async {
      final provider = SceneBackendProvider(
        entry: FakeVulkanSceneEntry(),
        probe: const StaticVulkanProbe(true),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SceneSurface(
              provider: provider,
              fixture: fixture,
              state: SceneState.coverBack,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('fake-scene-cover-back'), findsOneWidget);
      expect(find.text('3D 不可用'), findsNothing);
    });

    testWidgets('按实际布局推导竖屏 viewport', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final entry = FakeVulkanSceneEntry();
      final provider = SceneBackendProvider(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SceneSurface(
              provider: provider,
              fixture: fixture,
              state: SceneState.libraryIdle,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final state = entry.lastState;
      expect(state, isNotNull);
      expect(state!.viewport.isPortrait, isTrue);
      expect(state.viewport.width, 400.0);
      expect(state.viewport.height, 800.0);
    });

    testWidgets('入口 load 抛非 SceneUnavailable 时归为 rendererNotWired',
        (tester) async {
      final provider = SceneBackendProvider(
        entry: FakeVulkanSceneEntry(
          loadError: UnimplementedError('entry-not-wired'),
        ),
        probe: const StaticVulkanProbe(true),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SceneSurface(
              provider: provider,
              fixture: fixture,
              state: SceneState.libraryIdle,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('3D 不可用'), findsOneWidget);
      expect(find.textContaining('UnimplementedError'), findsOneWidget);
    });

    testWidgets('disposeProvider=false 时不释放外部 provider', (tester) async {
      final entry = FakeVulkanSceneEntry();
      final provider = SceneBackendProvider(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SceneSurface(
              provider: provider,
              fixture: fixture,
              state: SceneState.libraryIdle,
              disposeProvider: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());

      expect(entry.disposeCalls, 0);
      provider.dispose();
      expect(entry.disposeCalls, 1);
    });
  });
}
