/// 控制器消费解析结论：试听回退与未知错误提示。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/playback/playback.dart';

import '../queue/support/queue_fakes.dart';
import 'support/playback_fakes.dart';

void main() {
  test('试听回退正式音源后不再标记为试听片段', () async {
    final resolver =
        ScriptedPlaybackResolver((track, quality, alternative, preview) {
      if (preview) {
        return null;
      }
      return defaultPlaybackSource;
    });
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: resolver,
    );
    controller.setProvider(MusicProvider.qq);

    await controller.play(
      makeTrack('q1', provider: MusicProvider.qq),
      preview: true,
    );

    expect(controller.trial, isFalse);
    expect(controller.status, '试听不可用，已切换为正式音源');
    expect(controller.lastResolution?.previewFallback, isTrue);
  });

  test('解析器抛非 MusicFailure 时给出音频地址不可用', () async {
    final controller = PlaybackController(
      engine: FakeAudioEngine(),
      resolver: ScriptedPlaybackResolver((track, quality, _, __) {
        throw StateError('boom');
      }),
    );

    await controller.play(makeTrack('s1'));

    expect(controller.failed, isTrue);
    expect(controller.status, '音频地址不可用');
    expect(controller.lastResolution, isNull);
  });
}
