import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rhine_music_database/features/content/cover/cover_transform.dart';

void main() {
  test('初始为恒等变换', () {
    const transform = CoverTransform();
    expect(transform.scale, 1);
    expect(transform.rotation, 0);
    expect(transform.offset, Offset.zero);
    expect(transform.isIdentity, isTrue);
    expect(transform.copyWith(scale: 2).isIdentity, isFalse);
  });

  test('双指平移保持斜向为直线', () {
    final controller = CoverViewerController(viewport: const Size(200, 200));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(100, 100)),
    );
    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(140, 160),
        pointerCount: 2,
      ),
    );
    expect(controller.transform.offset, const Offset(40, 60));

    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(180, 260),
        pointerCount: 2,
      ),
    );
    final offset = controller.transform.offset;
    expect(offset, const Offset(80, 160));
    expect(offset.dy, closeTo(offset.dx * 2, 0.001));
  });

  test('双指缩放围绕起始焦点并夹取范围', () {
    final controller = CoverViewerController(viewport: const Size(200, 200));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(100, 100)),
    );
    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(100, 100),
        scale: 2,
        pointerCount: 2,
      ),
    );
    expect(controller.transform.scale, 2);
    expect(controller.transform.offset, const Offset(-100, -100));

    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(100, 100),
        scale: 10,
        pointerCount: 2,
      ),
    );
    expect(controller.transform.scale, 4);
  });

  test('缩放下限为 1', () {
    final controller = CoverViewerController(viewport: const Size(100, 100));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(50, 50)),
    );
    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(50, 50),
        scale: 0.2,
        pointerCount: 2,
      ),
    );
    expect(controller.transform.scale, 1);
    expect(controller.transform.offset, Offset.zero);
  });

  test('双指旋转直接叠加 rotation', () {
    final controller = CoverViewerController(viewport: const Size(200, 200));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(100, 100)),
    );
    controller.handleScaleUpdate(
      ScaleUpdateDetails(
        localFocalPoint: const Offset(100, 100),
        rotation: math.pi / 4,
        pointerCount: 2,
      ),
    );
    expect(controller.transform.rotation, closeTo(math.pi / 4, 1e-9));
  });

  test('单指绕视口中心旋转并按增量归一', () {
    final controller = CoverViewerController(viewport: const Size(200, 200));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(200, 100)),
    );
    controller.handleScaleUpdate(
      const ScaleUpdateDetails(localFocalPoint: Offset(100, 200), pointerCount: 1),
    );
    expect(controller.transform.rotation, closeTo(math.pi / 2, 1e-9));

    controller.handleScaleUpdate(
      const ScaleUpdateDetails(localFocalPoint: Offset(100, 0), pointerCount: 1),
    );
    expect(controller.transform.rotation, closeTo(-math.pi / 2, 1e-9));
  });

  test('单指跨 -π 边界的增量归一', () {
    final controller = CoverViewerController(viewport: const Size(200, 200));
    Offset point(double angle) => Offset(
          100 + 100 * math.cos(angle),
          100 + 100 * math.sin(angle),
        );
    controller.handleScaleStart(
      ScaleStartDetails(localFocalPoint: point(3 * math.pi / 4)),
    );
    controller.handleScaleUpdate(
      ScaleUpdateDetails(
        localFocalPoint: point(-3 * math.pi / 4),
        pointerCount: 1,
      ),
    );
    // Δ = -3π/2，归一为 +π/2。
    expect(controller.transform.rotation, closeTo(math.pi / 2, 1e-9));
  });

  test('pointerCount 为 0 的手势被忽略', () {
    final controller = CoverViewerController(viewport: const Size(200, 200));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(200, 100)),
    );
    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(100, 200),
        scale: 3,
        pointerCount: 0,
      ),
    );
    expect(controller.transform.isIdentity, isTrue);
  });

  test('手势结束把平移夹取在视口边界内', () {
    final controller = CoverViewerController(viewport: const Size(200, 200));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(100, 100)),
    );
    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(300, 300),
        scale: 2,
        pointerCount: 2,
      ),
    );
    controller.handleScaleEnd(const ScaleEndDetails());
    expect(controller.transform.offset, const Offset(100, 100));
  });

  test('reset 与 toggleZoom', () {
    final controller = CoverViewerController(viewport: const Size(200, 200));
    controller.handleScaleStart(
      const ScaleStartDetails(localFocalPoint: Offset(100, 100)),
    );
    controller.handleScaleUpdate(
      const ScaleUpdateDetails(
        localFocalPoint: Offset(100, 100),
        scale: 3,
        rotation: 1,
        pointerCount: 2,
      ),
    );
    controller.toggleZoom();
    expect(controller.transform.scale, 1);
    expect(controller.transform.offset, Offset.zero);
    expect(controller.transform.rotation, 1);

    controller.toggleZoom();
    expect(controller.transform.scale, 2);
    expect(controller.transform.offset, Offset.zero);

    controller.reset();
    expect(controller.transform.isIdentity, isTrue);
  });
}