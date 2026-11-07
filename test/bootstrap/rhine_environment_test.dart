import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bootstrap/rhine_environment.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';

void main() {
  test('worker 环境只包含计划约定的四个键', () {
    const RhineEnvironment environment = RhineEnvironment(
      tmpDir: '/data/user/0/rhine.music.database/cache/node-tmp',
      qqDeviceStatePath: '/data/user/0/rhine.music.database/files/qq-device-state.json',
      kugouDeviceStatePath:
          '/data/user/0/rhine.music.database/files/kugou-device-state.json',
      kugouEdition: KugouEdition.concept,
    );

    expect(environment.toWorkerEnvironment(), <String, String>{
      'TMPDIR': '/data/user/0/rhine.music.database/cache/node-tmp',
      'RHINE_QQ_DEVICE_STATE_PATH':
          '/data/user/0/rhine.music.database/files/qq-device-state.json',
      'RHINE_KUGOU_DEVICE_STATE_PATH':
          '/data/user/0/rhine.music.database/files/kugou-device-state.json',
      'RHINE_KUGOU_EDITION': 'lite',
    });
    expect(environment.isComplete, isTrue);
  });

  test('空路径不构成完整环境', () {
    const RhineEnvironment environment = RhineEnvironment(
      tmpDir: '',
      qqDeviceStatePath: '/qq.json',
      kugouDeviceStatePath: '/kugou.json',
    );

    expect(environment.isComplete, isFalse);
    expect(environment.kugouEdition, KugouEdition.standard);
  });
}
