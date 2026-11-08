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
    test('单指起始帧丢弃，之后只发旋转', () {
      final mapper = SceneInputMapper();
      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 0.0, dy: 0.0),
        isEmpty,
      );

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

    test('2 指转 1 指的首帧丢弃，不把捏合位移当旋转', () {
      final mapper = SceneInputMapper();
      mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0);
      mapper.map(pointerCount: 2, scale: 1.2, dx: 4.0, dy: 0.0);

      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 1.0, dy: 0.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 1.0, dy: 0.0),
        hasLength(1),
      );
    });

    test('1 指转 2 指的首帧丢弃，并以该帧 scale 重建基线', () {
      final mapper = SceneInputMapper();
      mapper.map(pointerCount: 1, scale: 1.0, dx: 0.0, dy: 0.0);
      mapper.map(pointerCount: 1, scale: 1.0, dx: 2.0, dy: 0.0);

      expect(
        mapper.map(pointerCount: 2, scale: 1.3, dx: 10.0, dy: 10.0),
        isEmpty,
      );
      final events = mapper.map(
        pointerCount: 2,
        scale: 1.4,
        dx: 0.0,
        dy: 0.0,
      );
      expect(events, hasLength(1));
      expect(
        (events.single as SceneZoomInput).scale,
        closeTo(1.4 / 1.3, 1e-12),
      );
    });

    test('三指及以上忽略，回到双指也先丢首帧', () {
      final mapper = SceneInputMapper();
      expect(
        mapper.map(pointerCount: 3, scale: 1.0, dx: 4.0, dy: 4.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 3, scale: 1.0, dx: 4.0, dy: 4.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 2, scale: 1.0, dx: 4.0, dy: 4.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 2, scale: 1.2, dx: 4.0, dy: 4.0),
        hasLength(2),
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

    test('非法 scale 不让下一帧吐出整段累计缩放', () {
      final mapper = SceneInputMapper();
      mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0);
      final first = mapper.map(
        pointerCount: 2,
        scale: 1.5,
        dx: 0.0,
        dy: 0.0,
      );
      expect((first.single as SceneZoomInput).scale, 1.5);

      expect(
        mapper.map(pointerCount: 2, scale: double.nan, dx: 0.0, dy: 0.0),
        isEmpty,
      );
      // 非法帧不重置基线；下一合法帧只重新锚定，不发出 1.6 倍突跳。
      expect(
        mapper.map(pointerCount: 2, scale: 1.6, dx: 0.0, dy: 0.0),
        isEmpty,
      );
      final next = mapper.map(
        pointerCount: 2,
        scale: 1.8,
        dx: 0.0,
        dy: 0.0,
      );
      expect(
        (next.single as SceneZoomInput).scale,
        closeTo(1.8 / 1.6, 1e-12),
      );
    });

    test('负指针数显式报错', () {
      final mapper = SceneInputMapper();
      expect(
        () => mapper.map(pointerCount: -1, scale: 1.0, dx: 0.0, dy: 0.0),
        throwsArgumentError,
      );
    });

    test('非有限位移只丢弃该帧，下一合法帧重新锚定', () {
      final mapper = SceneInputMapper();
      expect(
        mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 2, scale: 1.2, dx: double.nan, dy: 0.0),
        isEmpty,
      );
      // 非法帧不建立新基线，下一合法帧仍只重建基线。
      expect(
        mapper.map(pointerCount: 2, scale: 1.3, dx: 1.0, dy: 1.0),
        isEmpty,
      );
      final events = mapper.map(
        pointerCount: 2,
        scale: 1.4,
        dx: 1.0,
        dy: 1.0,
      );
      expect(
        (events.first as SceneZoomInput).scale,
        closeTo(1.4 / 1.3, 1e-12),
      );
    });

    test('reset 后下一帧重新丢弃', () {
      final mapper = SceneInputMapper();
      mapper.map(pointerCount: 1, scale: 1.0, dx: 0.0, dy: 0.0);
      mapper.map(pointerCount: 1, scale: 1.0, dx: 2.0, dy: 0.0);

      mapper.reset();
      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 2.0, dy: 0.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 2.0, dy: 0.0),
        hasLength(1),
      );
    });

    test('零触点不发旋转，0→1 首帧仍丢弃', () {
      final mapper = SceneInputMapper();
      expect(
        mapper.map(pointerCount: 0, scale: 1.0, dx: 5.0, dy: 5.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 5.0, dy: 5.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 1, scale: 1.0, dx: 5.0, dy: 5.0),
        hasLength(1),
      );
    });

    test('返回的列表不可变', () {
      final mapper = SceneInputMapper();
      mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0);
      final events = mapper.map(
        pointerCount: 2,
        scale: 1.2,
        dx: 1.0,
        dy: 1.0,
      );
      expect(
        () => events.add(const SceneResetInput()),
        throwsA(isA<UnsupportedError>()),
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
      expect(SceneInputContract.minPitch, 1e-6);
      expect(SceneInputContract.maxPointers, 2);
      expect(
        SceneInputContract.maxPitch,
        closeTo(math.pi - 1e-6, 1e-12),
      );
    });

    test('旋转公式与 Qt pointerMove 一致', () {
      final radians = SceneInputContract.rotateRadiansForPixels(
        dx: 100.0,
        viewportHeight: 1000.0,
      );
      final expected = -2.0 * math.pi * 100.0 * 0.65 / 1000.0;
      expect(radians, closeTo(expected, 1e-12));

      expect(
        SceneInputContract.rotateRadiansForPixels(
          dx: -120.0,
          viewportHeight: 1080.0,
        ),
        closeTo(2.0 * math.pi * 120.0 * 0.65 / 1080.0, 1e-12),
      );
    });

    test('视觉缩放因子是半径倒数，滚轮因子带 Qt 符号分支', () {
      expect(
        SceneInputContract.radiusFactorForVisualScale(1.25),
        closeTo(0.8, 1e-12),
      );

      final scale = math.pow(0.95, 0.7 * 10.0 * 0.01).toDouble();
      // Qt: `radius *= delta < 0 ? scale : 1 / scale`，
      // 正 delta 放大半径（画面缩小），负 delta 缩小半径（画面放大）。
      expect(
        SceneInputContract.radiusFactorForWheelDelta(0.0),
        closeTo(1.0, 1e-12),
      );
      expect(
        SceneInputContract.radiusFactorForWheelDelta(10.0),
        closeTo(1.0 / scale, 1e-12),
      );
      expect(
        SceneInputContract.radiusFactorForWheelDelta(-10.0),
        closeTo(scale, 1e-12),
      );
      // 组合：因子先乘到半径，再由 clampOrbitRadius 夹回 Qt 的 5..28。
      expect(
        SceneInputContract.clampOrbitRadius(
          28.0 * SceneInputContract.radiusFactorForWheelDelta(10.0),
        ),
        28.0,
      );
      expect(
        SceneInputContract.clampOrbitRadius(
          5.0 * SceneInputContract.radiusFactorForWheelDelta(-10.0),
        ),
        5.0,
      );
    });

    test('半径、俯仰角与平移距离夹紧到 Qt 范围', () {
      expect(SceneInputContract.clampOrbitRadius(1.0), 5.0);
      expect(SceneInputContract.clampOrbitRadius(100.0), 28.0);
      expect(SceneInputContract.clampPitch(-1.0), 1e-6);
      expect(
        SceneInputContract.clampPitch(4.0),
        closeTo(math.pi - 1e-6, 1e-12),
      );
      expect(SceneInputContract.clampPanDistance(2.0), 2.0);
      expect(SceneInputContract.clampPanDistance(6.0), 5.0);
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
          dx: double.nan,
          viewportHeight: 1000.0,
        ),
        throwsArgumentError,
      );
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
      expect(
        () => SceneInputContract.clampPanDistance(-1.0),
        throwsArgumentError,
      );
    });
  });
}
