import 'dart:async';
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

final class _UnavailableProbe implements SceneVulkanProbe {
  const _UnavailableProbe();

  @override
  Future<bool> supportsVulkan() async {
    throw const SceneUnavailable(
      SceneUnavailableReason.backendDisposed,
      detail: 'probe-disposed',
    );
  }
}

final class _BlockingEntry extends FakeVulkanSceneEntry {
  _BlockingEntry() : super(engineName: 'blocking-vulkan');

  final Completer<void> loadGate = Completer<void>();

  @override
  Future<void> load(SceneFixture fixture) async {
    loadCalls += 1;
    await loadGate.future;
    loadedFixture = fixture;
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

    test('未配置 probe 时归为 rendererNotWired，不冒充设备结论', () async {
      final backend = VulkanSceneBackend(entry: FakeVulkanSceneEntry());
      expect(await backend.isAvailable(), isFalse);
      expect(
        backend.unavailableReason?.reason,
        SceneUnavailableReason.rendererNotWired,
      );
      expect(backend.unavailableReason?.diagnostic, contains('未配置 Vulkan probe'));
      backend.dispose();
    });

    test('探测抛错时归为 rendererNotWired，不向上抛裸异常', () async {
      final backend = VulkanSceneBackend(
        entry: FakeVulkanSceneEntry(),
        probe: const _ThrowingProbe(),
      );
      expect(await backend.isAvailable(), isFalse);
      expect(
        backend.unavailableReason?.reason,
        SceneUnavailableReason.rendererNotWired,
      );
      expect(backend.unavailableReason?.diagnostic, contains('probe-failed'));
      backend.dispose();
    });

    test('probe 抛 SceneUnavailable 时保留原始 reason', () async {
      final backend = VulkanSceneBackend(
        entry: FakeVulkanSceneEntry(),
        probe: const _UnavailableProbe(),
      );
      expect(await backend.isAvailable(), isFalse);
      expect(
        backend.unavailableReason?.reason,
        SceneUnavailableReason.backendDisposed,
      );
      expect(backend.unavailableReason?.diagnostic, 'probe-disposed');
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

    test('多次 load 只 initialize 一次，并串行记录最后一次 fixture', () async {
      final entry = FakeVulkanSceneEntry();
      final backend = VulkanSceneBackend(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      await backend.load(fixture);
      await backend.load(fixture);
      expect(entry.initializeCalls, 1);
      expect(entry.loadCalls, 2);
      backend.dispose();
    });

    test('load 进行中 dispose 会等请求结束后才释放 entry', () async {
      final entry = _BlockingEntry();
      final backend = VulkanSceneBackend(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      final loading = backend.load(fixture);
      await Future<void>.delayed(Duration.zero);
      backend.dispose();
      expect(entry.disposeCalls, 0);

      entry.loadGate.complete();
      await expectLater(
        loading,
        throwsA(isA<SceneUnavailable>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(entry.disposeCalls, 1);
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

    test('只提供 entry 而不提供 probe 时归为 rendererNotWired', () async {
      final provider = SceneBackendProvider(entry: FakeVulkanSceneEntry());
      final availability = await provider.resolve();
      expect(availability.isAvailable, isFalse);
      expect(
        availability.reason?.reason,
        SceneUnavailableReason.rendererNotWired,
      );
      expect(availability.reason?.diagnostic, contains('未配置 Vulkan probe'));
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

    testWidgets('显式 viewport 优先于布局约束', (tester) async {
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
              viewport: const SceneViewport(width: 1000.0, height: 800.0),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(entry.lastState?.viewport.width, 1000.0);
      expect(entry.lastState?.viewport.height, 800.0);
    });

    testWidgets('SceneState 非默认 viewport 优先于布局约束', (tester) async {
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
              state: SceneState.libraryIdle.copyWith(
                viewport: const SceneViewport(width: 800.0, height: 600.0),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(entry.lastState?.viewport.width, 800.0);
      expect(entry.lastState?.viewport.height, 600.0);
    });

    testWidgets('boxed 约束优先于整屏 MediaQuery', (tester) async {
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
            body: Center(
              child: SizedBox(
                width: 300,
                height: 200,
                child: SceneSurface(
                  provider: provider,
                  fixture: fixture,
                  state: SceneState.libraryIdle,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(entry.lastState?.viewport.width, 300.0);
      expect(entry.lastState?.viewport.height, 200.0);
    });

    testWidgets('切换 provider 时等旧 load 结束再释放旧 provider', (tester) async {
      final oldEntry = _BlockingEntry();
      final oldProvider = SceneBackendProvider(
        entry: oldEntry,
        probe: const StaticVulkanProbe(true),
      );
      final newEntry = FakeVulkanSceneEntry();
      final newProvider = SceneBackendProvider(
        entry: newEntry,
        probe: const StaticVulkanProbe(true),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SceneSurface(
              provider: oldProvider,
              fixture: fixture,
              state: SceneState.libraryIdle,
              disposeProvider: true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(oldEntry.loadCalls, 1);
      expect(oldEntry.disposeCalls, 0);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SceneSurface(
              provider: newProvider,
              fixture: fixture,
              state: SceneState.libraryIdle,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(oldEntry.disposeCalls, 0);

      oldEntry.loadGate.complete();
      await tester.pump();
      await tester.pump();
      expect(oldEntry.disposeCalls, 1);
      expect(newEntry.loadCalls, 1);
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
      final view = tester.widget<SceneUnavailableView>(
        find.byType(SceneUnavailableView),
      );
      expect(view.reason, SceneUnavailableReason.rendererNotWired);
    });

    testWidgets('默认不释放外部注入的 provider', (tester) async {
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
      await tester.pumpWidget(const SizedBox.shrink());

      expect(entry.disposeCalls, 0);
      provider.dispose();
      expect(entry.disposeCalls, 1);
    });
  });
}
