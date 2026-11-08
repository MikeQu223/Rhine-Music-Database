import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/scene/scene.dart';

import 'scene_test_support.dart';

void main() {
  group('Qt scene fixture export schema', () {
    test('保留接近 1 的真实 float quality，并把缺失 rays 标成未捕获', () {
      final fixture = _parse(_exportedFixture(quality: 0.9999999469966433));

      expect(fixture.schema, SceneFixtureSchema.qtExport);
      expect(fixture.rayCount, isNull);
      expect(fixture.hasRays, isFalse);

      final draw = fixture.frame.draws.single;
      expect(draw.quality, isA<double>());
      expect(draw.quality, 0.9999999469966433);
      expect(draw.quality, isNot(1.0));
      expect(draw.matrices, hasLength(1));
      expect(draw.matrices.single, hasLength(16));
      expect(draw.themes, <int>[1]);
      expect(draw.instanceIds, isEmpty);
      expect(draw.instanceIdsComplete, isFalse);

      final codes = fixture.diagnostics.map((item) => item.code).toSet();
      expect(codes, contains(SceneFixtureDiagnosticCode.raysUnavailable));
      expect(codes, contains(SceneFixtureDiagnosticCode.geometryNotCaptured));
      expect(codes, contains(SceneFixtureDiagnosticCode.materialsNotCaptured));
      expect(codes, contains(SceneFixtureDiagnosticCode.animationNotCaptured));
    });

    test('整数 quality 仍然兼容并提升为 double', () {
      final fixture = _parse(_exportedFixture(quality: 1));

      final draw = fixture.frame.draws.single;
      expect(draw.quality, isA<double>());
      expect(draw.quality, 1.0);
    });

    test('导出 schema 原样保留 instance ids 且不补身份', () {
      final fixture = _parse(
        _exportedFixture(
          count: 2,
          instanceIds: <Object?>[7, 9],
          instanceIdsComplete: true,
        ),
      );

      final draw = fixture.frame.draws.single;
      expect(draw.instanceIds, <int>[7, 9]);
      expect(draw.instanceIdsComplete, isTrue);
    });

    test('旧资产 schema 仍要求非空 rays', () {
      expect(
        () => _parse(_exportedFixture(schema: null)),
        throwsA(isA<SceneFixtureException>()),
      );
    });

    test('带 rays 的旧资产 schema 仍是 asset 且没有未捕获诊断', () {
      final fixture = _parse(
        _exportedFixture(schema: null, includeRays: true),
      );

      expect(fixture.schema, SceneFixtureSchema.asset);
      expect(fixture.rayCount, 4);
      expect(fixture.hasRays, isTrue);
      expect(fixture.diagnostics, isEmpty);
    });

    test('未知 schema 不被宽松接受', () {
      expect(
        () => _parse(_exportedFixture(schema: 'rhine.qt-scene-fixture/2')),
        throwsA(isA<SceneFixtureException>()),
      );
    });

    test('导出 schema 缺少 export 捕获声明时拒绝', () {
      final fixture = _exportedFixture();
      final export = fixture['export'] as Map<String, dynamic>;
      export.remove('geometry');

      expect(
        () => _parse(fixture),
        throwsA(isA<SceneFixtureException>()),
      );
    });

    test('导出 schema 保留 native 矩阵和 themes 的严格校验', () {
      expect(
        () => _parse(
          _exportedFixture(
            matrices: <Object?>[
              <Object?>[1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0],
            ],
          ),
        ),
        throwsA(isA<SceneFixtureException>()),
      );
      expect(
        () => _parse(_exportedFixture(themes: <Object?>[0.5])),
        throwsA(isA<SceneFixtureException>()),
      );
    });
  });

  group('quality 拒绝非法值', () {
    test('非 finite、越界和非数字都被拒绝', () {
      for (final quality in <Object>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
        -0.1,
        1.0000001,
        '0.5',
      ]) {
        expect(
          () => SceneDrawRecord.fromJson(_drawJson(quality: quality)),
          throwsA(isA<SceneFixtureException>()),
          reason: 'quality=$quality',
        );
      }
    });

    test('instance ids 类型错误被拒绝', () {
      for (final instanceIds in <Object>[
        <Object?>[7, '9'],
        '7,9',
      ]) {
        expect(
          () => SceneDrawRecord.fromJson(_drawJson(instanceIds: instanceIds)),
          throwsA(isA<SceneFixtureException>()),
          reason: 'instanceIds=$instanceIds',
        );
      }
      expect(
        () => SceneDrawRecord.fromJson(_drawJson(instanceIdsComplete: 1)),
        throwsA(isA<SceneFixtureException>()),
      );
    });
  });
}

SceneFixture _parse(Map<String, dynamic> fixture) {
  return SceneFixture.fromBytes(
    assets: MemorySceneAssetSource(<String, List<int>>{}),
    fixtureBytes: _bytes(fixture),
    slotsBytes: _bytes(_slotsJson()),
    assemblyBytes: repoAssetBytes(SceneAssetPaths.assembly),
    cassetteBytes: repoAssetBytes(SceneAssetPaths.cassette),
  );
}

Uint8List _bytes(Map<String, dynamic> value) {
  return Uint8List.fromList(utf8.encode(jsonEncode(value)));
}

Map<String, dynamic> _slotsJson() {
  return <String, dynamic>{
    'columns': <String>['albums'],
    'categories': <String>['albums'],
    'records': <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'album-1',
        'title': 'Album 1',
        'category': 'albums',
      },
    ],
  };
}

Map<String, dynamic> _exportedFixture({
  Object? quality = 0.9999999469966433,
  String? schema = SceneFixture.qtExportSchemaId,
  bool includeRays = false,
  List<Object?>? matrices,
  List<Object?>? themes,
  int count = 1,
  Object? instanceIds = const <Object?>[],
  Object? instanceIdsComplete = false,
}) {
  final fixture = <String, dynamic>{
    'frame': _frameJson(
      quality: quality,
      matrices: matrices,
      themes: themes,
      count: count,
      instanceIds: instanceIds,
      instanceIdsComplete: instanceIdsComplete,
    ),
  };
  if (schema != null) {
    fixture['schema'] = schema;
  }
  if (schema == SceneFixture.qtExportSchemaId) {
    fixture['source'] = <String, dynamic>{
      'frame': 'Engine::m_frame',
      'drawBuffers': 'Scene::drawBuffers',
      'frameTime': 12.5,
      'frameMode': 'archive',
    };
    fixture['export'] = <String, dynamic>{
      'drawCount': 1,
      'instanceCount': count,
      'nativeThemeDrawCount': 1,
      'drawThemeFallbackCount': 0,
      'drawsWithoutInstanceIds': 1,
      'matrixEncoding': 'float32[16] column-major per instance, emitted as '
          'JSON number[16] in source byte order; no transpose',
      'themeEncoding': 'float32 per instance; only exact 0/1 values are '
          'emitted as int[]; any other value aborts the export instead of '
          'quantizing',
      'instanceIdEncoding': 'uint32 per instance, emitted as JSON integer[]; '
          'empty means the producer supplied no stable identities',
      'byteOrder': 'little-endian',
      'geometry': <String, dynamic>{
        'captured': false,
        'reason': 'draw.asset/mesh refer to existing GLB assets and slots; '
            'this artifact does not read or embed geometry',
      },
      'materials': <String, dynamic>{
        'captured': false,
        'reason': 'material parameters are copied from the frame; texture '
            'and material payloads are not embedded',
      },
      'animation': <String, dynamic>{
        'captured': false,
        'reason': 'single frame only; no keyframes, timeline, or motion '
            'history',
      },
      'qtState': 'qt-state.json',
    };
  }
  if (includeRays) {
    fixture['rays'] = List<Object?>.filled(4, const <String, Object?>{});
  }
  return fixture;
}

Map<String, dynamic> _frameJson({
  required Object? quality,
  List<Object?>? matrices,
  List<Object?>? themes,
  int count = 1,
  Object? instanceIds = const <Object?>[],
  Object? instanceIdsComplete = false,
}) {
  return <String, dynamic>{
    'projection': _identity(),
    'view': _identity(),
    'eye': <double>[0, 0, 5],
    'aoProjection': _identity(),
    'background': <double>[0, 0, 0],
    'fogColor': <double>[0, 0, 0],
    'near': 5,
    'far': 300,
    'focus': 10.0,
    'aperture': 0.0003,
    'detail': 1.0,
    'discAngle': 0.5,
    'fogNear': 1.0,
    'fogFar': 100.0,
    'time': 12.5,
    'mode': 'archive',
    'viewer': false,
    'viewerReady': false,
    'reference': true,
    'draws': <Object?>[
      _drawJson(
        quality: quality,
        matrices: matrices,
        themes: themes,
        count: count,
        instanceIds: instanceIds,
        instanceIdsComplete: instanceIdsComplete,
      ),
    ],
  };
}

Map<String, dynamic> _drawJson({
  Object? quality = 0.9999999469966433,
  List<Object?>? matrices,
  List<Object?>? themes,
  int count = 1,
  Object? instanceIds = const <Object?>[],
  Object? instanceIdsComplete = false,
}) {
  return <String, dynamic>{
    'asset': 'archive-assembly.glb',
    'attenuation': <double>[1, 1, 1],
    'attenuationDistance': 1.0,
    'castShadow': true,
    'clarity': 0.0,
    'clearcoat': 0.0,
    'clearcoatRoughness': 0.0,
    'color': <double>[1, 1, 1],
    'count': count,
    'depthWrite': true,
    'floor': false,
    'id': 7,
    'instanced': true,
    'ior': 1.5,
    'label': false,
    'matrices': matrices ?? <Object?>[_identity()],
    'matrixBuffer': 0,
    'mesh': 2,
    'metalness': 0.0,
    'musicKey': null,
    'musicSelected': false,
    'name': 'card-7',
    'opacity': 1.0,
    'order': 0,
    'quality': quality,
    'roughness': 0.5,
    'shadowOnly': false,
    'side': 0,
    'subdued': 0,
    'theme': 1,
    'themeBuffer': 0,
    'themes': themes ?? <Object?>[1],
    'thickness': 0.0,
    'transmission': 0.0,
    'transparent': false,
    'instanceIds': instanceIds,
    'instanceIdsComplete': instanceIdsComplete,
  };
}

List<double> _identity() {
  return <double>[
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
  ];
}
