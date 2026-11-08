import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/scene/scene.dart';

import 'scene_test_support.dart';

/// 只记录输入的真实入口替身；不触碰 GPU，也不构建 Scene。
final class _RecordingEntry extends FakeVulkanSceneEntry
    implements SceneInputSink {
  _RecordingEntry() : super(engineName: 'recording-vulkan');

  final List<SceneInputEvent> events = <SceneInputEvent>[];
  final List<SceneViewport> viewports = <SceneViewport>[];

  @override
  Widget build(SceneState state) {
    lastState = state;
    return SizedBox.expand(
      child: Center(child: Text('recording-entry-' + state.moment.wireName)),
    );
  }

  @override
  void onSceneInput(SceneInputEvent event, SceneViewport viewport) {
    events.add(event);
    viewports.add(viewport);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SceneFixture fixture;

  setUpAll(() async {
    fixture = await loadRepoSceneFixture();
  });

  Widget app(SceneBackendProvider provider) {
    return MaterialApp(
      home: Scaffold(
        body: SceneSurface(
          provider: provider,
          fixture: fixture,
          state: SceneState.libraryIdle,
        ),
      ),
    );
  }

  group('SceneInputTarget', () {
    test('只在 fixture 已加载且入口实现 SceneInputSink 时暴露输入端口', () async {
      final recording = _RecordingEntry();
      final backend = VulkanSceneBackend(
        entry: recording,
        probe: const StaticVulkanProbe(true),
      );
      expect(backend.inputSink, isNull);

      expect(await backend.isAvailable(), isTrue);
      await backend.load(fixture);
      expect(backend.inputSink, same(recording));

      backend.dispose();
      expect(backend.inputSink, isNull);

      final plain = VulkanSceneBackend(
        entry: FakeVulkanSceneEntry(),
        probe: const StaticVulkanProbe(true),
      );
      await plain.load(fixture);
      expect(plain.inputSink, isNull);
      plain.dispose();
    });
  });

  group('SceneSurface gestures', () {
    testWidgets('单指拖动把旋转和实际布局 viewport 送到真实入口', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 300));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final entry = _RecordingEntry();
      final provider = SceneBackendProvider(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      addTearDown(provider.dispose);

      await tester.pumpWidget(app(provider));
      await tester.pumpAndSettle();
      expect(find.text('recording-entry-library-idle'), findsOneWidget);
      expect(entry.events, isEmpty);

      final gesture = await tester.startGesture(const Offset(200, 150));
      await tester.pump();
      for (var i = 0; i < 6; i += 1) {
        await gesture.moveBy(const Offset(20, 5));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();

      final rotates = entry.events.whereType<SceneRotateInput>();
      expect(rotates, isNotEmpty);
      expect(rotates.last.dx, greaterThan(0));
      expect(entry.viewports, isNotEmpty);
      expect(entry.viewports.last.width, 400.0);
      expect(entry.viewports.last.height, 300.0);
    });

    testWidgets('双指分离产生缩放事件并可继续转发', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 300));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final entry = _RecordingEntry();
      final provider = SceneBackendProvider(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      addTearDown(provider.dispose);

      await tester.pumpWidget(app(provider));
      await tester.pumpAndSettle();

      final first = await tester.startGesture(
        const Offset(150, 150),
        pointer: 1,
      );
      final second = await tester.startGesture(
        const Offset(250, 150),
        pointer: 2,
      );
      await tester.pump();
      for (var i = 0; i < 4; i += 1) {
        await first.moveBy(const Offset(-12, 0));
        await second.moveBy(const Offset(12, 0));
        await tester.pump();
      }
      await first.up();
      await second.up();
      await tester.pumpAndSettle();

      final zooms = entry.events.whereType<SceneZoomInput>();
      expect(zooms, isNotEmpty);
      expect(zooms.last.scale, greaterThan(1.0));
    });

    testWidgets('pointer cancel 清零且不抛异常，随后新手势仍可转发', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 300));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final entry = _RecordingEntry();
      final provider = SceneBackendProvider(
        entry: entry,
        probe: const StaticVulkanProbe(true),
      );
      addTearDown(provider.dispose);

      await tester.pumpWidget(app(provider));
      await tester.pumpAndSettle();

      final cancelled = await tester.startGesture(const Offset(200, 150));
      await tester.pump();
      await cancelled.moveBy(const Offset(40, 0));
      await tester.pump();
      final beforeCancel = entry.events.length;
      await cancelled.cancel();
      await tester.pump();
      expect(tester.takeException(), isNull);

      final zeroPointer = SceneInputMapper();
      expect(
        zeroPointer.map(
          pointerCount: 0,
          scale: 1.0,
          dx: 5.0,
          dy: 5.0,
        ),
        isEmpty,
      );

      final fresh = await tester.startGesture(const Offset(200, 150));
      await tester.pump();
      for (var i = 0; i < 4; i += 1) {
        await fresh.moveBy(const Offset(18, 0));
        await tester.pump();
      }
      await fresh.up();
      await tester.pumpAndSettle();

      expect(entry.events.length, greaterThan(beforeCancel));
      expect(entry.events.whereType<SceneRotateInput>(), isNotEmpty);
    });
  });
}
