// QT-ASSETS-104：Qt Android 3D 资产 → Flutter 资产声明与可审清单。
//
// 状态：**已编写、未执行**。本 atom 的禁令不允许 flutter test / dart analyze /
// 任何构建、设备或运行时操作，因此本文件只固化断言，不得被报告为"通过"。
// 获准执行时的命令：
//   flutter test test/basic/qt_asset_manifest_test.dart
//
// Qt 原文（唯一横屏标准，逐行对照；行号取基线 a959ded3 的 Qt 树）：
//   * Qt/Android.cmake:13-15  RHINE_ANDROID_RESOURCES 默认
//     output/android-resources；:126-131 缺 slots.json 直接 FATAL_ERROR；
//     :132-136 GLOB_RECURSE 收整个目录；:141-149 qt_add_resources 编进 .so，
//     PREFIX 为 /rhine-assets，没有逐文件白名单。
//   * Qt/src/AndroidAssets.cpp  首次启动把 qrc 解包到 dataDirectory()/resources，
//     stamp 记录 RHINE_VERSION|RHINE_COMMIT_SHA|entries|totalBytes；:95 只以
//     slots.json 是否存在判定旧解包可复用。
//   * Qt/src/RhiScene.cpp:701-711  以 ("cassette","archive-cassette")、
//     ("assembly","archive-assembly") 读 archive-*.bin / -indices.bin /
//     archive-*.json 的 meshes 部件表。
//   * Qt/src/RhiScene.cpp:2695-2730  逐 draw 解析：count<=0 跳过；mesh -2..-7 走
//     程序化顶点；mesh>=0 且 asset 在模型表内且 mesh<parts.size() 走部件表；
//     label 走标签面；其余非 floor 的 draw 直接 continue（静默丢弃）。
//   * Qt/src/Engine.cpp:1486-1509  自检：draws 非空、stats.archiveCount>0、
//     frame.view/projection 与 fixture 等价、rays[] 的 pick 命中 lane/row 一致。
//   * Qt/src/NativeScene.cpp:31-46  用 slots.json 的 columns 与
//     records[].category 建 5 条 lane；m_columns[0] 为空即报
//     "Missing native scene assets"。
//   * docs/ANDROID.md:272-277  Assets/android-3d/ = 2 glb + slots.json +
//     scene-fixture.json；baked *.bin 与 archive-*.json 属 Qt 侧预处理产物。
//   * docs/ANDROID.md:613  fixture 结构 {"frame":{...},"rays":[...]}，draws 在
//     frame.draws，各 17 条，[16] 是唯一 label:true 的 mesh=-1 静态陈列唱片。
//
// 本文件证明什么（Flutter 侧可复核的清单）：
//   1. pubspec.yaml 逐文件声明真实 GLB（Assets/models/*.glb，即 licenses/
//      source-manifest.json 登记的 public/assets 原件），不再声明整目录；
//      Assets/android-3d/ 完全不进包：它是 Qt Android 导出/烘焙的源副本，4 个
//      文件与 Assets/models、Resources 逐字节相同，重复打包等于让 6.9 MB 模型
//      进包两次，并给 Qt 预处理产物（*.bin、archive-*.json）留一条静默入包通路。
//   2. 两个 GLB 的容器结构、节点/网格/材质数量、字节哈希与授权清单一致，
//      且与 Qt 副本逐字节相同。
//   3. 只用 GLB 自身按 scripts/export-assets.py:75-126 的规则重建部件表，
//      验证 scene-fixture.json 每条 mesh>=0 的 draw 都落在同名部件上
//      （对应 RhiScene.cpp:2718-2725）。
//   4. slots.json 满足 NativeScene 的 lane 取数前提（5 个 category 各有记录）。
//   5. Assets/android-3d/ 内没有 *.bin、archive-*.json 等 Qt 预处理产物，
//      目录内容恰好是被审计的 4 个文件。
//
// 依赖说明：pubspec.lock 内没有 crypto（dev_dependencies 只有 flutter_test），
// 因此本文件自带一份 SHA-256（纯整数位运算），并用两条 NIST 向量自检；
// 不新增依赖、不改 pubspec 的 dependencies / dev_dependencies 段。
//
// 只读：不生成路径/快照/像素/安装结论，不访问设备、网络、ADB 或构建系统。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

// ---------------------------------------------------------------------------
// 路径与期望值
// ---------------------------------------------------------------------------

const String _pubspecPath = 'pubspec.yaml';
const String _licenseManifestPath = 'licenses/source-manifest.json';

const String _androidMirrorDir = 'Assets/android-3d';
const String _modelsDir = 'Assets/models';
const String _resourcesDir = 'Resources';

const String _cassetteGlbPath = 'Assets/models/archive-cassette.glb';
const String _assemblyGlbPath = 'Assets/models/archive-assembly.glb';
const String _cassetteMirrorPath = 'Assets/android-3d/archive-cassette.glb';
const String _assemblyMirrorPath = 'Assets/android-3d/archive-assembly.glb';
const String _fixturePath = 'Assets/android-3d/scene-fixture.json';
const String _fixtureCanonicalPath = 'Resources/scene-fixture.json';
const String _slotsPath = 'Assets/android-3d/slots.json';
const String _slotsCanonicalPath = 'Resources/slots.json';

const String _cassetteSha256 =
    'dda42b9b3b471d11c69820a64084d254a64b27761287ab0e35dd8387ec0a0bed';
const String _assemblySha256 =
    'd411170676f55a327c286e67e462f98b446667811c725318bab85657eaee06ec';
const String _fixtureSha256 =
    '4d19799abc98a59e9be9d0e6e198a280f50e6a70970ec7ccc93e666b788c5699';
const String _slotsSha256 =
    'e373f54b42579c5015cef8ad98d019c9290b35af8f8d9e133ff32669d3b9a331';

const int _cassetteSize = 3565116;
const int _assemblySize = 3343744;
const int _fixtureSize = 29193;
const int _slotsSize = 5379;
const int _bootLetteringSize = 39328;

// boot-lettering-art.json 目前没有 lib/ 消费者（唯一 rootBundle 读取点
// lib/ui/pages/boot_track_source.dart:286 是注入式路径），仍冻结哈希：它和
// scene-fixture/slots 一样是 Resources/ 目录声明的一部分，静默替换同样会入包。
const String _bootLetteringSha256 =
    '8566f894c5f5578ad635a9a6eca4bb6cb60a42d6079a8b6c454c17ebe08a1726';

const String _glbGenerator = 'Khronos glTF Blender I/O v4.5.51';

// flutter.assets 的全部条目（pubspec.yaml:74 起，条目在 77-78、80-84、87）。
// 等值断言而非「包含/排除」：
// 目录声明会把整目录内容（含未来误放的 Qt 预处理产物）静默打包，因此任何新增、
// 删除或整目录化都必须先改这里。
const List<String> _expectedDeclaredAssets = <String>[
  'Assets/models/archive-cassette.glb',
  'Assets/models/archive-assembly.glb',
  'Assets/animation/',
  'Assets/fonts/',
  'Assets/icons/',
  'Assets/previews/',
  'Assets/quality/',
  'Resources/',
];

// scripts/export-assets.py:84-95 明确剔除的隐藏材质（磨砂外壳之后不可辨）。
// 部件表与 Qt 运行时一致，必须用同一套剔除规则重建，否则 mesh 下标会整体错位。
const Set<String> _hiddenMaterials = <String>{
  'Carbon_Ink',
  'Optical_Film_Edge',
  'Internal_Ceramic',
  'Subsurface_Optics',
  'Optical_Edges',
  'Amber_Optical_Inlay',
};

const List<String> _cassettePartNames = <String>[
  'Frosted_Polymer',
  'Ivory_Edges',
  'Optical_Diffuser',
  'Printed_Label',
  'Optical_Film',
  'Index_Inlay',
  'Case_Engraving',
  'Case_Engraving_Highlight',
  'Titanium_Fasteners',
  'Moulded_Lettering',
  'Champagne_Index',
];

const List<String> _assemblyPartNames = <String>[
  'Frosted_Polymer',
  'Ivory_Edges',
  'Optical_Diffuser',
  'Printed_Label',
  'Optical_Film',
  'Index_Inlay',
  'Case_Engraving',
  'Case_Engraving_Highlight',
  'Case_Engraving_Highlight',
  'Titanium_Fasteners',
  'Moulded_Lettering',
  'Champagne_Index',
  'Champagne_Index',
];

const List<String> _assemblyPartGroups = <String>[
  'cover',
  'carrier',
  'substrate',
  'cover',
  'optical-lenses',
  'cover',
  'cover',
  'cover',
  'fasteners',
  'fasteners',
  'cover',
  'substrate',
  'cover',
];

const List<String> _slotColumns = <String>[
  '搜索结果',
  '喜欢的歌曲',
  '我的歌单',
  '收藏歌单',
  '收藏专辑',
];

const List<int> _expectedDrawIds = <int>[
  1, 10, 11, 12, 3, -513, -514, -515, -517, -518,
  -519, -520, -521, -522, -524, -525, -526,
];

const List<int> _expectedDrawMeshes = <int>[
  -1, 0, 1, 2, 2, 0, 1, 2, 4, 5, 6, 7, 8, 9, -6, -7, -1,
];

const List<String> _expectedDrawNames = <String>[
  '', 'Frosted_Polymer', 'Ivory_Edges', 'Optical_Diffuser', 'Optical_Diffuser',
  'Frosted_Polymer', 'Ivory_Edges', 'Optical_Diffuser', 'Optical_Film',
  'Index_Inlay', 'Case_Engraving', 'Case_Engraving_Highlight',
  'Titanium_Fasteners', 'Moulded_Lettering', 'Case_Lettering_Front',
  'Case_Lettering_Spine', '',
];

// RhiScene.cpp:2703-2717 的程序化 mesh 代号；-1 单独走 floor / label 两支。
const Set<int> _proceduralMeshes = <int>{-2, -3, -4, -5, -6, -7};

// ---------------------------------------------------------------------------
// 断言辅助
// ---------------------------------------------------------------------------

Map<String, dynamic> _object(Map<String, dynamic> parent, String key) {
  final Object? value = parent[key];
  expect(value, isA<Map>(), reason: '$key 必须是 JSON 对象');
  return (value! as Map).cast<String, dynamic>();
}

List<dynamic> _array(Map<String, dynamic> parent, String key) {
  final Object? value = parent[key];
  expect(value, isA<List>(), reason: '$key 必须是 JSON 数组');
  return value! as List<dynamic>;
}

Map<String, dynamic> _objectAt(List<dynamic> list, int index, String label) {
  expect(index, lessThan(list.length), reason: '$label 越界');
  final Object? value = list[index];
  expect(value, isA<Map>(), reason: '$label[$index] 必须是 JSON 对象');
  return (value! as Map).cast<String, dynamic>();
}

String _text(Map<String, dynamic> parent, String key, {String label = ''}) {
  final String where = label.isEmpty ? key : label + '.' + key;
  final Object? value = parent[key];
  expect(value, isA<String>(), reason: '$where 必须是字符串');
  final String text = value! as String;
  expect(text.trim(), isNotEmpty, reason: '$where 不得为空');
  return text;
}

int _int(Map<String, dynamic> parent, String key, {String label = ''}) {
  final String where = label.isEmpty ? key : label + '.' + key;
  final Object? value = parent[key];
  expect(value, isA<int>(), reason: '$where 必须是整数');
  return value! as int;
}

bool _bool(Map<String, dynamic> parent, String key, {String label = ''}) {
  final String where = label.isEmpty ? key : label + '.' + key;
  final Object? value = parent[key];
  expect(value, isA<bool>(), reason: '$where 必须是布尔');
  return value! as bool;
}

double _number(Map<String, dynamic> parent, String key, {String label = ''}) {
  final String where = label.isEmpty ? key : label + '.' + key;
  final Object? value = parent[key];
  expect(value, isA<num>(), reason: '$where 必须是数字');
  return (value! as num).toDouble();
}

Map<String, dynamic> _loadJson(String path) {
  final File file = File(path);
  expect(file.existsSync(), isTrue, reason: '文件缺失：$path');
  final Object? decoded = jsonDecode(file.readAsStringSync());
  expect(decoded, isA<Map>(), reason: '$path 顶层必须是 JSON 对象');
  return (decoded! as Map).cast<String, dynamic>();
}

String _baseName(String path) {
  final int cut = path.lastIndexOf(Platform.pathSeparator);
  return cut >= 0 ? path.substring(cut + 1) : path;
}

List<String> _listing(String directory) {
  final Directory dir = Directory(directory);
  expect(dir.existsSync(), isTrue, reason: '目录缺失：$directory');
  return dir
      .listSync()
      .map((FileSystemEntity entity) => _baseName(entity.path))
      .where((String name) => name.isNotEmpty)
      .toList()
    ..sort();
}

void _expectSameBytes(String left, String right) {
  final Uint8List a = File(left).readAsBytesSync();
  final Uint8List b = File(right).readAsBytesSync();
  expect(a.length, b.length, reason: '$left 与 $right 长度不同');
  int firstDifference = -1;
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      firstDifference = i;
      break;
    }
  }
  expect(firstDifference, -1,
      reason: '$left 与 $right 从第 $firstDifference 字节起不同');
}

// ---------------------------------------------------------------------------
// 自带 SHA-256（pubspec.lock 无 crypto，不得新增依赖）。
// 只用于比对冻结摘要；两条 NIST 向量在下方自检，避免实现本身默默错位。
// ---------------------------------------------------------------------------

const List<int> _sha256K = <int>[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
  0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
  0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
  0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
  0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
  0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
  0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
  0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
  0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

int _rotateRight(int value, int bits) =>
    ((value >> bits) | (value << (32 - bits))) & 0xffffffff;

String _sha256Hex(List<int> message) {
  final int bitLength = message.length * 8;
  final List<int> data = List<int>.of(message);
  data.add(0x80);
  while (data.length % 64 != 56) {
    data.add(0);
  }
  for (int shift = 56; shift >= 0; shift -= 8) {
    data.add((bitLength >> shift) & 0xff);
  }

  int h0 = 0x6a09e667, h1 = 0xbb67ae85, h2 = 0x3c6ef372, h3 = 0xa54ff53a;
  int h4 = 0x510e527f, h5 = 0x9b05688c, h6 = 0x1f83d9ab, h7 = 0x5be0cd19;
  final List<int> w = List<int>.filled(64, 0);

  for (int offset = 0; offset < data.length; offset += 64) {
    for (int i = 0; i < 16; i++) {
      final int base = offset + i * 4;
      w[i] = (data[base] << 24) |
          (data[base + 1] << 16) |
          (data[base + 2] << 8) |
          data[base + 3];
    }
    for (int i = 16; i < 64; i++) {
      final int s0 = _rotateRight(w[i - 15], 7) ^
          _rotateRight(w[i - 15], 18) ^
          (w[i - 15] >> 3);
      final int s1 = _rotateRight(w[i - 2], 17) ^
          _rotateRight(w[i - 2], 19) ^
          (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }

    int a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
    for (int i = 0; i < 64; i++) {
      final int s1 = _rotateRight(e, 6) ^
          _rotateRight(e, 11) ^
          _rotateRight(e, 25);
      final int ch = (e & f) ^ ((~e) & g);
      final int temp1 = (h + s1 + ch + _sha256K[i] + w[i]) & 0xffffffff;
      final int s0 = _rotateRight(a, 2) ^
          _rotateRight(a, 13) ^
          _rotateRight(a, 22);
      final int maj = (a & b) ^ (a & c) ^ (b & c);
      final int temp2 = (s0 + maj) & 0xffffffff;
      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }
    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
    h5 = (h5 + f) & 0xffffffff;
    h6 = (h6 + g) & 0xffffffff;
    h7 = (h7 + h) & 0xffffffff;
  }

  final List<int> digest = <int>[h0, h1, h2, h3, h4, h5, h6, h7];
  return digest
      .map((int word) => word.toRadixString(16).padLeft(8, '0'))
      .join();
}

final Map<String, String> _digestCache = <String, String>{};

String _fileSha256(String path) => _digestCache.putIfAbsent(
      path,
      () => _sha256Hex(File(path).readAsBytesSync()),
    );

// ---------------------------------------------------------------------------
// GLB 容器
// ---------------------------------------------------------------------------

class _Glb {
  _Glb({
    required this.bytes,
    required this.json,
    required this.jsonLength,
    required this.binLength,
  });

  final Uint8List bytes;
  final Map<String, dynamic> json;
  final int jsonLength;
  final int binLength;
}

int _u32(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

String _ascii(Uint8List bytes, int offset, int length) =>
    String.fromCharCodes(bytes.sublist(offset, offset + length));

_Glb _readGlb(String path) {
  final File file = File(path);
  expect(file.existsSync(), isTrue, reason: 'GLB 缺失：$path');
  final Uint8List bytes = file.readAsBytesSync();
  expect(bytes.length, greaterThan(20), reason: '$path 小于 GLB 头长度');
  expect(_ascii(bytes, 0, 4), 'glTF',
      reason: '$path 的 magic 必须是 glTF（glTF 2.0 二进制容器）');
  expect(_u32(bytes, 4), 2, reason: '$path 的 glTF 版本必须是 2');
  expect(_u32(bytes, 8), bytes.length,
      reason: '$path 头里的总长度必须等于文件长度');
  final int jsonLength = _u32(bytes, 12);
  expect(_ascii(bytes, 16, 4), 'JSON',
      reason: '$path 的第一个 chunk 必须是 JSON');
  final int jsonStart = 20;
  final int binHeader = jsonStart + jsonLength;
  expect(binHeader + 8, lessThanOrEqualTo(bytes.length),
      reason: '$path 的 JSON chunk 越界');
  final int binLength = _u32(bytes, binHeader);
  expect(_ascii(bytes, binHeader + 4, 4), 'BIN\u0000',
      reason: '$path 的第二个 chunk 必须是 BIN 零字节结尾');
  expect(binHeader + 8 + binLength, bytes.length,
      reason: '$path 的 BIN chunk 必须正好铺满文件');
  final Object? decoded =
      jsonDecode(utf8.decode(bytes.sublist(jsonStart, jsonStart + jsonLength)));
  expect(decoded, isA<Map>(), reason: '$path 的 JSON chunk 必须是对象');
  return _Glb(
    bytes: bytes,
    json: (decoded! as Map).cast<String, dynamic>(),
    jsonLength: jsonLength,
    binLength: binLength,
  );
}

// scripts/export-assets.py:75-126：按节点顺序遍历带 mesh 的节点，逐 primitive
// 取材质基础名（去掉 .025 之类后缀），跳过隐藏材质，得到一个部件一项。
List<String> _exportPartNames(Map<String, dynamic> gltf) {
  final List<dynamic> nodes = _array(gltf, 'nodes');
  final List<dynamic> meshes = _array(gltf, 'meshes');
  final List<dynamic> materials = _array(gltf, 'materials');
  final List<String> names = <String>[];
  for (final dynamic nodeValue in nodes) {
    final Map<String, dynamic> node =
        (nodeValue! as Map).cast<String, dynamic>();
    if (!node.containsKey('mesh')) {
      continue;
    }
    final Map<String, dynamic> mesh =
        _objectAt(meshes, node['mesh']! as int, 'meshes');
    for (final dynamic primitiveValue in _array(mesh, 'primitives')) {
      final Map<String, dynamic> primitive =
          (primitiveValue! as Map).cast<String, dynamic>();
      final Map<String, dynamic> material =
          _objectAt(materials, primitive['material']! as int, 'materials');
      final String base = _text(material, 'name').split('.').first;
      if (_hiddenMaterials.contains(base)) {
        continue;
      }
      names.add(base);
    }
  }
  return names;
}

List<String> _exportPartGroups(Map<String, dynamic> gltf) {
  final List<dynamic> nodes = _array(gltf, 'nodes');
  final List<dynamic> meshes = _array(gltf, 'meshes');
  final List<dynamic> materials = _array(gltf, 'materials');
  final List<String> groups = <String>[];
  for (final dynamic nodeValue in nodes) {
    final Map<String, dynamic> node =
        (nodeValue! as Map).cast<String, dynamic>();
    if (!node.containsKey('mesh')) {
      continue;
    }
    final Map<String, dynamic> mesh =
        _objectAt(meshes, node['mesh']! as int, 'meshes');
    for (final dynamic primitiveValue in _array(mesh, 'primitives')) {
      final Map<String, dynamic> primitive =
          (primitiveValue! as Map).cast<String, dynamic>();
      final Map<String, dynamic> material =
          _objectAt(materials, primitive['material']! as int, 'materials');
      final String base = _text(material, 'name').split('.').first;
      if (_hiddenMaterials.contains(base)) {
        continue;
      }
      final Object? extras = node['extras'];
      if (extras is Map && extras['assemblyPart'] is String) {
        groups.add(extras['assemblyPart']! as String);
      } else {
        groups.add('shell');
      }
    }
  }
  return groups;
}

// export-assets.py:124 的 assemblyPart 默认值是 shell。隐藏材质剔除前，GLB 的
// node extras 一共声明六个装配分组；optical-core 只挂在被剔除的 3 个内部结构上，
// 所以可见部件表里只剩五个分组，两件事要分开断言。
List<String> _rawAssemblyGroups(Map<String, dynamic> gltf) {
  final List<String> groups = <String>[];
  final List<dynamic> nodes = _array(gltf, 'nodes');
  for (int index = 0; index < nodes.length; index++) {
    final Map<String, dynamic> node = _objectAt(nodes, index, 'nodes');
    final Object? extras = node['extras'];
    if (extras is Map) {
      final Object? part = extras['assemblyPart'];
      if (part is String) {
        groups.add(part);
      }
    }
  }
  return groups;
}

// ---------------------------------------------------------------------------
// pubspec.yaml 资产段解析
// ---------------------------------------------------------------------------

String _assetValue(String raw) {
  String value = raw;
  final int comment = value.indexOf(' #');
  if (comment >= 0) {
    value = value.substring(0, comment).trim();
  }
  if (value.length >= 2) {
    final String first = value.substring(0, 1);
    if ((first == '"' || first == "'") && value.endsWith(first)) {
      value = value.substring(1, value.length - 1);
    }
  }
  return value;
}

List<String> _declaredAssets(String pubspec) {
  final List<String> lines = const LineSplitter().convert(pubspec);
  int start = -1;
  for (int i = 0; i < lines.length; i++) {
    if (lines[i].trimRight() == '  assets:') {
      start = i + 1;
      break;
    }
  }
  expect(start, greaterThan(0), reason: 'pubspec.yaml 缺少顶层 flutter.assets: 段');
  final List<String> entries = <String>[];
  for (int i = start; i < lines.length; i++) {
    final String line = lines[i].trimRight();
    if (line.trim().isEmpty) {
      continue;
    }
    final String trimmed = line.trimLeft();
    if (trimmed.startsWith('#')) {
      continue;
    }
    final int indent = line.length - trimmed.length;
    if (indent <= 2) {
      break;
    }
    if (trimmed.startsWith('- ')) {
      entries.add(_assetValue(trimmed.substring(2).trim()));
    }
  }
  expect(entries, isNotEmpty, reason: 'flutter.assets 解析为空');
  return entries;
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

void main() {
  late String pubspec;
  late List<String> declaredAssets;
  late _Glb cassette;
  late _Glb assembly;

  setUpAll(() {
    pubspec = File(_pubspecPath).readAsStringSync();
    declaredAssets = _declaredAssets(pubspec);
    cassette = _readGlb(_cassetteGlbPath);
    assembly = _readGlb(_assemblyGlbPath);
  });

  group('SHA-256 自检（NIST 向量）', () {
    test('空串与 abc 的摘要固定，helper 本身不得悄悄错位', () {
      expect(_sha256Hex(<int>[]),
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
      expect(_sha256Hex(utf8.encode('abc')),
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    });
  });

  group('pubspec.yaml：逐文件声明真实 3D 资产（Qt/Android.cmake 追溯）', () {
    test('声明两个真实 GLB，且不声明 Assets/android-3d/ 整目录', () {
      expect(declaredAssets, contains(_cassetteGlbPath),
          reason: 'flutter.assets 必须逐文件声明 cassette 模型');
      expect(declaredAssets, contains(_assemblyGlbPath),
          reason: 'flutter.assets 必须逐文件声明 assembly 模型');
      final List<String> mirrorEntries = declaredAssets
          .where((String entry) =>
              entry == _androidMirrorDir + '/' ||
              entry.startsWith(_androidMirrorDir + '/'))
          .toList();
      expect(mirrorEntries, isEmpty,
          reason: 'Assets/android-3d/ 是 Qt Android 导出/烘焙的源副本'
              '（docs/ANDROID.md:272-277），不进 Flutter 包；实际声明：' +
              mirrorEntries.toString());
      expect(declaredAssets, isNot(contains(_modelsDir + '/')),
          reason: 'Assets/models/ 不得整目录声明：那会让目录里新增的未审二进制静默入包');
    });

    test('声明集合自洽：无重复、无 Qt 预处理产物、磁盘上真实存在', () {
      expect(declaredAssets, _expectedDeclaredAssets,
          reason: 'flutter.assets 必须与审计过的 8 条等值；'
              '新增目录或文件都要先过清单测试（实际：' +
              declaredAssets.toString() +
              '）');
      expect(declaredAssets.toSet().length, declaredAssets.length,
          reason: 'flutter.assets 有重复条目：' + declaredAssets.toString());
      final List<String> binaries = declaredAssets
          .where((String entry) => entry.endsWith('.bin'))
          .toList();
      expect(binaries, isEmpty,
          reason: 'Qt 预处理产物不得进入 Flutter 资产：' + binaries.toString());
      final List<String> geometry = declaredAssets
          .where((String entry) => entry.startsWith(_androidMirrorDir + '/'))
          .toList();
      expect(geometry, isEmpty,
          reason: 'Assets/android-3d/ 下不得有声明：' + geometry.toString());
      for (final String entry in declaredAssets) {
        if (entry.endsWith('/')) {
          expect(Directory(entry.substring(0, entry.length - 1)).existsSync(),
              isTrue,
              reason: '声明的目录不存在：' + entry);
        } else {
          expect(File(entry).existsSync(), isTrue,
              reason: '声明的文件不存在：' + entry);
        }
      }
      expect(declaredAssets, contains(_resourcesDir + '/'),
          reason: 'scene-fixture.json 与 slots.json 由 Resources/ 目录声明进入包'
              '（export-assets.py:142-145 的默认配置源）');
    });

    test('依赖段未被本 atom 改动（仍只有 flutter / cupertino_icons）', () {
      expect(pubspec, contains('dependencies:\n  flutter:\n    sdk: flutter'));
      expect(pubspec, contains('cupertino_icons: ^1.0.8'));
      expect(pubspec,
          contains('dev_dependencies:\n  flutter_test:\n    sdk: flutter'));
      expect(pubspec.contains(' crypto:'), isFalse,
          reason: '本文件的 SHA-256 自检说明仓库没有 crypto 依赖，'
              '不得借清单测试新增');
    });
  });

  group('真实 GLB：容器、结构与授权清单一致', () {
    test('cassette GLB 头部、块长、节点/网格数量与冻结值一致', () {
      expect(File(_cassetteGlbPath).lengthSync(), _cassetteSize,
          reason: 'cassette GLB 体积与审计值不符');
      expect(_fileSha256(_cassetteGlbPath), _cassetteSha256,
          reason: 'cassette GLB 字节被替换');
      expect(cassette.jsonLength, 18252);
      expect(cassette.binLength, 3546836);
      final Map<String, dynamic> asset = _object(cassette.json, 'asset');
      expect(_text(asset, 'version'), '2.0');
      expect(_text(asset, 'generator'), _glbGenerator,
          reason: '导出来源必须仍是 Blender glTF I/O，不接受手改二进制');
      expect(_array(cassette.json, 'scenes').length, 1);
      expect(_array(cassette.json, 'nodes').length, 17);
      expect(_array(cassette.json, 'meshes').length, 17);
      expect(_array(cassette.json, 'materials').length, 17);
      final List<dynamic> buffers = _array(cassette.json, 'buffers');
      expect(buffers.length, 1);
      expect(_int(_objectAt(buffers, 0, 'buffers'), 'byteLength'),
          cassette.binLength);
    });

    test('assembly GLB 头部、块长、节点/网格数量与冻结值一致', () {
      expect(File(_assemblyGlbPath).lengthSync(), _assemblySize,
          reason: 'assembly GLB 体积与审计值不符');
      expect(_fileSha256(_assemblyGlbPath), _assemblySha256,
          reason: 'assembly GLB 字节被替换');
      expect(assembly.jsonLength, 22768);
      expect(assembly.binLength, 3320948);
      final Map<String, dynamic> asset = _object(assembly.json, 'asset');
      expect(_text(asset, 'version'), '2.0');
      expect(_text(asset, 'generator'), _glbGenerator);
      expect(_array(assembly.json, 'scenes').length, 1);
      expect(_array(assembly.json, 'nodes').length, 22);
      expect(_array(assembly.json, 'meshes').length, 22);
      expect(_array(assembly.json, 'materials').length, 16);
      final List<dynamic> buffers = _array(assembly.json, 'buffers');
      expect(buffers.length, 1);
      expect(_int(_objectAt(buffers, 0, 'buffers'), 'byteLength'),
          assembly.binLength);
    });

    test('每个网格单 primitive、必备属性齐全、节点不带变换（导出会拒绝）', () {
      for (final _Glb glb in <_Glb>[cassette, assembly]) {
        final List<dynamic> accessors = _array(glb.json, 'accessors');
        final List<dynamic> meshes = _array(glb.json, 'meshes');
        for (int index = 0; index < meshes.length; index++) {
          final Map<String, dynamic> mesh =
              _objectAt(meshes, index, 'meshes');
          final List<dynamic> primitives = _array(mesh, 'primitives');
          expect(primitives.length, 1,
              reason: '网格 $index 的 primitive 数不是 1，部件表会错位');
          final Map<String, dynamic> primitive =
              _objectAt(primitives, 0, 'meshes[$index].primitives');
          final Map<String, dynamic> attributes =
              _object(primitive, 'attributes');
          for (final String name in <String>['POSITION', 'NORMAL']) {
            expect(attributes.containsKey(name), isTrue,
                reason: '网格 $index 缺 $name 属性');
            expect(attributes[name], isA<int>(),
                reason: '网格 $index 的 $name 必须指向 accessor');
            expect(attributes[name]! as int, lessThan(accessors.length));
          }
          // export-assets.py:98-102：TEXCOORD_0 可以缺失，缺时按 (0,0) 展开，
          // 现有两个 GLB 都有 3 个网格没有 UV；这里只校验它存在时的指向合法。
          if (attributes.containsKey('TEXCOORD_0')) {
            expect(attributes['TEXCOORD_0'], isA<int>(),
                reason: '网格 $index 的 TEXCOORD_0 必须指向 accessor');
            expect(attributes['TEXCOORD_0']! as int, lessThan(accessors.length));
          }
          expect(primitive.containsKey('indices'), isTrue,
              reason: '网格 $index 缺索引 accessor');
          final int indexAccessor = _int(primitive, 'indices');
          expect(indexAccessor, lessThan(accessors.length),
              reason: '网格 $index 的索引 accessor 越界');
          final Map<String, dynamic> accessor =
              _objectAt(accessors, indexAccessor, 'accessors');
          expect(_int(accessor, 'count') % 3, 0,
              reason: '网格 $index 的索引数不是 3 的倍数');
        }
        final List<dynamic> nodes = _array(glb.json, 'nodes');
        for (int index = 0; index < nodes.length; index++) {
          final Map<String, dynamic> node = _objectAt(nodes, index, 'nodes');
          for (final String transform in <String>[
            'matrix',
            'rotation',
            'translation',
            'scale',
          ]) {
            expect(node.containsKey(transform), isFalse,
                reason: '节点 ' +
                    (node['name']?.toString() ?? '') +
                    ' 带 ' +
                    transform +
                    '；scripts/export-assets.py:78-80 会直接拒绝，'
                        'Qt 部件表也不烘焙变换');
          }
          expect(node.containsKey('mesh'), isTrue,
              reason: '节点 ' + (node['name']?.toString() ?? '') + ' 没有 mesh，'
                  '导出会跳过它');
        }
      }
    });

    test('按 export-assets.py 规则重建的部件表与 Qt 形态一致', () {
      final List<String> cassetteParts = _exportPartNames(cassette.json);
      expect(cassetteParts.length, 11,
          reason: 'cassette 可见部件数必须是 11（17 节点减去 6 个隐藏材质）');
      expect(cassetteParts, _cassettePartNames);
      final List<String> cassetteGroups = _exportPartGroups(cassette.json);
      expect(cassetteGroups.toSet(), <String>{'shell'},
          reason: 'cassette 没有 assemblyPart extras，导出记 shell');

      final List<String> assemblyParts = _exportPartNames(assembly.json);
      expect(assemblyParts.length, 13,
          reason: 'assembly 可见部件数必须是 13（22 个节点里 9 个 primitive 因'
              '5 种隐藏材质被剔除，Case_Engraving_Highlight 与'
              ' Champagne_Index 各出现两次）');
      expect(assemblyParts, _assemblyPartNames);
      expect(_exportPartGroups(assembly.json), _assemblyPartGroups,
          reason: 'assemblyPart 分组是 Qt 装配体分件的依据');
      expect(_assemblyPartGroups.toSet(), <String>{
        'cover',
        'carrier',
        'substrate',
        'optical-lenses',
        'fasteners',
      }, reason: '剔除隐藏材质后只剩五个分组：optical-core 的 3 个节点材质'
          '是 Subsurface_Optics / Amber_Optical_Inlay / Optical_Film_Edge，'
          '全部在 export-assets.py:84-95 的剔除集内');
      final List<String> rawGroups = _rawAssemblyGroups(assembly.json);
      expect(rawGroups.length, 22,
          reason: '22 个节点每个都带 assemblyPart extras');
      expect(rawGroups.toSet(), <String>{
        'cover',
        'carrier',
        'substrate',
        'optical-lenses',
        'optical-core',
        'fasteners',
      }, reason: 'GLB node extras 本身声明六个装配分组（含只存在于被剔除'
          '内部结构上的 optical-core）');
    });

    test('字节与 Qt 副本一致，哈希与 licenses/source-manifest.json 一致', () {
      _expectSameBytes(_cassetteGlbPath, _cassetteMirrorPath);
      _expectSameBytes(_assemblyGlbPath, _assemblyMirrorPath);

      final Map<String, dynamic> manifest = _loadJson(_licenseManifestPath);
      expect(_text(manifest, 'sourceProject'),
          'https://github.com/LBEILC/RhineLabUI',
          reason: '模型来源项目必须仍是许可证清单登记的项目');
      expect(_text(manifest, 'sourceCommit'),
          'a336573bebdb0d8d7c93b4262a6951bd174b902b');
      final Map<String, Map<String, dynamic>> byTarget =
          <String, Map<String, dynamic>>{};
      for (final dynamic recordValue in _array(manifest, 'files')) {
        final Map<String, dynamic> record =
            (recordValue! as Map).cast<String, dynamic>();
        byTarget[_text(record, 'target')] = record;
      }
      final Map<String, String> expectedHashes = <String, String>{
        _cassetteGlbPath: _cassetteSha256,
        _assemblyGlbPath: _assemblySha256,
      };
      for (final String target in expectedHashes.keys) {
        final Map<String, dynamic>? found = byTarget[target];
        expect(found, isNotNull,
            reason: 'licenses/source-manifest.json 没有登记 ' + target);
        final Map<String, dynamic> record = found!;
        expect(_text(record, 'sourceSHA256', label: target),
            expectedHashes[target],
            reason: target + ' 的登记哈希与实际字节不一致');
        expect(_text(record, 'source', label: target),
            startsWith('public/assets/'),
            reason: '登记来源必须指向 RhineLabUI 的 public/assets');
      }
    });
  });

  group('Qt 预处理产物不得进入 Flutter 资产', () {
    test('Assets/android-3d/ 恰好 4 个已审文件，没有 *.bin / archive-*.json', () {
      expect(_listing(_androidMirrorDir), <String>[
        'archive-assembly.glb',
        'archive-cassette.glb',
        'scene-fixture.json',
        'slots.json',
      ], reason: 'Assets/android-3d/ 内容与 docs/ANDROID.md:272 不一致');
      for (final String forbidden in <String>[
        'archive-cassette.bin',
        'archive-cassette-indices.bin',
        'archive-cassette.json',
        'archive-assembly.bin',
        'archive-assembly-indices.bin',
        'archive-assembly.json',
        'archive-baked-surface.bin',
        'archive-baked-light.bin',
        'archive-baked-normal.bin',
        'archive-cassette-geometry.json',
        'archive-assembly-geometry.json',
      ]) {
        expect(File(_androidMirrorDir + '/' + forbidden).existsSync(), isFalse,
            reason: '$forbidden 是 Qt 预处理产物（scripts/package-resources.cjs '
                '白名单 / scripts/audit-qt.py:67-80），不得出现在仓库资产目录');
      }
    });

    test('Assets/models/ 恰好两个已审 GLB', () {
      expect(_listing(_modelsDir),
          <String>['archive-assembly.glb', 'archive-cassette.glb'],
          reason: 'Assets/models/ 是 licenses/source-manifest.json 的登记目标，'
              '新增文件必须先登记并更新清单测试');
    });

    test('Resources/ 恰好三个已审配置文件，没有 Qt 预处理产物', () {
      expect(_listing(_resourcesDir), <String>[
        'boot-lettering-art.json',
        'scene-fixture.json',
        'slots.json',
      ], reason: 'Resources/ 是 flutter.assets 里唯一按目录声明的配置源，'
          '必须与审核过的三项等值，否则新增的未审二进制会静默入包');
      final File bootLettering =
          File(_resourcesDir + '/boot-lettering-art.json');
      expect(bootLettering.lengthSync(), _bootLetteringSize,
          reason: 'boot-lettering-art.json 体积冻结，替换即失败');
      expect(_fileSha256(bootLettering.path), _bootLetteringSha256,
          reason: 'boot-lettering-art.json 哈希冻结，与另外两份配置同等对待');
      for (final String forbidden in <String>[
        'archive-cassette.bin',
        'archive-cassette-indices.bin',
        'archive-cassette.json',
        'archive-assembly.bin',
        'archive-assembly-indices.bin',
        'archive-assembly.json',
        'archive-baked-surface.bin',
        'archive-baked-light.bin',
        'archive-baked-normal.bin',
        'archive-cassette-geometry.json',
        'archive-assembly-geometry.json',
      ]) {
        expect(File(_resourcesDir + '/' + forbidden).existsSync(), isFalse,
            reason: 'Resources/ 同样是目录声明：' +
                forbidden +
                ' 属 Qt 预处理产物（scripts/audit-qt.py:67-80），不得混入');
      }
    });
  });

  group('scene-fixture.json：与 Qt RhiScene / Engine 读法一致', () {
    late Map<String, dynamic> fixture;
    late Map<String, dynamic> frame;
    late List<dynamic> draws;

    setUpAll(() {
      fixture = _loadJson(_fixturePath);
      frame = _object(fixture, 'frame');
      draws = _array(frame, 'draws');
    });

    test('字节与 Resources/ 权威副本一致，结构是 {"frame","rays"}', () {
      _expectSameBytes(_fixturePath, _fixtureCanonicalPath);
      expect(File(_fixturePath).lengthSync(), _fixtureSize);
      expect(_fileSha256(_fixturePath), _fixtureSha256);
      expect(fixture.keys.toSet(), <String>{'frame', 'rays'},
          reason: 'docs/ANDROID.md:613：draws 在 frame 下，顶层只有 frame 与 rays');
      for (final String key in <String>[
        'draws',
        'view',
        'projection',
        'aoProjection',
        'eye',
        'mode',
        'reference',
        'time',
        'stats',
      ]) {
        expect(frame.containsKey(key), isTrue, reason: 'frame 缺少 $key');
      }
    });

    test('view/projection 各 16 个数字（Engine.cpp:1495-1496 逐值比较）', () {
      for (final String key in <String>['view', 'projection', 'aoProjection']) {
        final List<dynamic> matrix = _array(frame, key);
        expect(matrix.length, 16, reason: '$key 必须是 4x4 矩阵');
        for (final dynamic value in matrix) {
          expect(value, isA<num>(), reason: '$key 的元素必须是数字');
        }
      }
      expect(_text(frame, 'mode'), 'archive');
      expect(_bool(frame, 'reference'), isTrue);
      expect(_number(frame, 'time'), closeTo(3.8609999999999998, 1e-12));
    });

    test('17 条 draw 的 id / mesh / name 序列冻结', () {
      expect(draws.length, 17,
          reason: 'docs/ANDROID.md:613：每份 fixture 各 17 条');
      for (int index = 0; index < draws.length; index++) {
        final Map<String, dynamic> draw =
            _objectAt(draws, index, 'frame.draws');
        expect(_int(draw, 'id'), _expectedDrawIds[index],
            reason: 'draws[$index].id 与冻结序列不一致');
        expect(_int(draw, 'mesh'), _expectedDrawMeshes[index],
            reason: 'draws[$index].mesh 与冻结序列不一致');
        final Object? name = draw['name'];
        expect(name, isA<String>(), reason: 'draws[$index].name 必须是字符串');
        expect(name! as String, _expectedDrawNames[index],
            reason: 'draws[$index].name 与冻结序列不一致');
        expect(_text(draw, 'asset', label: 'draws[$index]'), 'cassette',
            reason: 'RhiScene.cpp:701-711 只在 cassette/assembly 两套模型里解析');
        expect(_int(draw, 'count'), greaterThan(0),
            reason: 'RhiScene.cpp:2696 会跳过 count<=0 的 draw');
        for (final String key in <String>[
          'color',
          'floor',
          'instanced',
          'label',
          'matrices',
          'musicKey',
          'musicSelected',
          'side',
        ]) {
          expect(draw.containsKey(key), isTrue,
              reason: 'draws[$index] 缺少 $key');
        }
      }
    });

    test('每条 mesh>=0 的 draw 都落在同名部件上（RhiScene.cpp:2718-2725）', () {
      final List<String> parts = _exportPartNames(cassette.json);
      for (int index = 0; index < draws.length; index++) {
        final Map<String, dynamic> draw =
            _objectAt(draws, index, 'frame.draws');
        final int mesh = _int(draw, 'mesh');
        if (mesh < 0) {
          continue;
        }
        expect(mesh, lessThan(parts.length),
            reason: 'draws[$index] 的 mesh=' +
                mesh.toString() +
                ' 超出部件表（' +
                parts.length.toString() +
                ' 项），Qt 会走 else-if 分支把 draw 丢掉');
        expect(parts[mesh], _text(draw, 'name', label: 'draws[$index]'),
            reason: 'draws[$index] 声称的部件名与 GLB 第 ' +
                mesh.toString() +
                ' 个部件不一致');
      }
    });

    test('负 mesh 只允许程序化代号与 floor/label 两支，且没有会被静默丢弃的 draw',
        () {
      int floors = 0;
      int labels = 0;
      for (int index = 0; index < draws.length; index++) {
        final Map<String, dynamic> draw =
            _objectAt(draws, index, 'frame.draws');
        final int mesh = _int(draw, 'mesh');
        final bool label = _bool(draw, 'label');
        final bool floor = _bool(draw, 'floor');
        if (mesh >= 0) {
          continue;
        }
        expect(_proceduralMeshes.contains(mesh) || mesh == -1, isTrue,
            reason: 'mesh=' +
                mesh.toString() +
                ' 既不在 -2..-7 也不在 -1，Qt 会落到 label/floor 分支或 continue');
        if (mesh == -1) {
          expect(label || floor, isTrue,
              reason: 'mesh=-1 的 draws[$index] 既不是 label 也不是 floor，'
                  'RhiScene.cpp:2726-2729 会 continue');
          if (floor) {
            floors++;
          }
          if (label) {
            labels++;
          }
        }
      }
      expect(floors, 1, reason: '底盘 draw 只能有一条');
      expect(labels, 1,
          reason: 'docs/ANDROID.md:613：唯一 label:true 的静态陈列唱片');
    });

    test('唯一 label draw 是 frame.draws[16] 的静态陈列唱片', () {
      final Map<String, dynamic> displayDraw =
          _objectAt(draws, 16, 'frame.draws');
      expect(_int(displayDraw, 'id'), -526);
      expect(_int(displayDraw, 'mesh'), -1);
      expect(_bool(displayDraw, 'label'), isTrue);
      expect(_bool(displayDraw, 'musicSelected'), isTrue);
      expect(displayDraw['musicKey'], isNull,
          reason: 'RhiScene.cpp:2754-2756：静态陈列唱片没有曲目身份，'
              'key 为空时回落当前曲目标签');
      expect(displayDraw['name'], '');

      for (int index = 0; index < 16; index++) {
        final Map<String, dynamic> draw =
            _objectAt(draws, index, 'frame.draws');
        expect(_bool(draw, 'label'), isFalse,
            reason: 'draws[$index] 不应该是 label draw');
        expect(draw['musicKey'], isNull,
            reason: 'draws[$index].musicKey 为空，fixture 是静态参考帧');
        expect(_bool(draw, 'musicSelected'), index >= 5,
            reason: 'draws[$index].musicSelected 与冻结形态不符');
      }
    });

    test('rays 的 4 条拾取与 Engine.cpp:1497-1506 的 hit 断言一致', () {
      final List<dynamic> rays = _array(fixture, 'rays');
      expect(rays.length, 4, reason: 'fixture 冻结 4 条拾取射线');
      const List<List<double>> expected = <List<double>>[
        <double>[26.400000000000006, 288.0, 3.0, -1.0],
        <double>[546.4, 608.0, 2.0, 14.0],
        <double>[946.4, 808.0, 2.0, 19.0],
        <double>[1546.4, 1008.0, 2.0, 26.0],
      ];
      for (int index = 0; index < expected.length; index++) {
        final Map<String, dynamic> ray = _objectAt(rays, index, 'rays');
        expect(ray.keys.toSet(), <String>{'x', 'y', 'hit'},
            reason: 'rays[$index] 只允许 x / y / hit');
        expect(_number(ray, 'x'), closeTo(expected[index][0], 1e-9));
        expect(_number(ray, 'y'), closeTo(expected[index][1], 1e-9));
        final Map<String, dynamic> hit = _object(ray, 'hit');
        expect(_int(hit, 'lane'), expected[index][2].toInt(),
            reason: 'rays[$index].hit.lane 与 Qt 自检冻结值不一致');
        expect(_int(hit, 'row'), expected[index][3].toInt(),
            reason: 'rays[$index].hit.row 与 Qt 自检冻结值不一致');
        expect(_int(hit, 'lane'), inInclusiveRange(0, 4),
            reason: 'NativeScene.cpp:32-34 只有 5 条 lane');
        expect(_int(hit, 'row'), lessThan(40),
            reason: 'NativeScene::select 只接受 index<40 的记录');
      }
    });

    test('stats 满足 Engine.cpp:1486-1487 的自检前提', () {
      final Map<String, dynamic> stats = _object(frame, 'stats');
      expect(_int(stats, 'archiveCount'), 257,
          reason: 'archiveCount 必须 > 0，且冻结为 257');
      expect(_int(stats, 'archiveCandidates'), 454);
      expect(_bool(stats, 'loaded'), isTrue);
    });
  });

  group('slots.json：满足 NativeScene 的 5 条 lane 取数前提', () {
    late Map<String, dynamic> slots;
    late List<dynamic> records;

    setUpAll(() {
      slots = _loadJson(_slotsPath);
      records = _array(slots, 'records');
    });

    test('字节与 Resources/ 权威副本一致，顶层键只有三组', () {
      _expectSameBytes(_slotsPath, _slotsCanonicalPath);
      expect(File(_slotsPath).lengthSync(), _slotsSize);
      expect(_fileSha256(_slotsPath), _slotsSha256);
      expect(slots.keys.toSet(), <String>{'columns', 'categories', 'records'});
    });

    test('columns / categories 冻结为 5 个分类，且顺序一致', () {
      final List<dynamic> columns = _array(slots, 'columns');
      expect(columns.length, 5,
          reason: 'NativeScene.cpp:34 只累加 min(5, columns.size()) 条 lane');
      expect(columns.cast<String>().toList(), _slotColumns);
      final List<dynamic> categories = _array(slots, 'categories');
      expect(categories.cast<String>().toList(), _slotColumns,
          reason: 'categories 与 columns 是同一组分类，顺序必须一致');
    });

    test('40 条记录，字段恰好 id/title/category，id 唯一且分类可达', () {
      expect(records.length, 40,
          reason: 'NativeScene::select 以 index<40 为界，第 40 条会被忽略');
      final Set<String> ids = <String>{};
      final Map<String, int> perCategory = <String, int>{};
      for (int index = 0; index < records.length; index++) {
        final Map<String, dynamic> record =
            _objectAt(records, index, 'records');
        expect(record.keys.toSet(), <String>{'id', 'title', 'category'},
            reason: 'records[$index] 字段必须是 id/title/category');
        final String id = _text(record, 'id', label: 'records[$index]');
        expect(ids.add(id), isTrue, reason: '记录 id 重复：' + id);
        expect(RegExp(r'^SLOT-[1-5]-\d+$').hasMatch(id), isTrue,
            reason: 'id 格式不符：' + id);
        _text(record, 'title', label: 'records[$index]');
        final String category =
            _text(record, 'category', label: 'records[$index]');
        expect(_slotColumns, contains(category),
            reason: 'records[$index].category=' +
                category +
                ' 不在 columns 内，NativeScene 会静默丢掉这条记录');
        perCategory[category] = (perCategory[category] ?? 0) + 1;
      }
      for (final String column in _slotColumns) {
        expect(perCategory[column], 8,
            reason: column + ' 必须正好 8 条记录，才能铺满整列');
      }
      expect(perCategory.length, 5, reason: '只允许出现 columns 里的分类');
    });

    test('首尾记录冻结，防止槽位整体换序或换成真实账号数据', () {
      final Map<String, dynamic> first = _objectAt(records, 0, 'records');
      expect(_text(first, 'id'), 'SLOT-3-1');
      expect(_text(first, 'title'), '音乐槽位');
      expect(_text(first, 'category'), '我的歌单');

      final Map<String, dynamic> last = _objectAt(records, 39, 'records');
      expect(_text(last, 'id'), 'SLOT-5-8');
      expect(_text(last, 'category'), '收藏专辑');
    });
  });
}
