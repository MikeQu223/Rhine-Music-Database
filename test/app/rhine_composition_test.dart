import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/rhine_account_gateway.dart';
import 'package:rhine_music_database/app/rhine_composition.dart';
import 'package:rhine_music_database/app/rhine_playback_engine.dart';
import 'package:rhine_music_database/data/key_value_store.dart';
import 'package:rhine_music_database/scene/scene.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('组合根装配真实快照与明确的未接入能力', () async {
    final RhineComposition composition = await RhineComposition.load(
      preferenceStore: InMemoryKeyValueStore(),
    );

    // 偏好来自 SettingsController 的归一化结果，不伪装成持久化。
    expect(composition.preferences.isPersistent, isFalse);
    expect(composition.settingsState.themeMode, ThemeMode.light);
    expect(composition.settingsState.startupAnimation, isFalse);

    expect(composition.playback, isA<UnavailablePlaybackEngine>());
    expect(composition.playback.isAvailable, isFalse);
    await expectLater(
      composition.playback.play(),
      throwsA(isA<PlaybackEngineUnavailable>()),
    );

    expect(composition.accountGateway, isA<UnavailableAccountGateway>());
    final SceneAvailability scene = await composition.scene.resolve();
    expect(scene.isAvailable, isFalse);
    expect(
      scene.reason!.reason,
      SceneUnavailableReason.rendererNotWired,
    );

    composition.effects.applyTheme('dark');
    expect(composition.settingsState.themeMode, ThemeMode.dark);
    await composition.dispose();
  });
}
