import 'dart:convert';
import 'dart:typed_data';

import 'scene_asset_source.dart';

/// 固定资产路径；与计划 §3.6 和 Assets/android-3d/ 的现有文件一致。
abstract final class SceneAssetPaths {
  static const String assembly = 'Assets/android-3d/archive-assembly.glb';
  static const String cassette = 'Assets/android-3d/archive-cassette.glb';
  static const String fixture = 'Assets/android-3d/scene-fixture.json';
  static const String slots = 'Assets/android-3d/slots.json';
}

/// scene-fixture.json、slots.json 或 GLB 不满足契约时抛出。
final class SceneFixtureException implements Exception {
  const SceneFixtureException(this.message, {this.assetPath});

  final String message;
  final String? assetPath;

  @override
  String toString() {
    final path = assetPath;
    return path == null
        ? 'SceneFixtureException: $message'
        : 'SceneFixtureException($path): $message';
  }
}

/// fixture 文档的 schema 类别。
///
/// 旧资产 fixture 没有顶层 `schema`，必须携带非空 `rays`；Qt 导出器
/// 生成的 `rhine.qt-scene-fixture/1` 只保证 frame 的原生 drawBuffers
/// 字段，不包含 rays。
enum SceneFixtureSchema {
  /// Assets/android-3d/scene-fixture.json 及同形的旧资产。
  asset,

  /// `rhine.qt-scene-fixture/1` 离线导出；缺失能力必须显式诊断。
  qtExport,
}

/// 已解析但未捕获的能力；不是加载失败，也不允许被静默忽略。
enum SceneFixtureDiagnosticCode {
  /// 导出 schema 不含 rays；不能凭空生成光束数据。
  raysUnavailable,

  /// 导出没有嵌入几何；draw.asset/mesh 仍引用既有 GLB。
  geometryNotCaptured,

  /// 导出没有嵌入纹理/材质负载。
  materialsNotCaptured,

  /// 导出只有单帧，没有关键帧或运动历史。
  animationNotCaptured,
}

/// 一条显式的未捕获能力诊断。
final class SceneFixtureDiagnostic {
  const SceneFixtureDiagnostic({required this.code, required this.message});

  final SceneFixtureDiagnosticCode code;
  final String message;
}

/// 一个已校验的 GLB 容器摘要。
///
/// 只解析容器头和 glTF JSON 的计数，不创建 GPU 资源。M0.5 静态阶段用它
/// 证明资产真实存在且结构可读；设备阶段再由 Vulkan 入口上传。
final class SceneGlbDescriptor {
  const SceneGlbDescriptor({
    required this.assetPath,
    required this.byteLength,
    required this.glbVersion,
    required this.jsonChunkLength,
    required this.binaryChunkLength,
    required this.generator,
    required this.sceneCount,
    required this.nodeCount,
    required this.meshCount,
    required this.materialCount,
  });

  final String assetPath;
  final int byteLength;
  final int glbVersion;
  final int jsonChunkLength;
  final int binaryChunkLength;
  final String generator;
  final int sceneCount;
  final int nodeCount;
  final int meshCount;
  final int materialCount;

  bool get hasBinaryChunk => binaryChunkLength > 0;

  static const int _magic = 0x46546C67;
  static const int _jsonChunkType = 0x4E4F534A;
  static const int _binChunkType = 0x004E4942;

  static SceneGlbDescriptor parse(String assetPath, Uint8List bytes) {
    if (bytes.length < 12) {
      throw SceneFixtureException('GLB 文件短于 12 字节', assetPath: assetPath);
    }
    final data = ByteData.sublistView(bytes);
    final magic = data.getUint32(0, Endian.little);
    if (magic != _magic) {
      throw SceneFixtureException('GLB magic 不是 glTF', assetPath: assetPath);
    }
    final version = data.getUint32(4, Endian.little);
    if (version != 2) {
      throw SceneFixtureException('GLB 版本不是 2', assetPath: assetPath);
    }
    final declaredLength = data.getUint32(8, Endian.little);
    if (declaredLength != bytes.length) {
      throw SceneFixtureException(
        'GLB 声明长度与文件长度不一致',
        assetPath: assetPath,
      );
    }

    int? jsonChunkLength;
    int? binaryChunkLength;
    Uint8List? jsonBytes;
    var offset = 12;
    var chunkIndex = 0;
    while (offset + 8 <= bytes.length) {
      final chunkLength = data.getUint32(offset, Endian.little);
      final chunkType = data.getUint32(offset + 4, Endian.little);
      if (chunkIndex == 0 && chunkType != _jsonChunkType) {
        throw SceneFixtureException(
          'GLB 第一个 chunk 必须是 JSON',
          assetPath: assetPath,
        );
      }
      if (chunkLength % 4 != 0) {
        throw SceneFixtureException(
          'GLB chunk 长度不是 4 字节对齐',
          assetPath: assetPath,
        );
      }
      final chunkStart = offset + 8;
      final chunkEnd = chunkStart + chunkLength;
      if (chunkEnd > bytes.length) {
        throw SceneFixtureException('GLB chunk 越界', assetPath: assetPath);
      }
      if (chunkType == _jsonChunkType) {
        if (jsonChunkLength != null) {
          throw SceneFixtureException('GLB 含多个 JSON chunk', assetPath: assetPath);
        }
        jsonChunkLength = chunkLength;
        jsonBytes = Uint8List.sublistView(bytes, chunkStart, chunkEnd);
      } else if (chunkType == _binChunkType) {
        if (binaryChunkLength != null) {
          throw SceneFixtureException('GLB 含多个 BIN chunk', assetPath: assetPath);
        }
        binaryChunkLength = chunkLength;
      }
      offset = chunkEnd;
      chunkIndex += 1;
    }
    if (offset != bytes.length) {
      throw SceneFixtureException(
        'GLB 末尾有多余字节或 chunk 不完整',
        assetPath: assetPath,
      );
    }
    final jsonLength = jsonChunkLength;
    final binLength = binaryChunkLength;
    final jsonChunk = jsonBytes;
    if (jsonLength == null || jsonChunk == null) {
      throw SceneFixtureException('GLB 缺少 JSON chunk', assetPath: assetPath);
    }
    if (binLength == null) {
      throw SceneFixtureException('GLB 缺少 BIN chunk', assetPath: assetPath);
    }

    final json = _decodeJson(jsonChunk, assetPath);
    final asset = _asMap(json['asset'], 'asset', assetPath);
    final assetVersion = asset['version'];
    if (assetVersion is! String || !assetVersion.startsWith('2.')) {
      throw SceneFixtureException('glTF asset.version 不是 2.x', assetPath: assetPath);
    }
    final meshes = _list(json, 'meshes');
    final materials = _list(json, 'materials');
    final nodes = _list(json, 'nodes');
    final scenes = _list(json, 'scenes');
    if (meshes.isEmpty) {
      throw SceneFixtureException('glTF 不含 mesh', assetPath: assetPath);
    }
    if (nodes.isEmpty) {
      throw SceneFixtureException('glTF 不含 node', assetPath: assetPath);
    }
    if (scenes.isEmpty) {
      throw SceneFixtureException('glTF 不含 scene', assetPath: assetPath);
    }

    return SceneGlbDescriptor(
      assetPath: assetPath,
      byteLength: bytes.length,
      glbVersion: version,
      jsonChunkLength: jsonLength,
      binaryChunkLength: binLength,
      generator: asset['generator'] is String ? asset['generator'] as String : '',
      sceneCount: scenes.length,
      nodeCount: nodes.length,
      meshCount: meshes.length,
      materialCount: materials.length,
    );
  }
}

/// 同一相机 FOV/位置对应的投影、视图和裁剪参数。
final class SceneCamera {
  SceneCamera({
    required List<double> projection,
    required List<double> view,
    required List<double> eye,
    required this.near,
    required this.far,
  })  : projection = List<double>.unmodifiable(projection),
        view = List<double>.unmodifiable(view),
        eye = List<double>.unmodifiable(eye) {
    if (this.projection.length != 16) {
      throw ArgumentError.value(this.projection.length, 'projection.length');
    }
    if (this.view.length != 16) {
      throw ArgumentError.value(this.view.length, 'view.length');
    }
    if (this.eye.length != 3) {
      throw ArgumentError.value(this.eye.length, 'eye.length');
    }
  }

  factory SceneCamera.fromFrame(SceneFrameData frame) {
    return SceneCamera(
      projection: frame.projection,
      view: frame.view,
      eye: frame.eye,
      near: frame.near,
      far: frame.far,
    );
  }

  final List<double> projection;
  final List<double> view;
  final List<double> eye;
  final double near;
  final double far;
}

/// scene-fixture.json 的一条 draw 记录。
///
/// 该记录只描述静态输入，不声称已经还原 Qt drawBuffers 中的实例矩阵。
/// [matrices] 为空表示输入没有捕获实例矩阵，不能当作 identity 布局。
final class SceneDrawRecord {
  const SceneDrawRecord({
    required this.asset,
    required this.attenuation,
    required this.attenuationDistance,
    required this.castShadow,
    required this.clarity,
    required this.clearcoat,
    required this.clearcoatRoughness,
    required this.color,
    required this.count,
    required this.depthWrite,
    required this.floor,
    required this.id,
    required this.instanced,
    required this.ior,
    required this.label,
    required this.matrices,
    required this.matrixBuffer,
    required this.mesh,
    required this.metalness,
    required this.musicKey,
    required this.musicSelected,
    required this.name,
    required this.opacity,
    required this.order,
    required this.quality,
    required this.roughness,
    required this.shadowOnly,
    required this.side,
    required this.subdued,
    required this.theme,
    required this.themeBuffer,
    required this.themes,
    required this.thickness,
    required this.transmission,
    required this.transparent,
    this.instanceIds = const <int>[],
    this.instanceIdsComplete = false,
  });

  factory SceneDrawRecord.fromJson(Map<String, dynamic> json) {
    final rawMatrices = _list(json, 'matrices');
    final matrices = <List<double>>[];
    for (final rawMatrix in rawMatrices) {
      if (rawMatrix is! List) {
        throw SceneFixtureException('draw.matrices 的元素必须是数组');
      }
      final matrix = <double>[];
      for (final value in rawMatrix) {
        if (value is! num || !value.isFinite) {
          throw SceneFixtureException('draw.matrices 含非有限数字');
        }
        matrix.add(value.toDouble());
      }
      if (matrix.length != 16) {
        throw SceneFixtureException('draw.matrices 的矩阵必须包含 16 个数字');
      }
      matrices.add(List<double>.unmodifiable(matrix));
    }
    final rawThemes = _list(json, 'themes');
    final themes = <int>[];
    for (final value in rawThemes) {
      if (value is! int) {
        throw SceneFixtureException('draw.themes 必须包含整数');
      }
      themes.add(value);
    }
    final instanceIds = <int>[];
    if (json.containsKey('instanceIds')) {
      final rawInstanceIds = json['instanceIds'];
      if (rawInstanceIds is! List) {
        throw SceneFixtureException('draw.instanceIds 必须是数组');
      }
      for (final value in rawInstanceIds) {
        if (value is! int) {
          throw SceneFixtureException('draw.instanceIds 必须包含整数');
        }
        instanceIds.add(value);
      }
    }
    var instanceIdsComplete = false;
    if (json.containsKey('instanceIdsComplete')) {
      final value = json['instanceIdsComplete'];
      if (value is! bool) {
        throw SceneFixtureException('draw.instanceIdsComplete 必须是布尔值');
      }
      instanceIdsComplete = value;
    }
    final rawMusicKey = json['musicKey'];
    if (rawMusicKey != null && rawMusicKey is! String) {
      throw SceneFixtureException('draw.musicKey 必须是字符串或 null');
    }
    return SceneDrawRecord(
      asset: _string(json, 'asset'),
      attenuation: _numbers(json, 'attenuation', 3),
      attenuationDistance: _number(json, 'attenuationDistance'),
      castShadow: _boolean(json, 'castShadow'),
      clarity: _number(json, 'clarity'),
      clearcoat: _number(json, 'clearcoat'),
      clearcoatRoughness: _number(json, 'clearcoatRoughness'),
      color: _numbers(json, 'color', 3),
      count: _int(json, 'count'),
      depthWrite: _boolean(json, 'depthWrite'),
      floor: _boolean(json, 'floor'),
      id: _int(json, 'id'),
      instanced: _boolean(json, 'instanced'),
      instanceIds: List<int>.unmodifiable(instanceIds),
      instanceIdsComplete: instanceIdsComplete,
      ior: _number(json, 'ior'),
      label: _boolean(json, 'label'),
      matrices: List<List<double>>.unmodifiable(matrices),
      matrixBuffer: _int(json, 'matrixBuffer'),
      mesh: _int(json, 'mesh'),
      metalness: _number(json, 'metalness'),
      musicKey: rawMusicKey as String?,
      musicSelected: _boolean(json, 'musicSelected'),
      name: _text(json, 'name'),
      opacity: _number(json, 'opacity'),
      order: _int(json, 'order'),
      quality: _unitNumber(json, 'quality'),
      roughness: _number(json, 'roughness'),
      shadowOnly: _boolean(json, 'shadowOnly'),
      side: _int(json, 'side'),
      subdued: _int(json, 'subdued'),
      theme: _int(json, 'theme'),
      themeBuffer: _int(json, 'themeBuffer'),
      themes: List<int>.unmodifiable(themes),
      thickness: _number(json, 'thickness'),
      transmission: _number(json, 'transmission'),
      transparent: _boolean(json, 'transparent'),
    );
  }

  final String asset;
  final List<double> attenuation;
  final double attenuationDistance;
  final bool castShadow;
  final double clarity;
  final double clearcoat;
  final double clearcoatRoughness;
  final List<double> color;
  final int count;
  final bool depthWrite;
  final bool floor;
  final int id;
  final bool instanced;

  /// 导出器写入的实例稳定 id；空列表表示没有身份，不能从矩阵或顺序合成。
  final List<int> instanceIds;

  /// [instanceIds] 是否覆盖全部实例；旧资产没有该字段时为 false。
  final bool instanceIdsComplete;
  final double ior;
  final bool label;
  final List<List<double>> matrices;
  final int matrixBuffer;
  final int mesh;
  final double metalness;
  final String? musicKey;
  final bool musicSelected;
  final String name;
  final double opacity;
  final int order;

  /// Qt 归档把 actor quality 作为连续 float32 复制；不能用 int 量化。
  final double quality;
  final double roughness;
  final bool shadowOnly;
  final int side;
  final int subdued;
  final int theme;
  final int themeBuffer;
  final List<int> themes;
  final double thickness;
  final double transmission;
  final bool transparent;
}

/// scene-fixture.json 中与渲染、构图和时序有关的稳定字段。
final class SceneFrameData {
  const SceneFrameData({
    required this.projection,
    required this.view,
    required this.eye,
    required this.aoProjection,
    required this.background,
    required this.fogColor,
    required this.near,
    required this.far,
    required this.focus,
    required this.aperture,
    required this.detail,
    required this.discAngle,
    required this.fogNear,
    required this.fogFar,
    required this.time,
    required this.mode,
    required this.viewer,
    required this.viewerReady,
    required this.reference,
    required this.drawCount,
    this.draws = const <SceneDrawRecord>[],
  });

  factory SceneFrameData.fromJson(Map<String, dynamic> json) {
    final near = _number(json, 'near');
    final far = _number(json, 'far');
    if (near <= 0) {
      throw SceneFixtureException('frame.near 必须大于 0');
    }
    if (far <= near) {
      throw SceneFixtureException('frame.far 必须大于 frame.near');
    }
    final mode = _string(json, 'mode');
    final draws = _list(json, 'draws');
    final drawRecords = <SceneDrawRecord>[];
    for (final draw in draws) {
      drawRecords.add(
        SceneDrawRecord.fromJson(
          _asMap(draw, 'draw', SceneAssetPaths.fixture),
        ),
      );
    }
    return SceneFrameData(
      projection: _numbers(json, 'projection', 16),
      view: _numbers(json, 'view', 16),
      eye: _numbers(json, 'eye', 3),
      aoProjection: _numbers(json, 'aoProjection', 16),
      background: _numbers(json, 'background', 3),
      fogColor: _numbers(json, 'fogColor', 3),
      near: near,
      far: far,
      focus: _number(json, 'focus'),
      aperture: _number(json, 'aperture'),
      detail: _number(json, 'detail'),
      discAngle: _number(json, 'discAngle'),
      fogNear: _number(json, 'fogNear'),
      fogFar: _number(json, 'fogFar'),
      time: _number(json, 'time'),
      mode: mode,
      viewer: _boolean(json, 'viewer'),
      viewerReady: _boolean(json, 'viewerReady'),
      reference: _boolean(json, 'reference'),
      drawCount: draws.length,
      draws: List<SceneDrawRecord>.unmodifiable(drawRecords),
    );
  }

  final List<double> projection;
  final List<double> view;
  final List<double> eye;
  final List<double> aoProjection;
  final List<double> background;
  final List<double> fogColor;
  final double near;
  final double far;
  final double focus;
  final double aperture;
  final double detail;
  final double discAngle;
  final double fogNear;
  final double fogFar;
  final double time;
  final String mode;
  final bool viewer;
  final bool viewerReady;
  final bool reference;
  final int drawCount;

  /// 逐 draw 的静态输入；没有该字段的旧构造调用默认为空。
  final List<SceneDrawRecord> draws;
}

/// slots.json 的一条记录。
final class SceneSlot {
  const SceneSlot({
    required this.id,
    required this.title,
    required this.category,
  });

  factory SceneSlot.fromJson(Map<String, dynamic> json) {
    return SceneSlot(
      id: _string(json, 'id'),
      title: _string(json, 'title'),
      category: _string(json, 'category'),
    );
  }

  final String id;
  final String title;
  final String category;
}

/// slots.json 的列、分类和记录；不包含任何封面位图。
final class SceneSlotCatalog {
  SceneSlotCatalog._({
    required List<String> columns,
    required List<String> categories,
    required List<SceneSlot> records,
  })  : columns = List<String>.unmodifiable(columns),
        categories = List<String>.unmodifiable(categories),
        records = List<SceneSlot>.unmodifiable(records);

  factory SceneSlotCatalog.fromJson(Map<String, dynamic> json) {
    final columns = _stringList(json, 'columns');
    final categories = _stringList(json, 'categories');
    if (columns.isEmpty) {
      throw SceneFixtureException('slots.columns 不能为空');
    }
    if (columns.toSet().length != columns.length) {
      throw SceneFixtureException('slots.columns 含重复项');
    }
    if (categories.toSet().length != categories.length) {
      throw SceneFixtureException('slots.categories 含重复项');
    }
    if (!_sameSet(columns, categories)) {
      throw SceneFixtureException('slots.columns 与 categories 不一致');
    }

    final rawRecords = _list(json, 'records');
    if (rawRecords.isEmpty) {
      throw SceneFixtureException('slots.records 不能为空');
    }
    final records = <SceneSlot>[];
    final ids = <String>{};
    for (final raw in rawRecords) {
      final record = SceneSlot.fromJson(_asMap(raw, 'records[]', SceneAssetPaths.slots));
      if (!ids.add(record.id)) {
        throw SceneFixtureException('slots.records 含重复 id: ' + record.id);
      }
      if (!categories.contains(record.category)) {
        throw SceneFixtureException('slots 记录分类不在 categories 中: ' + record.category);
      }
      records.add(record);
    }
    return SceneSlotCatalog._(
      columns: columns,
      categories: categories,
      records: records,
    );
  }

  final List<String> columns;
  final List<String> categories;
  final List<SceneSlot> records;

  List<SceneSlot> forCategory(String category) {
    return List<SceneSlot>.unmodifiable(
      records.where((record) => record.category == category),
    );
  }

  SceneSlot? byId(String id) {
    for (final record in records) {
      if (record.id == id) {
        return record;
      }
    }
    return null;
  }

  Map<String, int> get countsByCategory {
    final counts = <String, int>{
      for (final category in categories) category: 0,
    };
    for (final record in records) {
      counts[record.category] = (counts[record.category] ?? 0) + 1;
    }
    return Map<String, int>.unmodifiable(counts);
  }
}

/// M0.5 的静态场景输入。
///
/// [load] 会读取并校验两个 GLB、scene-fixture.json 和 slots.json，不创建
/// 任何 GPU 资源。设备未就绪、或 pubspec 未注册资产时，调用方应把异常
/// 转为 SceneUnavailable，不能改用 2D 资源。
///
/// 旧资产 schema 必须携带非空 rays；Qt 导出 schema 只保证 frame 的原生
/// 矩阵/主题字段，rays 缺失时 [rayCount] 为 null 且 [diagnostics] 显式
/// 记录未捕获能力，不能把该导出当作完整 fixture。
final class SceneFixture {
  const SceneFixture({
    required this.assets,
    required this.assembly,
    required this.cassette,
    required this.frame,
    required this.slots,
    required this.schema,
    this.rayCount,
    this.diagnostics = const <SceneFixtureDiagnostic>[],
  });

  static const String qtExportSchemaId = 'rhine.qt-scene-fixture/1';

  final SceneAssetSource assets;
  final SceneGlbDescriptor assembly;
  final SceneGlbDescriptor cassette;
  final SceneFrameData frame;
  final SceneSlotCatalog slots;
  final SceneFixtureSchema schema;

  /// 旧资产 schema 的 ray 数；Qt 导出未包含 rays 时为 null。
  final int? rayCount;

  /// 解析成功但导出未捕获的能力；旧资产 schema 为空。
  final List<SceneFixtureDiagnostic> diagnostics;

  bool get hasRays => rayCount != null;

  SceneCamera get camera => SceneCamera.fromFrame(frame);

  static Future<SceneFixture> load(SceneAssetSource assets) async {
    final fixtureBytes = await assets.read(SceneAssetPaths.fixture);
    final slotsBytes = await assets.read(SceneAssetPaths.slots);
    final assemblyBytes = await assets.read(SceneAssetPaths.assembly);
    final cassetteBytes = await assets.read(SceneAssetPaths.cassette);
    return SceneFixture.fromBytes(
      assets: assets,
      fixtureBytes: fixtureBytes,
      slotsBytes: slotsBytes,
      assemblyBytes: assemblyBytes,
      cassetteBytes: cassetteBytes,
    );
  }

  static SceneFixture fromBytes({
    required SceneAssetSource assets,
    required Uint8List fixtureBytes,
    required Uint8List slotsBytes,
    required Uint8List assemblyBytes,
    required Uint8List cassetteBytes,
  }) {
    final fixtureJson = _decodeJson(fixtureBytes, SceneAssetPaths.fixture);
    final slotsJson = _decodeJson(slotsBytes, SceneAssetPaths.slots);
    final frameJson = _asMap(fixtureJson['frame'], 'frame', SceneAssetPaths.fixture);
    final schema = _fixtureSchema(fixtureJson);
    final diagnostics = <SceneFixtureDiagnostic>[];
    if (schema == SceneFixtureSchema.qtExport) {
      diagnostics.addAll(_exportDiagnostics(fixtureJson));
    }

    int? rayCount;
    if (fixtureJson.containsKey('rays')) {
      final rays = _list(fixtureJson, 'rays');
      if (rays.isEmpty) {
        throw SceneFixtureException('rays 不能为空', assetPath: SceneAssetPaths.fixture);
      }
      rayCount = rays.length;
    } else if (schema == SceneFixtureSchema.qtExport) {
      diagnostics.add(
        const SceneFixtureDiagnostic(
          code: SceneFixtureDiagnosticCode.raysUnavailable,
          message: 'rhine.qt-scene-fixture/1 不包含 rays；光线能力未捕获，'
              '不能视为完整 fixture',
        ),
      );
    } else {
      throw SceneFixtureException('rays 不能为空', assetPath: SceneAssetPaths.fixture);
    }

    return SceneFixture(
      assets: assets,
      assembly: SceneGlbDescriptor.parse(SceneAssetPaths.assembly, assemblyBytes),
      cassette: SceneGlbDescriptor.parse(SceneAssetPaths.cassette, cassetteBytes),
      frame: SceneFrameData.fromJson(frameJson),
      slots: SceneSlotCatalog.fromJson(slotsJson),
      schema: schema,
      rayCount: rayCount,
      diagnostics: List<SceneFixtureDiagnostic>.unmodifiable(diagnostics),
    );
  }
}

SceneFixtureSchema _fixtureSchema(Map<String, dynamic> fixtureJson) {
  if (!fixtureJson.containsKey('schema')) {
    return SceneFixtureSchema.asset;
  }
  final value = fixtureJson['schema'];
  if (value == SceneFixture.qtExportSchemaId) {
    return SceneFixtureSchema.qtExport;
  }
  if (value is String) {
    throw SceneFixtureException(
      '不支持的 scene fixture schema: ' + value,
      assetPath: SceneAssetPaths.fixture,
    );
  }
  throw SceneFixtureException(
    'scene fixture schema 必须是字符串',
    assetPath: SceneAssetPaths.fixture,
  );
}

List<SceneFixtureDiagnostic> _exportDiagnostics(
  Map<String, dynamic> fixtureJson,
) {
  final export = _asMap(
    fixtureJson['export'],
    'export',
    SceneAssetPaths.fixture,
  );
  const sections = <String, SceneFixtureDiagnosticCode>{
    'geometry': SceneFixtureDiagnosticCode.geometryNotCaptured,
    'materials': SceneFixtureDiagnosticCode.materialsNotCaptured,
    'animation': SceneFixtureDiagnosticCode.animationNotCaptured,
  };
  final diagnostics = <SceneFixtureDiagnostic>[];
  for (final entry in sections.entries) {
    final section = _asMap(
      export[entry.key],
      'export.' + entry.key,
      SceneAssetPaths.fixture,
    );
    final captured = section['captured'];
    if (captured is! bool) {
      throw SceneFixtureException(
        'export.' + entry.key + '.captured 必须是布尔值',
        assetPath: SceneAssetPaths.fixture,
      );
    }
    if (captured) {
      continue;
    }
    final reason = section['reason'];
    if (reason is! String || reason.isEmpty) {
      throw SceneFixtureException(
        'export.' + entry.key + '.reason 必须是非空字符串',
        assetPath: SceneAssetPaths.fixture,
      );
    }
    diagnostics.add(
      SceneFixtureDiagnostic(
        code: entry.value,
        message: '导出未捕获 ' + entry.key + ': ' + reason,
      ),
    );
  }
  return diagnostics;
}

Map<String, dynamic> _decodeJson(Uint8List bytes, String assetPath) {
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    return _asMap(decoded, 'root', assetPath);
  } on FormatException catch (error) {
    throw SceneFixtureException('JSON 解析失败: ' + error.message, assetPath: assetPath);
  }
}

Map<String, dynamic> _asMap(Object? value, String what, String? assetPath) {
  if (value is Map<String, dynamic>) {
    return value;
  }
  if (value is Map) {
    return value.map<String, dynamic>(
      (key, item) => MapEntry<String, dynamic>(key.toString(), item),
    );
  }
  throw SceneFixtureException('$what 必须是 JSON 对象', assetPath: assetPath);
}

List<dynamic> _list(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is List) {
    return value;
  }
  throw SceneFixtureException('字段 $key 必须是数组');
}

String _string(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is String && value.isNotEmpty) {
    return value;
  }
  throw SceneFixtureException('字段 $key 必须是非空字符串');
}

String _text(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is String) {
    return value;
  }
  throw SceneFixtureException('字段 $key 必须是字符串');
}

int _int(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is int) {
    return value;
  }
  throw SceneFixtureException('字段 $key 必须是整数');
}

double _number(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is num && value.isFinite) {
    return value.toDouble();
  }
  throw SceneFixtureException('字段 $key 必须是有限数字');
}

/// [0, 1] 内的连续数值；int 仍然兼容，但不能丢精度或接受非有限值。
double _unitNumber(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is! num) {
    throw SceneFixtureException('字段 $key 必须是数字');
  }
  if (!value.isFinite) {
    throw SceneFixtureException('字段 $key 必须是有限数字');
  }
  final result = value.toDouble();
  if (result < 0 || result > 1) {
    throw SceneFixtureException('字段 $key 必须在 [0, 1] 内');
  }
  return result;
}

bool _boolean(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value is bool) {
    return value;
  }
  throw SceneFixtureException('字段 $key 必须是布尔值');
}

List<double> _numbers(Map<String, dynamic> json, String key, int length) {
  final values = _list(json, key);
  if (values.length != length) {
    throw SceneFixtureException('字段 $key 必须包含 $length 个数字');
  }
  final result = <double>[];
  for (final value in values) {
    if (value is! num || !value.isFinite) {
      throw SceneFixtureException('字段 $key 含非有限数字');
    }
    result.add(value.toDouble());
  }
  return List<double>.unmodifiable(result);
}

List<String> _stringList(Map<String, dynamic> json, String key) {
  final values = _list(json, key);
  final result = <String>[];
  for (final value in values) {
    if (value is! String || value.isEmpty) {
      throw SceneFixtureException('字段 $key 必须是非空字符串数组');
    }
    result.add(value);
  }
  return List<String>.unmodifiable(result);
}

bool _sameSet(List<String> left, List<String> right) {
  if (left.length != right.length) {
    return false;
  }
  return left.toSet().containsAll(right);
}
