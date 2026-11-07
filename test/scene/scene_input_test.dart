import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/scene/scene.dart';

final class _RecordingSink implements SceneInputSink {
  final List<SceneInputEvent> events = <SceneInputEvent>[];
  final List<SceneViewport> viewports = <SceneViewport>[];

  @override
  void onSceneInput(SceneInputEvent event, SceneViewport viewport) {
    events.add(event);
    viewports.add(viewport);
  }
}

void main() {
  group('SceneInputMapper', () {
    test('单指只发旋转，不泄漏平移/缩放', () {
      final mapper = SceneInputMapper();
      final events = mapper.map(
        pointerCount: 1,
        scale: 1.0,
        dx: 10.0,
        dy: -4.0,
      );

      expect(events, hasLength(1));
      final rotate = events.single as SceneRotateInput;
      expect(rotate.dx, 10.0);
      expect(rotate.dy, -4.0);
    });

    test('双指同帧发缩放和平移，斜向不拆轴', () {
      final mapper = SceneInputMapper();
      expect(
        mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0),
        isEmpty,
      );

      final events = mapper.map(
        pointerCount: 2,
        scale: 1.5,
        dx: 8.0,
        dy: 6.0,
      );

      expect(events, hasLength(2));
      expect(events[0], isA<SceneZoomInput>());
      expect((events[0] as SceneZoomInput).scale, 1.5);
      expect(events[1], isA<ScenePanInput>());
      expect((events[1] as ScenePanInput).dx, 8.0);
      expect((events[1] as ScenePanInput).dy, 6.0);
    });

    test('缩放按上一帧归一化，不重复放大', () {
      final mapper = SceneInputMapper();
      mapper.map(pointerCount: 2, scale: 2.0, dx: 0.0, dy: 0.0);

      final events = mapper.map(
        pointerCount: 2,
        scale: 1.5,
        dx: 0.0,
        dy: 0.0,
      );

      expect(events, hasLength(1));
      expect(
        (events.single as SceneZoomInput).scale,
        closeTo(0.75, 1e-12),
      );
    });

    test('触点数量变化后的第一帧丢弃，单指复位缩放基线', () {
      final mapper = SceneInputMapper();
      mapper.map(pointerCount: 1, scale: 1.0, dx: 2.0, dy: 2.0);
      expect(
        mapper.map(pointerCount: 2, scale: 1.0, dx: 10.0, dy: 10.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 2, scale: 1.2, dx: 10.0, dy: 10.0),
        hasLength(2),
      );
      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 1.0, dy: 0.0),
        hasLength(1),
      );
      mapper.map(pointerCount: 2, scale: 2.0, dx: 0.0, dy: 0.0);
      expect(
        mapper.map(pointerCount: 2, scale: 2.0, dx: 0.0, dy: 0.0),
        isEmpty,
      );
    });

    test('非法 scale 后丢弃下一帧，避免累计缩放被当成单帧增量', () {
      final mapper = SceneInputMapper();
      mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0);
      expect(
        mapper.map(pointerCount: 2, scale: double.infinity, dx: 0.0, dy: 0.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 2, scale: 2.0, dx: 0.0, dy: 0.0),
        isEmpty,
      );
      final events = mapper.map(pointerCount: 2, scale: 3.0, dx: 0.0, dy: 0.0);
      expect((events.single as SceneZoomInput).scale, closeTo(1.5, 1e-12));
    });

    test('三指及以上忽略，不猜测未定义手势', () {
      final mapper = SceneInputMapper();
      expect(
        mapper.map(pointerCount: 3, scale: 1.0, dx: 4.0, dy: 4.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 2, scale: 1.0, dx: 4.0, dy: 4.0),
        isEmpty,
      );
    });

    test('无位移时不发空事件', () {
      final mapper = SceneInputMapper();
      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 0.0, dy: 0.0),
        isEmpty,
      );
      mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0);
      expect(
        mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0),
        isEmpty,
      );
    });
  });

  group('SceneInputSink', () {
    test('转发事件时带实际视口', () {
      final sink = _RecordingSink();
      const viewport = SceneViewport(width: 400.0, height: 800.0);

      sink.onSceneInput(const SceneResetInput(), viewport);

      expect(sink.events.single, isA<SceneResetInput>());
      expect(sink.viewports.single, same(viewport));
    });
  });

  group('SceneInputContract', () {
    test('固定 Qt 常量', () {
      expect(SceneInputContract.rotateSensitivity, 0.65);
      expect(SceneInputContract.wheelZoomBase, 0.95);
      expect(SceneInputContract.wheelZoomExponent, 0.7);
      expect(SceneInputContract.wheelZoomScale, 0.01);
      expect(SceneInputContract.minOrbitRadius, 5.0);
      expect(SceneInputContract.maxOrbitRadius, 28.0);
      expect(SceneInputContract.maxPanDistance, 5.0);
      expect(SceneInputContract.verticalFovDegrees, 34.0);
      expect(SceneInputContract.maxPanStageFraction, 0.4);
      expect(SceneInputContract.minPitch, 1e-6);
      expect(SceneInputContract.maxPointers, 2);
    });

    test('旋转公式与 Qt pointerMove 一致', () {
      final radians = SceneInputContract.rotateRadiansForPixels(
        dx: 100.0,
        viewportHeight: 1000.0,
      );
      final expected = -2.0 * math.pi * 100.0 * 0.65 / 1000.0;
      expect(radians, closeTo(expected, 1e-12));
    });

    test('滚轮缩放因子与 Qt pow 公式一致且方向有符号', () {
      final scale = math.pow(0.95, 0.7 * 10.0 * 0.01).toDouble();
      // 正 delta 放大半径（画面缩小），负 delta 缩小半径（画面放大）。
      expect(
        SceneInputContract.radiusFactorForWheelDelta(10.0),
        closeTo(1.0 / scale, 1e-12),
      );
      expect(
        SceneInputContract.radiusFactorForWheelDelta(-10.0),
        closeTo(scale, 1e-12),
      );
      expect(
        SceneInputContract.radiusFactorForVisualScale(1.25),
        closeTo(0.8, 1e-12),
      );
    });

    test('半径与俯仰角夹紧到 Qt 范围', () {
      expect(SceneInputContract.clampOrbitRadius(1.0), 5.0);
      expect(SceneInputContract.clampOrbitRadius(100.0), 28.0);
      expect(SceneInputContract.clampPitch(-1.0), 1e-6);
      expect(
        SceneInputContract.clampPitch(4.0),
        closeTo(math.pi - 1e-6, 1e-12),
      );
    });

    test('平移 worldPerPixel 与 Qt span 公式一致', () {
      final worldPerPixel = SceneInputContract.panWorldPerPixel(
        radius: 10.0,
        viewportHeight: 1000.0,
      );
      final expected =
          2.0 * 10.0 * math.tan(34.0 * math.pi / 360.0) / 1000.0;
      expect(worldPerPixel, closeTo(expected, 1e-12));
    });

    test('非法输入不静默产生 NaN', () {
      expect(
        () => SceneInputContract.rotateRadiansForPixels(
          dx: 1.0,
          viewportHeight: 0.0,
        ),
        throwsArgumentError,
      );
      expect(
        () => SceneInputContract.panWorldPerPixel(
          radius: -1.0,
          viewportHeight: 100.0,
        ),
        throwsArgumentError,
      );
      expect(
        () => SceneInputContract.radiusFactorForVisualScale(0.0),
        throwsArgumentError,
      );
      expect(
        () => SceneInputContract.clampOrbitRadius(double.nan),
        throwsArgumentError,
      );
    });
  });
}
