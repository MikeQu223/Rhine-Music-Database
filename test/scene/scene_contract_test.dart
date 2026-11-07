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

  test('lib/scene 不引入第三方 3D 渲染器或 2D 回退资源', () {
    final files = Directory('lib/scene')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .toList();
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
