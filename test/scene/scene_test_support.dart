import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:rhine_music_database/scene/scene.dart';

Uint8List repoAssetBytes(String assetPath) {
  return File(assetPath).readAsBytesSync();
}

SceneAssetSource repoSceneAssetSource() {
  return MemorySceneAssetSource(<String, List<int>>{
    SceneAssetPaths.assembly: repoAssetBytes(SceneAssetPaths.assembly),
    SceneAssetPaths.cassette: repoAssetBytes(SceneAssetPaths.cassette),
    SceneAssetPaths.fixture: repoAssetBytes(SceneAssetPaths.fixture),
    SceneAssetPaths.slots: repoAssetBytes(SceneAssetPaths.slots),
  });
}

Future<SceneFixture> loadRepoSceneFixture() {
  return SceneFixture.load(repoSceneAssetSource());
}

final class FakeVulkanSceneEntry implements VulkanSceneEntry {
  FakeVulkanSceneEntry({this.engineName = 'fake-vulkan'});

  @override
  final String engineName;

  int initializeCalls = 0;
  int loadCalls = 0;
  int disposeCalls = 0;
  SceneFixture? loadedFixture;
  SceneState? lastState;

  @override
  Future<void> initialize() async {
    initializeCalls += 1;
  }

  @override
  Future<void> load(SceneFixture fixture) async {
    loadCalls += 1;
    loadedFixture = fixture;
  }

  @override
  Widget build(SceneState state) {
    lastState = state;
    return Text('fake-scene-' + state.moment.wireName);
  }

  @override
  void dispose() {
    disposeCalls += 1;
  }
}

final class StaticVulkanProbe implements SceneVulkanProbe {
  const StaticVulkanProbe(this.value);

  final bool value;

  @override
  Future<bool> supportsVulkan() async => value;
}
