import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/scene/scene.dart';

import 'scene_test_support.dart';

void main() {
  group('固定资产 GLB', () {
    test('两个 GLB 都是有效的 glTF 2.0 容器', () async {
      final source = repoSceneAssetSource();
      final assembly = SceneGlbDescriptor.parse(
        SceneAssetPaths.assembly,
        await source.read(SceneAssetPaths.assembly),
      );
      final cassette = SceneGlbDescriptor.parse(
        SceneAssetPaths.cassette,
        await source.read(SceneAssetPaths.cassette),
      );

      expect(assembly.byteLength, 3343744);
      expect(assembly.glbVersion, 2);
      expect(assembly.jsonChunkLength, 22768);
      expect(assembly.binaryChunkLength, 3320948);
      expect(assembly.sceneCount, 1);
      expect(assembly.nodeCount, 22);
      expect(assembly.meshCount, 22);
      expect(assembly.materialCount, 16);
      expect(assembly.generator, contains('Khronos glTF Blender I/O v4.5.51'));

      expect(cassette.byteLength, 3565116);
      expect(cassette.glbVersion, 2);
      expect(cassette.jsonChunkLength, 18252);
      expect(cassette.binaryChunkLength, 3546836);
      expect(cassette.sceneCount, 1);
      expect(cassette.nodeCount, 17);
      expect(cassette.meshCount, 17);
      expect(cassette.materialCount, 17);
      expect(cassette.generator, contains('Khronos glTF Blender I/O v4.5.51'));
    });

    test('拒绝错误 magic、版本和截断文件', () async {
      final bytes = await repoSceneAssetSource().read(SceneAssetPaths.assembly);

      final badMagic = Uint8List.fromList(bytes);
      ByteData.sublistView(badMagic).setUint32(0, 0, Endian.little);
      expect(
        () => SceneGlbDescriptor.parse('bad-magic.glb', badMagic),
        throwsA(isA<SceneFixtureException>()),
      );

      final badVersion = Uint8List.fromList(bytes);
      ByteData.sublistView(badVersion).setUint32(4, 3, Endian.little);
      expect(
        () => SceneGlbDescriptor.parse('bad-version.glb', badVersion),
        throwsA(isA<SceneFixtureException>()),
      );

      final truncated = Uint8List.sublistView(bytes, 0, 100);
      expect(
        () => SceneGlbDescriptor.parse('truncated.glb', truncated),
        throwsA(isA<SceneFixtureException>()),
      );
    });

    test('拒绝重复 JSON chunk 与缺失 BIN chunk', () async {
      final bytes = await repoSceneAssetSource().read(SceneAssetPaths.assembly);
      final data = ByteData.sublistView(bytes);
      final jsonLength = data.getUint32(12, Endian.little);
      final binHeader = 12 + 8 + jsonLength;

      final duplicateJson = Uint8List.fromList(bytes);
      ByteData.sublistView(duplicateJson).setUint32(
            binHeader + 4,
            0x4E4F534A,
            Endian.little,
          );
      expect(
        () => SceneGlbDescriptor.parse('duplicate-json.glb', duplicateJson),
        throwsA(isA<SceneFixtureException>()),
      );

      final missingBin = Uint8List.fromList(bytes);
      ByteData.sublistView(missingBin).setUint32(
            binHeader + 4,
            0x12345678,
            Endian.little,
          );
      expect(
        () => SceneGlbDescriptor.parse('missing-bin.glb', missingBin),
        throwsA(isA<SceneFixtureException>()),
      );
    });

    test('拒绝未对齐、JSON 非首 chunk 与尾部多余字节', () async {
      final bytes = await repoSceneAssetSource().read(SceneAssetPaths.assembly);
      final data = ByteData.sublistView(bytes);
      final jsonLength = data.getUint32(12, Endian.little);

      final misaligned = Uint8List.fromList(bytes);
      ByteData.sublistView(misaligned).setUint32(
            12,
            jsonLength + 1,
            Endian.little,
          );
      expect(
        () => SceneGlbDescriptor.parse('misaligned.glb', misaligned),
        throwsA(isA<SceneFixtureException>()),
      );

      final jsonNotFirst = Uint8List.fromList(bytes);
      ByteData.sublistView(jsonNotFirst).setUint32(
            16,
            0x004E4942,
            Endian.little,
          );
      expect(
        () => SceneGlbDescriptor.parse('json-not-first.glb', jsonNotFirst),
        throwsA(isA<SceneFixtureException>()),
      );

      final trailing = Uint8List(bytes.length + 4);
      trailing.setAll(0, bytes);
      ByteData.sublistView(trailing).setUint32(
            8,
            trailing.length,
            Endian.little,
          );
      expect(
        () => SceneGlbDescriptor.parse('trailing.glb', trailing),
        throwsA(isA<SceneFixtureException>()),
      );
    });
  });

  group('SceneFixture', () {
    test('加载并校验 fixture 与 slots 的固定契约', () async {
      final fixture = await loadRepoSceneFixture();

      expect(fixture.frame.mode, 'archive');
      expect(fixture.frame.projection, hasLength(16));
      expect(fixture.frame.view, hasLength(16));
      expect(fixture.frame.eye, hasLength(3));
      expect(fixture.frame.aoProjection, hasLength(16));
      expect(fixture.frame.background, hasLength(3));
      expect(fixture.frame.fogColor, hasLength(3));
      expect(fixture.frame.near, 5.0);
      expect(fixture.frame.far, 300.0);
      expect(fixture.frame.focus, closeTo(142.2012437528393, 0.0000001));
      expect(fixture.frame.aperture, closeTo(0.0003, 0.0000001));
      expect(fixture.frame.detail, 0.0);
      expect(fixture.frame.discAngle, 0.0);
      expect(fixture.frame.viewer, isFalse);
      expect(fixture.frame.viewerReady, isFalse);
      expect(fixture.frame.reference, isTrue);
      expect(fixture.frame.drawCount, 17);
      expect(fixture.rayCount, 4);

      expect(fixture.camera.projection, fixture.frame.projection);
      expect(fixture.camera.view, fixture.frame.view);
      expect(fixture.camera.eye, fixture.frame.eye);
      expect(fixture.camera.near, 5.0);
      expect(fixture.camera.far, 300.0);

      expect(fixture.slots.columns, <String>[
        '搜索结果',
        '喜欢的歌曲',
        '我的歌单',
        '收藏歌单',
        '收藏专辑',
      ]);
      expect(fixture.slots.categories, fixture.slots.columns);
      expect(fixture.slots.records, hasLength(40));
      expect(fixture.slots.forCategory('搜索结果'), hasLength(8));
      expect(fixture.slots.forCategory('收藏专辑'), hasLength(8));
      expect(fixture.slots.byId('SLOT-1-1')?.title, '音乐槽位');
      expect(fixture.slots.byId('SLOT-5-8')?.category, '收藏专辑');
      expect(fixture.slots.byId('missing'), isNull);
      expect(
        fixture.slots.countsByCategory.values.every((count) => count == 8),
        isTrue,
      );
    });

    test('fixture 缺少 frame 时明确失败', () async {
      final source = repoSceneAssetSource();
      expect(
        () => SceneFixture.fromBytes(
          assets: source,
          fixtureBytes: Uint8List.fromList(utf8.encode('{}')),
          slotsBytes: repoAssetBytes(SceneAssetPaths.slots),
          assemblyBytes: repoAssetBytes(SceneAssetPaths.assembly),
          cassetteBytes: repoAssetBytes(SceneAssetPaths.cassette),
        ),
        throwsA(isA<SceneFixtureException>()),
      );
    });
  });

  group('SceneSlotCatalog', () {
    Map<String, dynamic> validSlots() {
      return <String, dynamic>{
        'columns': <String>['搜索结果', '喜欢的歌曲'],
        'categories': <String>['搜索结果', '喜欢的歌曲'],
        'records': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'SLOT-1-1',
            'title': '音乐槽位',
            'category': '搜索结果',
          },
          <String, dynamic>{
            'id': 'SLOT-2-1',
            'title': '音乐槽位',
            'category': '喜欢的歌曲',
          },
        ],
      };
    }

    test('接受分类一致且 id 唯一的记录', () {
      final catalog = SceneSlotCatalog.fromJson(validSlots());
      expect(catalog.records, hasLength(2));
      expect(catalog.countsByCategory['搜索结果'], 1);
      expect(catalog.countsByCategory['喜欢的歌曲'], 1);
    });

    test('拒绝重复列、未知分类和重复 id', () {
      final duplicateColumns = validSlots()..['columns'] = <String>['搜索结果', '搜索结果'];
      expect(
        () => SceneSlotCatalog.fromJson(duplicateColumns),
        throwsA(isA<SceneFixtureException>()),
      );

      final unknownCategory = validSlots();
      unknownCategory['records'] = <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'SLOT-9-1',
          'title': '音乐槽位',
          'category': '不存在',
        },
      ];
      expect(
        () => SceneSlotCatalog.fromJson(unknownCategory),
        throwsA(isA<SceneFixtureException>()),
      );

      final duplicateId = validSlots();
      duplicateId['records'] = <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'SLOT-1-1',
          'title': '音乐槽位',
          'category': '搜索结果',
        },
        <String, dynamic>{
          'id': 'SLOT-1-1',
          'title': '音乐槽位',
          'category': '喜欢的歌曲',
        },
      ];
      expect(
        () => SceneSlotCatalog.fromJson(duplicateId),
        throwsA(isA<SceneFixtureException>()),
      );
    });
  });
}
