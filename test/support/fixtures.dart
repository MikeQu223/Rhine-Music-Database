import 'dart:convert';
import 'dart:io';

/// fixture 加载器；测试只回放 JSON，不访问网络或真实账号。
Future<Map<String, Object?>> loadFixture(String name) async {
  final file = File('test/fixtures/$name.json');
  final content = await file.readAsString();
  final decoded = jsonDecode(content);
  if (decoded is! Map) {
    throw StateError('fixture $name 不是 JSON 对象');
  }
  return decoded.map((key, value) => MapEntry(key.toString(), value));
}
