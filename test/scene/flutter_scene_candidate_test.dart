import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/scene/flutter_scene_fixture_camera.dart';
import 'package:rhine_music_database/scene/flutter_scene_vulkan_entry.dart';
import 'package:rhine_music_database/scene/scene_fixture.dart';
import 'package:rhine_music_database/scene/scene_input.dart';
import 'package:rhine_music_database/scene/scene_state.dart';
import 'package:vector_math/vector_math.dart';

import 'scene_test_support.dart';

void main() {
  test('fixture camera keeps the exact fixture eye and engine view', () async {
    final fixture = await loadRepoSceneFixture();
    final camera = FixtureCamera(fixture.frame);

    expect(camera.rawEye, fixture.frame.eye);
    expect(camera.position.x, closeTo(fixture.frame.eye[0], 1e-4));
    expect(camera.position.y, closeTo(fixture.frame.eye[1], 1e-4));
    expect(camera.position.z, closeTo(fixture.frame.eye[2], 1e-4));

    final expected = Matrix4.fromList(fixture.frame.view);
    expected.setRow(0, expected.getRow(0).scaled(-1.0));
    expected.setRow(2, expected.getRow(2).scaled(-1.0));
    final actual = camera.getViewMatrix();
    for (var index = 0; index < 16; index += 1) {
      expect(actual.storage[index], closeTo(expected.storage[index], 1e-6));
    }
    expect(camera.forward.x, closeTo(expected.getRow(2).x, 1e-6));
    expect(camera.forward.y, closeTo(expected.getRow(2).y, 1e-6));
    expect(camera.forward.z, closeTo(expected.getRow(2).z, 1e-6));
    expect(actual.determinant(), closeTo(1.0, 1e-6));
    expect(camera.right.x, closeTo(actual.getRow(0).x, 1e-6));
    expect(camera.right.y, closeTo(actual.getRow(0).y, 1e-6));
    expect(camera.right.z, closeTo(actual.getRow(0).z, 1e-6));
  });

  test('fixture projection converts Qt depth range to standard P01', () async {
    final fixture = await loadRepoSceneFixture();
    final camera = FixtureCamera(fixture.frame);
    final projection = camera.projection as FixtureProjection;
    final matrix = projection.matrix;
    final raw = fixture.frame.projection;

    expect(matrix.storage[0], closeTo(-raw[0], 1e-4));
    expect(matrix.storage[5], closeTo(raw[5], 1e-4));
    expect(matrix.storage[8], closeTo(-raw[8], 1e-4));
    expect(matrix.storage[9], closeTo(-raw[9], 1e-4));
    expect(matrix.storage[10], closeTo((1.0 - raw[10]) / 2.0, 1e-6));
    expect(matrix.storage[11], 1.0);
    expect(matrix.storage[12], 0.0);
    expect(matrix.storage[14], closeTo(raw[14] / 2.0, 1e-4));
    expect(matrix.storage[15], 0.0);
  });

  test('fixture projection keeps vertical FOV when viewport aspect changes', () async {
    final fixture = await loadRepoSceneFixture();
    final camera = FixtureCamera(fixture.frame);
    final projection = camera.projection as FixtureProjection;
    final matrix = projection.matrix;

    final atFixtureAspect = projection.getProjectionMatrix(
      projection.baseAspect,
    );
    expect(atFixtureAspect.storage[0], closeTo(matrix.storage[0], 1e-9));
    expect(atFixtureAspect.storage[5], closeTo(matrix.storage[5], 1e-9));

    final wider = projection.getProjectionMatrix(projection.baseAspect * 2.0);
    expect(wider.storage[0], closeTo(matrix.storage[0] / 2.0, 1e-9));
    expect(wider.storage[5], closeTo(matrix.storage[5], 1e-9));
  });

  test('orbit, zoom, pan and reset mutate the same camera instance', () async {
    final fixture = await loadRepoSceneFixture();
    final camera = FixtureCamera(fixture.frame);
    final original = Matrix4.copy(camera.getViewMatrix());
    expect(camera.hasNonFixturePose, isFalse);

    camera.rotate(12.0, 6.0, 1080.0);
    expect(camera.hasNonFixturePose, isTrue);
    final rotated = Matrix4.copy(camera.getViewMatrix());
    expect(rotated.storage, isNot(orderedEquals(original.storage)));
    expect(rotated.determinant(), closeTo(1.0, 1e-6));
    expect(camera.right.x, closeTo(rotated.getRow(0).x, 1e-6));
    expect(camera.right.y, closeTo(rotated.getRow(0).y, 1e-6));
    expect(camera.right.z, closeTo(rotated.getRow(0).z, 1e-6));

    camera.zoom(1.1);
    camera.pan(3.0, -2.0, 1080.0);
    expect(camera.position.x.isFinite, isTrue);
    expect(camera.position.y.isFinite, isTrue);
    expect(camera.position.z.isFinite, isTrue);

    camera.reset();
    expect(camera.hasNonFixturePose, isFalse);
    for (var index = 0; index < 16; index += 1) {
      expect(camera.getViewMatrix().storage[index],
          closeTo(original.storage[index], 1e-6));
    }
  });

  test('six moments update the camera pose without rebuilding the entry', () async {
    final fixture = await loadRepoSceneFixture();
    final camera = FixtureCamera(fixture.frame);
    final base = Matrix4.copy(camera.getViewMatrix());

    camera.applyMoment(SceneMoment.coverBack, 0.0);
    expect(camera.hasNonFixturePose, isTrue);
    final cover = Matrix4.copy(camera.getViewMatrix());
    expect(cover.storage, isNot(orderedEquals(base.storage)));

    camera.applyMoment(SceneMoment.libraryIdle, 0.0);
    expect(camera.hasNonFixturePose, isFalse);
    for (var index = 0; index < 16; index += 1) {
      expect(camera.getViewMatrix().storage[index],
          closeTo(base.storage[index], 1e-6));
    }
  });

  test('fixture draw input keeps matrices and sentinels honest', () async {
    final fixture = await loadRepoSceneFixture();
    expect(fixture.frame.draws, hasLength(fixture.frame.drawCount));
    expect(fixture.frame.draws, hasLength(17));
    expect(fixture.frame.draws.every((draw) => draw.matrices.isEmpty), isTrue);
    expect(fixture.frame.draws.every((draw) => draw.matrixBuffer == -1), isTrue);
    expect(fixture.frame.draws.where((draw) => draw.mesh < 0), hasLength(4));
    expect(fixture.frame.draws.where((draw) => draw.shadowOnly), hasLength(1));
  });

  test('entry constructor and non-Android probe do not touch GPU', () async {
    final entry = FlutterSceneVulkanEntry();
    expect(entry.rejectIncompleteFixture, isTrue);
    expect(
      FlutterSceneVulkanEntry(rejectIncompleteFixture: false)
          .rejectIncompleteFixture,
      isFalse,
    );
    expect(entry.engineName, contains('flutter_scene 0.24.3'));
    expect(entry.isLoaded, isFalse);
    expect(entry.drawBindings, isEmpty);
    expect(entry.unmappedDraws, isEmpty);
    entry.dispose();

    final probe = const FlutterGpuVulkanProbe();
    expect(await probe.supportsVulkan(), isFalse);
  });

  group('fixture camera keeps Qt vertical pointer signs', () {
    test('positive dy rotates the eye upward from the fixture base', () async {
      final fixture = await loadRepoSceneFixture();
      final camera = FixtureCamera(fixture.frame);
      final pose = _fixturePose(fixture.frame);
      final before = camera.position.clone();
      const height = 1080.0;
      const dy = 100.0;

      camera.rotate(0.0, dy, height);

      // Qt: phi -= 2*pi*dy*0.65/height，phi 是 +Y 极角；候选 pitch 是仰角，
      // 因此 orbitPitch 必须减去同一个量，dy>0 时 eye.y 上升。
      final pitch = pose.pitch -
          SceneInputContract.rotateRadiansForPixels(
            dx: dy,
            viewportHeight: height,
          );
      final expectedY = pose.target.y + pose.radius * math.sin(pitch);
      expect(camera.position.y, closeTo(expectedY, 1e-6));
      expect(camera.position.y, greaterThan(before.y));
    });

    test('negative dy rotates the eye downward from the fixture base', () async {
      final fixture = await loadRepoSceneFixture();
      final camera = FixtureCamera(fixture.frame);
      final pose = _fixturePose(fixture.frame);
      final before = camera.position.clone();
      const height = 1080.0;
      const dy = -100.0;

      camera.rotate(0.0, dy, height);

      final pitch = pose.pitch -
          SceneInputContract.rotateRadiansForPixels(
            dx: dy,
            viewportHeight: height,
          );
      final expectedY = pose.target.y + pose.radius * math.sin(pitch);
      expect(camera.position.y, closeTo(expectedY, 1e-6));
      expect(camera.position.y, lessThan(before.y));
    });

    test('horizontal rotation keeps the existing Qt theta sign', () async {
      final fixture = await loadRepoSceneFixture();
      final camera = FixtureCamera(fixture.frame);
      final pose = _fixturePose(fixture.frame);
      const height = 1080.0;
      const dx = 100.0;

      camera.rotate(dx, 0.0, height);

      // 水平方向本来正确：theta 与 Qt 一样减去 2*pi*dx*0.65/height。
      final yaw = pose.yaw +
          SceneInputContract.rotateRadiansForPixels(
            dx: dx,
            viewportHeight: height,
          );
      final expected = pose.target +
          Vector3(
            pose.radius * math.cos(pose.pitch) * math.sin(yaw),
            pose.radius * math.sin(pose.pitch),
            pose.radius * math.cos(pose.pitch) * math.cos(yaw),
          );
      expect(camera.position.x, closeTo(expected.x, 1e-6));
      expect(camera.position.y, closeTo(expected.y, 1e-6));
      expect(camera.position.z, closeTo(expected.z, 1e-6));
    });

    test('positive dy pans the target along the current up axis', () async {
      final fixture = await loadRepoSceneFixture();
      final camera = FixtureCamera(fixture.frame);
      final pose = _fixturePose(fixture.frame);
      final up = camera.up.clone();
      final right = camera.right.clone();
      final beforeEye = camera.position.clone();
      final beforeTarget = pose.target.clone();
      const height = 1080.0;
      const dy = 40.0;
      final expected = dy *
          SceneInputContract.panWorldPerPixel(
            radius: pose.radius,
            viewportHeight: height,
          );

      camera.pan(0.0, dy, height);

      final eyeDelta = camera.position - beforeEye;
      expect(eyeDelta.dot(up), closeTo(expected, 1e-6));
      expect(eyeDelta.dot(right), closeTo(0.0, 1e-6));
      final target = camera.position + camera.forward * pose.radius;
      final targetDelta = target - beforeTarget;
      expect(targetDelta.dot(up), closeTo(expected, 1e-6));
      expect(targetDelta.dot(right), closeTo(0.0, 1e-6));
    });

    test('negative dy pans the target against the current up axis', () async {
      final fixture = await loadRepoSceneFixture();
      final camera = FixtureCamera(fixture.frame);
      final pose = _fixturePose(fixture.frame);
      final up = camera.up.clone();
      final beforeEye = camera.position.clone();
      const height = 1080.0;
      const dy = -40.0;
      final expected = dy *
          SceneInputContract.panWorldPerPixel(
            radius: pose.radius,
            viewportHeight: height,
          );

      camera.pan(0.0, dy, height);

      final eyeDelta = camera.position - beforeEye;
      expect(eyeDelta.dot(up), closeTo(expected, 1e-6));
      expect(eyeDelta.dot(up), lessThan(0.0));
    });

    test('horizontal pan keeps the existing right axis sign', () async {
      final fixture = await loadRepoSceneFixture();
      final camera = FixtureCamera(fixture.frame);
      final pose = _fixturePose(fixture.frame);
      final up = camera.up.clone();
      final right = camera.right.clone();
      final beforeEye = camera.position.clone();
      const height = 1080.0;
      const dx = 40.0;
      final expected = dx *
          SceneInputContract.panWorldPerPixel(
            radius: pose.radius,
            viewportHeight: height,
          );

      camera.pan(dx, 0.0, height);

      final eyeDelta = camera.position - beforeEye;
      expect(eyeDelta.dot(right), closeTo(expected, 1e-6));
      expect(eyeDelta.dot(up), closeTo(0.0, 1e-6));
    });

    test('diagonal pan stays one linear vector without axis clamping', () async {
      final fixture = await loadRepoSceneFixture();
      final camera = FixtureCamera(fixture.frame);
      final pose = _fixturePose(fixture.frame);
      final up = camera.up.clone();
      final right = camera.right.clone();
      final beforeEye = camera.position.clone();
      const height = 1080.0;
      const dx = 12.0;
      const dy = 9.0;
      final scale = SceneInputContract.panWorldPerPixel(
        radius: pose.radius,
        viewportHeight: height,
      );

      camera.pan(dx, dy, height);

      final eyeDelta = camera.position - beforeEye;
      final expected = right * (dx * scale) + up * (dy * scale);
      expect(eyeDelta.x, closeTo(expected.x, 1e-6));
      expect(eyeDelta.y, closeTo(expected.y, 1e-6));
      expect(eyeDelta.z, closeTo(expected.z, 1e-6));
      expect(eyeDelta.length, lessThan(SceneInputContract.maxPanDistance));
    });

    test('two-pointer input stays one pan event with both axes', () {
      final mapper = SceneInputMapper()..reset();
      expect(
        mapper.map(pointerCount: 2, scale: 1.0, dx: 0.0, dy: 0.0),
        isEmpty,
      );
      final events =
          mapper.map(pointerCount: 2, scale: 1.0, dx: 12.0, dy: 9.0);
      expect(events, hasLength(1));
      expect(events.single, isA<ScenePanInput>());
      final pan = events.single as ScenePanInput;
      expect(pan.dx, 12.0);
      expect(pan.dy, 9.0);
    });

    test('disabled gestures stay empty instead of rotating', () {
      final mapper = SceneInputMapper()..reset();
      expect(
        mapper.map(pointerCount: 2, scale: 1.0, dx: 4.0, dy: 4.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 3, scale: 1.0, dx: 9.0, dy: 9.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 3, scale: 1.0, dx: 9.0, dy: 9.0),
        isEmpty,
      );
      expect(
        mapper.map(pointerCount: 0, scale: 1.0, dx: 9.0, dy: 9.0),
        isEmpty,
      );
      final single = SceneInputMapper()..reset();
      expect(
        single.map(pointerCount: 1, scale: 1.0, dx: 2.0, dy: 2.0),
        isEmpty,
      );
      expect(
        single.map(pointerCount: 1, scale: 1.0, dx: double.nan, dy: 2.0),
        isEmpty,
      );
    });

    test('zero or negative viewport is rejected before camera math', () {
      expect(
        () => SceneInputContract.rotateRadiansForPixels(
          dx: 1.0,
          viewportHeight: 0.0,
        ),
        throwsArgumentError,
      );
      expect(
        () => SceneInputContract.rotateRadiansForPixels(
          dx: 1.0,
          viewportHeight: -1080.0,
        ),
        throwsArgumentError,
      );
      expect(
        () => SceneInputContract.panWorldPerPixel(
          radius: 142.2,
          viewportHeight: 0.0,
        ),
        throwsArgumentError,
      );
    });
  });
}

final class _FixturePose {
  const _FixturePose({
    required this.target,
    required this.radius,
    required this.pitch,
    required this.yaw,
  });

  final Vector3 target;
  final double radius;
  final double pitch;
  final double yaw;
}

_FixturePose _fixturePose(SceneFrameData frame) {
  final engineView = Matrix4.fromList(frame.view);
  engineView.setRow(0, engineView.getRow(0).scaled(-1.0));
  engineView.setRow(2, engineView.getRow(2).scaled(-1.0));
  final eye = Vector3(frame.eye[0], frame.eye[1], frame.eye[2]);
  final forward = engineView.getRow(2).xyz.normalized();
  final target = eye + forward * frame.focus;
  final offset = eye - target;
  final radius = offset.length;
  final pitch = math.asin((offset.y / radius).clamp(-1.0, 1.0));
  final yaw = math.atan2(offset.x, offset.z);
  return _FixturePose(
    target: target,
    radius: radius,
    pitch: pitch,
    yaw: yaw,
  );
}