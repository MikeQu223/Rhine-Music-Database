import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lib/scene 不引入第三方 3D 渲染器或 2D 回退资源', () {
    final files = Directory('lib/scene')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .toList();
    expect(files, isNotEmpty);

    final forbiddenImport = RegExp(
      r'''
^\s*import\s+['"][^'"]*(flutter_scene|three_js|flutter_gl)
''',
      multiLine: true,
    );
    final forbiddenAsset = RegExp(
      r'Image\.asset|AssetImage|VideoPlayer|PlatformView|RhiScene|OpticalScene',
    );

    for (final file in files) {
      final source = file.readAsStringSync();
      expect(
        forbiddenImport.hasMatch(source),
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
