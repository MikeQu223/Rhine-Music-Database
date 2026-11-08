import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _rendererImport = RegExp(
  r'''^[ \t]*(?:import|export)[ \t]+['"](?:package:)?(flutter_scene|three_js|flutter_gl)(?:/|['"])''',
  multiLine: true,
);

void main() {
  test('契约正则能抓到任意行 import 与 export，且不误伤本包导入', () {
    expect(
      _rendererImport
          .firstMatch("import 'package:flutter_scene/flutter_scene.dart';")
          ?.group(1),
      'flutter_scene',
    );
    expect(
      _rendererImport
          .firstMatch("export 'package:three_js/three_js.dart';")
          ?.group(1),
      'three_js',
    );
    expect(
      _rendererImport.hasMatch(
        "import 'package:rhine_music_database/scene/scene.dart';",
      ),
      isFalse,
    );
    expect(
      _rendererImport
          .firstMatch("// header\nimport 'package:flutter_scene/scene.dart';")
          ?.group(1),
      'flutter_scene',
    );
  });

  test('pubspec 只允许候选 A 的精确依赖，禁止其他第三方 3D 渲染器', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    // 注释里讨论候选引擎不算引入依赖；只有真正声明为依赖才算。
    final declared = pubspec
        .split('\n')
        .where((line) => !line.trimLeft().startsWith('#'))
        .join('\n');

    expect(
      RegExp(
        r'^[ \t]*flutter_scene[ \t]*:[ \t]*0\.24\.3[ \t]*$',
        multiLine: true,
      ).allMatches(declared).length,
      1,
      reason: '只允许一条 flutter_scene: 0.24.3 候选依赖',
    );
    expect(
      RegExp(
        r'^[ \t]*flutter_gpu[ \t]*:[ \t]*\n[ \t]+sdk[ \t]*:[ \t]*flutter[ \t]*$',
        multiLine: true,
      ).hasMatch(declared),
      isTrue,
      reason: '候选 entry 直接导入 flutter_gpu SDK 包',
    );
    expect(
      RegExp(
        r'^[ \t]*vector_math[ \t]*:[ \t]*2\.4\.0[ \t]*$',
        multiLine: true,
      ).hasMatch(declared),
      isTrue,
      reason: 'vector_math 固定为 lock 中已有版本',
    );
    expect(
      RegExp(r'^[ \t]*(?:three_js|flutter_gl)[ \t]*:', multiLine: true)
          .hasMatch(declared),
      isFalse,
      reason: '候选只允许 flutter_scene，不得引入其他 3D 渲染器',
    );
  });

  test('仅两个隔离候选文件可导入 flutter_scene，且禁止 2D/Qt 回退', () {
    final files = <File>[
      ...Directory('lib/scene')
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart')),
      ...Directory('test/scene')
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))
          // 本文件用字面量定义禁用词正则与样例字符串，扫描自身必然命中；
          // 用精确路径排除，避免误豁免未来的 *_scene_contract_test.dart。
          .where(
            (file) =>
                file.absolute.path !=
                File('test/scene/scene_contract_test.dart').absolute.path,
          ),
    ];
    expect(files, isNotEmpty);

    final forbiddenAsset = RegExp(
      r'Image\.asset|AssetImage|VideoPlayer|PlatformView|RhiScene|OpticalScene',
    );
    final flutterSceneImporters = <String>{};

    for (final file in files) {
      final source = file.readAsStringSync();
      for (final match in _rendererImport.allMatches(source)) {
        final renderer = match.group(1);
        if (renderer != 'flutter_scene') {
          fail('禁止第三方 3D 渲染器导入（' + (renderer ?? 'unknown') + '）: ' +
              file.path);
        }
        flutterSceneImporters.add(file.absolute.path);
      }
      expect(
        forbiddenAsset.hasMatch(source),
        isFalse,
        reason: '禁止 2D 图像/视频/Qt 场景回退: ' + file.path,
      );
    }

    expect(
      flutterSceneImporters,
      {
        File('lib/scene/flutter_scene_fixture_camera.dart').absolute.path,
        File('lib/scene/flutter_scene_vulkan_entry.dart').absolute.path,
      },
      reason: 'flutter_scene 导入必须精确隔离在两个候选文件',
    );
  });

  test('scene.dart 不经 barrel 导出候选渲染实现', () {
    final barrel = File('lib/scene/scene.dart').readAsStringSync();
    final exports = barrel
        .split('\n')
        .where((line) => line.trimLeft().startsWith('export '))
        .join('\n');
    expect(exports.contains('flutter_scene_'), isFalse);
  });
}
