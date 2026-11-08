import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_composition.dart';
import 'package:rhine_music_database/app/app_storage.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/data/key_value_store.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/content/content.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

import '../features/playback/support/playback_fakes.dart';
import '../support/fake_bridge_channel.dart';

final AccountScope _netease = AccountScope.forProvider(MusicProvider.netease);
final AccountScope _kugou = AccountScope.kugou(KugouEdition.standard);
final AccountScope _qq = AccountScope.forProvider(MusicProvider.qq);

/// 把 play-history 写入变成可手动放行的闸门，用来制造 scope 清理失败与迟到结果。
class _GatedPreferencesStore extends KeyValuePreferencesStore {
  _GatedPreferencesStore(KeyValueStore store) : super(store);

  final List<Completer<void>> historyGates = <Completer<void>>[];
  bool failHistoryWrite = false;

  @override
  Future<void> setString(String key, String value) async {
    if (key != JsonPlaybackHistoryStore.storageKey) {
      await super.setString(key, value);
      return;
    }
    final Completer<void> gate = Completer<void>();
    historyGates.add(gate);
    final bool fail = failHistoryWrite;
    failHistoryWrite = false;
    await gate.future;
    if (fail) {
      throw StateError('play-history 写入失败');
    }
  }
}

/// 可控地卡住一次 stop，用来让旧 scope 的清理链晚于新 scope 完成。
class _GatedAudioEngine extends FakeAudioEngine {
  final List<Completer<void>> stopGates = <Completer<void>>[];
  bool gateNextStop = false;

  @override
  Future<void> stop() async {
    stopCalls++;
    if (!gateNextStop) {
      return;
    }
    gateNextStop = false;
    final Completer<void> gate = Completer<void>();
    stopGates.add(gate);
    await gate.future;
  }
}

class _MemoryCollectionsStore implements LocalCollectionsStore {
  @override
  Future<LocalCollections?> load(MusicProvider provider) async => null;

  @override
  Future<void> save(LocalCollections collections) async {}
}

class _Harness {
  _Harness() {
    composition = AppComposition(
      storage: InMemoryKeyValueStore(),
      credentials: const UnsupportedCredentialStore(),
      audioEngine: audio,
      collections: _MemoryCollectionsStore(),
      channel: FakeBridgeChannel(),
      preferencesStore: prefs,
      log: (String message) {},
    );
  }

  final _GatedPreferencesStore prefs =
      _GatedPreferencesStore(InMemoryKeyValueStore());
  final _GatedAudioEngine audio = _GatedAudioEngine();
  late final AppComposition composition;

  void dispose() => composition.dispose();
}

Future<void> _until(bool Function() condition) async {
  for (int i = 0; i < 50; i++) {
    if (condition()) {
      return;
    }
    await Future<void>.delayed(Duration.zero);
  }
  expect(condition(), isTrue);
}

void main() {
  test('scope 清理失败时进入不可重试失败页并暂停自动保存', () async {
    final _Harness harness = _Harness();
    addTearDown(harness.dispose);
    await harness.composition.session.initialize();

    harness.prefs.failHistoryWrite = true;
    final Future<bool> switching =
        harness.composition.session.switchTo(_kugou);
    await _until(() => harness.prefs.historyGates.length == 1);

    harness.prefs.historyGates.single.completeError(
      StateError('历史清理失败'),
    );
    await harness.composition.scopeChangeSettled;
    await switching;

    expect(harness.composition.bootPhase, BootPhase.failed);
    expect(harness.composition.bootError, isA<MusicFailure>());
    final MusicFailure failure =
        harness.composition.bootError! as MusicFailure;
    expect(failure.retryable, isFalse);
    expect(harness.composition.sessionSavePaused, isTrue);
  });

  test('晚到的旧 scope 清理不覆盖已 ready 的新 scope', () async {
    final _Harness harness = _Harness();
    addTearDown(harness.dispose);
    await harness.composition.session.initialize();

    // A：第一次切换清理失败，应用进入失败页。
    harness.prefs.failHistoryWrite = true;
    final Future<bool> first =
        harness.composition.session.switchTo(_kugou);
    await _until(() => harness.prefs.historyGates.length == 1);
    harness.prefs.historyGates[0].completeError(
      StateError('历史清理失败'),
    );
    await harness.composition.scopeChangeSettled;
    await first;
    expect(harness.composition.bootPhase, BootPhase.failed);
    expect(harness.composition.sessionSavePaused, isTrue);

    // B：下一次清理完整成功，必须从失败页恢复到 ready。
    final Future<bool> second =
        harness.composition.session.switchTo(_netease);
    await _until(() => harness.prefs.historyGates.length == 2);
    harness.prefs.historyGates[1].complete();
    await harness.composition.scopeChangeSettled;
    await second;
    expect(harness.composition.bootPhase, BootPhase.ready);
    expect(harness.composition.bootError, isNull);
    expect(harness.composition.sessionSavePaused, isFalse);

    // C：卡住旧 scope 的 stop，让它的清理链晚于 D 完成。
    harness.audio.gateNextStop = true;
    final Future<bool> third =
        harness.composition.session.switchTo(_kugou);
    await _until(() => harness.audio.stopGates.length == 1);

    // D：新 scope 完成清理并进入 ready。
    final Future<bool> fourth =
        harness.composition.session.switchTo(_qq);
    await _until(() => harness.prefs.historyGates.length == 3);
    harness.prefs.historyGates[2].complete();
    await harness.composition.scopeChangeSettled;
    await fourth;
    expect(harness.composition.bootPhase, BootPhase.ready);
    expect(harness.composition.bootError, isNull);
    expect(harness.composition.sessionSavePaused, isFalse);
    expect(harness.composition.scope.key, _qq.key);

    // C 的晚到 continuation 只能被丢弃，不能把新 scope 再压回失败/暂停。
    harness.audio.stopGates.single.complete();
    for (int i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    await third;
    expect(harness.composition.bootPhase, BootPhase.ready);
    expect(harness.composition.bootError, isNull);
    expect(harness.composition.sessionSavePaused, isFalse);
    expect(harness.composition.scope.key, _qq.key);
  });
}
