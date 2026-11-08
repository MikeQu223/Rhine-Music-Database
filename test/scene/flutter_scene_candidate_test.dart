import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/scene/flutter_scene_fixture_camera.dart';
import 'package:rhine_music_database/scene/flutter_scene_vulkan_entry.dart';
import 'package:rhine_music_database/scene/scene_fixture.dart';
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
}