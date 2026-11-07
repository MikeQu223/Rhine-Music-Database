import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';
import 'package:rhine_music_database/bridge/bridge_watchdog.dart';
import 'package:rhine_music_database/domain/music_failure.dart';

void main() {
  late List<MusicFailure> failed;
  late List<String> health;
  late int restarts;
  late bool restartThrows;

  setUp(() {
    failed = <MusicFailure>[];
    health = <String>[];
    restarts = 0;
    restartThrows = false;
  });

  BridgeWatchdog build() => BridgeWatchdog(
        restartWorker: () async {
          restarts++;
          if (restartThrows) {
            throw StateError('spawn failed');
          }
        },
        failPending: failed.add,
        onHealth: (state, detail) => health.add(state.name),
        handshakeTimeout: const Duration(milliseconds: 40),
      );

  test('Worker 退出后重启并重新进入 connecting', () async {
    final watchdog = build();
    watchdog.start();
    watchdog.ready();
    expect(watchdog.health, BridgeHealth.ready);
    watchdog.workerExited(code: 1);
    expect(failed.single.kind, MusicFailureKind.workerExited);
    await Future<void>.delayed(Duration.zero);
    expect(restarts, 1);
    expect(watchdog.health, BridgeHealth.connecting);
    watchdog.ready();
    expect(watchdog.health, BridgeHealth.ready);
    watchdog.dispose();
  });

  test('握手超时视为 Worker 退出', () async {
    final watchdog = build();
    watchdog.start();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(watchdog.health, anyOf(BridgeHealth.restarting, BridgeHealth.connecting));
    expect(restarts, 1);
    watchdog.dispose();
  });

  test('runtime 退出进入不可恢复状态并结束在途请求', () {
    final watchdog = build();
    watchdog.start();
    watchdog.runtimeExited('node 已退出');
    expect(watchdog.health, BridgeHealth.unrecoverable);
    expect(failed.single.kind, MusicFailureKind.runtimeUnavailable);
    expect(watchdog.isUnrecoverable, isTrue);
    watchdog.dispose();
  });

  test('重启失败进入不可恢复状态但不冒充 runtime 退出', () async {
    restartThrows = true;
    final watchdog = build();
    watchdog.start();
    watchdog.workerExited();
    await Future<void>.delayed(Duration.zero);
    expect(watchdog.health, BridgeHealth.unrecoverable);
    expect(failed.map((failure) => failure.kind), contains(MusicFailureKind.workerExited));
    expect(failed.map((failure) => failure.kind), isNot(contains(MusicFailureKind.runtimeUnavailable)));
    watchdog.dispose();
  });

  test('超过重启上限后不再无限重启', () async {
    final watchdog = build();
    watchdog.start();
    for (var index = 0; index < 5; index++) {
      watchdog.workerExited();
      await Future<void>.delayed(Duration.zero);
    }
    expect(watchdog.health, BridgeHealth.unrecoverable);
    expect(restarts, 3);
    expect(failed.map((failure) => failure.kind), isNot(contains(MusicFailureKind.runtimeUnavailable)));
    watchdog.dispose();
  });
}
