/// 3D 场景后端公共类型（计划 §3.11）；首版固定 Vulkan，GLES 仅保留桩。
library;

import '../core/json.dart';

enum SceneBackendKind {
  vulkan('vulkan'),
  gles('gles');

  const SceneBackendKind(this.wire);

  final String wire;
}

class SceneFixture {
  const SceneFixture({
    required this.id,
    this.assets = const <String>[],
    this.data = const <String, Object?>{},
  });

  final String id;
  final List<String> assets;
  final Map<String, Object?> data;

  factory SceneFixture.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    final assets = <String>[];
    for (final entry in asJsonList(map['assets'])) {
      if (entry is String) {
        assets.add(entry);
      }
    }
    final data = asJsonMap(map['data']) ?? const <String, Object?>{};
    return SceneFixture(
      id: asString(map['id']),
      assets: List<String>.unmodifiable(assets),
      data: Map<String, Object?>.unmodifiable(data),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'assets': assets,
        'data': data,
      };
}

class SceneState {
  const SceneState({
    required this.scene,
    required this.revision,
    this.payload = const <String, Object?>{},
  });

  /// 场景状态标识，例如 idle/playing/detail/lyrics/cover-front/cover-back。
  final String scene;
  final int revision;
  final Map<String, Object?> payload;

  factory SceneState.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    return SceneState(
      scene: asString(map['scene']),
      revision: asInt(map['revision']),
      payload: Map<String, Object?>.unmodifiable(
        asJsonMap(map['payload']) ?? const <String, Object?>{},
      ),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'scene': scene,
        'revision': revision,
        'payload': payload,
      };
}

abstract class SceneBackend {
  SceneBackendKind get kind;

  /// 首版只支持 Vulkan；GLES 桩必须返回 false。
  bool get isSupportedKind;

  Future<bool> isAvailable();

  Future<void> load(SceneFixture fixture);

  Future<void> build(SceneState state);

  Future<void> dispose();
}

/// OpenGL ES 不纳入首版验证；实现保留接口，但不可用。
class GlesSceneBackend implements SceneBackend {
  const GlesSceneBackend();

  @override
  SceneBackendKind get kind => SceneBackendKind.gles;

  @override
  bool get isSupportedKind => false;

  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<void> load(SceneFixture fixture) async {
    throw UnimplementedError('OpenGL ES 场景后端不在首版范围内');
  }

  @override
  Future<void> build(SceneState state) async {
    throw UnimplementedError('OpenGL ES 场景后端不在首版范围内');
  }

  @override
  Future<void> dispose() async {}
}
