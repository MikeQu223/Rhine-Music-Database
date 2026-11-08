import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/platform/audio/audio_session_policy.dart';

void main() {
  group('AudioSessionPolicy', () {
    test('pauses on a pause interruption and resumes when it ends', () {
      final policy = AudioSessionPolicy();
      expect(
        policy.onInterruptionBegan(
          AudioInterruptionType.pause,
          playing: true,
        ),
        AudioDuckAction.pause,
      );
      expect(policy.pendingResume, isTrue);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.pause),
        AudioResumeAction.resume,
      );
      expect(policy.pendingResume, isFalse);
    });

    test('does not queue a resume when an interruption starts while paused', () {
      final policy = AudioSessionPolicy();
      expect(
        policy.onInterruptionBegan(
          AudioInterruptionType.pause,
          playing: false,
        ),
        AudioDuckAction.none,
      );
      expect(policy.pendingResume, isFalse);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.pause),
        AudioResumeAction.none,
      );
    });

    test('ducks instead of pausing and restores volume when it ends', () {
      final policy = AudioSessionPolicy();
      expect(
        policy.onInterruptionBegan(
          AudioInterruptionType.duck,
          playing: true,
        ),
        AudioDuckAction.duck,
      );
      expect(policy.ducked, isTrue);
      expect(AudioSessionPolicy.duckedVolume, 0.2);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.duck),
        AudioResumeAction.unduck,
      );
      expect(policy.ducked, isFalse);
      expect(policy.pendingResume, isFalse);
    });

    test('explicit pause suppresses auto-resume after an interruption', () {
      final policy = AudioSessionPolicy()
        ..onExplicitPause()
        ..onInterruptionBegan(AudioInterruptionType.pause, playing: true);
      expect(policy.pendingResume, isFalse);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.pause),
        AudioResumeAction.none,
      );
      expect(policy.suppressAutoResume, isTrue);
    });

    test('explicit play clears the suppression again', () {
      final policy = AudioSessionPolicy()
        ..onExplicitPause()
        ..onExplicitPlay()
        ..onInterruptionBegan(AudioInterruptionType.pause, playing: true);
      expect(policy.pendingResume, isTrue);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.pause),
        AudioResumeAction.resume,
      );
    });

    test('becoming noisy pauses and suppresses later auto-resume', () {
      final policy = AudioSessionPolicy();
      expect(
        policy.onBecomingNoisy(playing: true),
        AudioDuckAction.pause,
      );
      expect(policy.suppressAutoResume, isTrue);
      expect(policy.pendingResume, isFalse);
      expect(policy.ducked, isFalse);
      policy.onInterruptionBegan(AudioInterruptionType.pause, playing: true);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.pause),
        AudioResumeAction.none,
      );
    });

    test('unknown interruptions pause without automatic resume', () {
      final policy = AudioSessionPolicy();
      expect(
        policy.onInterruptionBegan(
          AudioInterruptionType.unknown,
          playing: true,
        ),
        AudioDuckAction.pause,
      );
      expect(policy.suppressAutoResume, isTrue);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.unknown),
        AudioResumeAction.none,
      );
    });

    test('switching scope drops a pending resume from the old track', () {
      final policy = AudioSessionPolicy()
        ..onInterruptionBegan(AudioInterruptionType.pause, playing: true);
      expect(policy.pendingResume, isTrue);
      policy.onScopeSwitch();
      expect(policy.pendingResume, isFalse);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.pause),
        AudioResumeAction.none,
      );
    });

    test('completion drops a pending resume', () {
      final policy = AudioSessionPolicy()
        ..onInterruptionBegan(AudioInterruptionType.pause, playing: true);
      policy.onCompleted();
      expect(policy.pendingResume, isFalse);
      expect(
        policy.onInterruptionEnded(AudioInterruptionType.pause),
        AudioResumeAction.none,
      );
    });
  });
}
