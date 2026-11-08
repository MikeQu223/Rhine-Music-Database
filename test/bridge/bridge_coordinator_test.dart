import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/bridge_coordinator.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';

import '../support/fake_bridge_channel.dart';

void main() {
  test('Worker 生命周期交给 coordinator 后，在途请求立即失败并触发重启', () async {
    final channel = FakeBridgeChannel();
    final gateway = MusicGateway(channel: channel);
    final events = <BridgeHealth>[];
    final coordinator = BridgeCoordinator(
      channel: channel,
      gateway: gateway,
      onHealth: (health, _) => events.add(health),
    );
    addTearDown(coordinator.dispose);

    await coordinator.start();
    expect(channel.started, isTrue);

    final pending = gateway.request('search', params: <String, Object?>{'keywords': '周杰伦'});
    channel.emitLifecycle(BridgeLifecycleKind.workerExited, detail: 'worker 退出');
    await Future<void>.delayed(Duration.zero);

    await expectLater(
      pending,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.workerExited)),
    );
    expect(channel.restarts, 1);
    expect(events, contains(BridgeHealth.restarting));
    expect(coordinator.health, BridgeHealth.connecting);
  });

  test('runtime 退出后 gateway 拒绝新请求并进入不可恢复状态', () async {
    final channel = FakeBridgeChannel();
    final gateway = MusicGateway(channel: channel);
    final coordinator = BridgeCoordinator(channel: channel, gateway: gateway);
    addTearDown(coordinator.dispose);

    await coordinator.start();
    channel.emitLifecycle(BridgeLifecycleKind.runtimeExited, detail: 'node::Start 失败');
    await Future<void>.delayed(Duration.zero);

    expect(coordinator.health, BridgeHealth.unrecoverable);
    await expectLater(
      gateway.request('search', params: <String, Object?>{'keywords': '周杰伦'}),
      throwsA(isA<MusicFailure>().having(
        (failure) => failure.kind,
        'kind',
        MusicFailureKind.runtimeUnavailable,
      )),
    );
  });

  test('默认握手超时不超过 10 秒 SLA', () {
    final channel = FakeBridgeChannel();
    final gateway = MusicGateway(channel: channel);
    final coordinator = BridgeCoordinator(channel: channel, gateway: gateway);
    addTearDown(coordinator.dispose);
    expect(coordinator.watchdog.handshakeTimeout, lessThanOrEqualTo(const Duration(seconds: 10)));
    expect(coordinator.watchdog.handshakeTimeout, const Duration(seconds: 8));
  });

  test('ready 事件取消握手计时并进入 ready', () async {
    final channel = FakeBridgeChannel();
    final gateway = MusicGateway(channel: channel);
    final coordinator = BridgeCoordinator(channel: channel, gateway: gateway);
    addTearDown(coordinator.dispose);

    await coordinator.start();
    channel.emitLifecycle(BridgeLifecycleKind.ready);
    await Future<void>.delayed(Duration.zero);
    expect(coordinator.health, BridgeHealth.ready);
  });

  test('来源切换后旧 netease cookie 不再作为 qq 缓存 scope', () async {
    final channel = FakeBridgeChannel();
    final gateway = MusicGateway(channel: channel, provider: MusicProvider.netease);
    addTearDown(gateway.dispose);

    gateway.restoreCookies(<String, String>{'MUSIC_U': 'netease-user-a'});
    gateway.setProvider(MusicProvider.qq);
    gateway.updateToken('qq-user-b');
    final pending = gateway.request('search', params: <String, Object?>{'keywords': 'a'});
    expect(channel.lastRoute, startsWith('/qq/search'));
    channel.respondValue(channel.lastId, <String, Object?>{'items': <Object?>[]});
    await pending;
  });
}
