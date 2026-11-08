import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _forbiddenRendererImport = RegExp(
  r'''(?:^|\n)\s*(?:import|export)\s+['"](?:package:)?(?:flutter_scene|three_js|flutter_gl)(?:/|['"])''',
);

void main() {
  test('契约正则能抓到首行 import 与 export', () {
    expect(
      _forbiddenRendererImport.hasMatch(
        "import 'package:flutter_scene/flutter_scene.dart';",
      ),
      isTrue,
    );
    expect(
      _forbiddenRendererImport.hasMatch(
        "export 'package:three_js/three_js.dart';",
      ),
      isTrue,
    );
    expect(
      _forbiddenRendererImport.hasMatch(
        "import 'package:rhine_music_database/scene/scene.dart';",
      ),
      isFalse,
    );
  });

  test('pubspec 不引入第三方 3D 渲染器依赖（注释不计）', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    // 注释里讨论候选引擎（例如 M0 owner 的 3D 选型说明）不算引入依赖；
    // 只有真正声明为依赖才算违规。
    final declared = pubspec
        .split('\n')
        .where((line) => !line.trimLeft().startsWith('#'))
        .join('\n');
    // 只匹配 YAML 依赖键（行首缩进后紧跟冒号），description 等正文提及不算；
    // 注释已在上面整行剥离。
    expect(
      RegExp(
        r'^\s*(?:flutter_scene|three_js|flutter_gl)\s*:',
        multiLine: true,
      ).hasMatch(declared),
      isFalse,
      reason: 'M0.5 静态阶段不猜测第三方 3D 渲染器依赖',
    );
  });

  test('lib/scene 与 test/scene 不引入第三方 3D 渲染器或 2D 回退资源', () {
    final files = <File>[
      ...Directory('lib/scene')
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart')),
      ...Directory('test/scene')
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))
          // 本文件用字面量定义上面的禁用词正则与样例字符串，扫描自身必然命中；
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

    for (final file in files) {
      final source = file.readAsStringSync();
      expect(
        _forbiddenRendererImport.hasMatch(source),
        isFalse,
        reason: '禁止第三方 3D 渲染器导入: ' + file.path,
      );
      expect(
        forbiddenAsset.hasMatch(source),
        isFalse,
        reason: '禁止 2D 图像/视频/Qt 场景回退: ' + file.path,
      );
    }
  });
}
