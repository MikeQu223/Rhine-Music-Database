import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/update_service.dart';

void main() {
  test('DisabledUpdateService 永远关闭且不触网', () async {
    const service = DisabledUpdateService();
    expect(service.enabled, isFalse);
    expect(await service.check(), isNull);
    await service.openReleasePage();
  });
}
