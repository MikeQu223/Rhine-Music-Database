import 'package:audio_session/audio_session.dart';

/// What the engine should do with playback when an interruption begins.
enum AudioDuckAction { none, pause, duck }

/// What the engine should do with playback when an interruption ends.
enum AudioResumeAction { none, resume, unduck }

/// Pure state machine translating audio-session events into engine actions.
///
/// Keeping this logic free of plugin types makes the resume/duck policy
/// testable without Android and keeps [JustAudioEngine] limited to wiring.
class AudioSessionPolicy {
  /// Volume used while the system asks the app to duck instead of pausing.
  static const double duckedVolume = 0.2;

  bool _ducked = false;
  bool _pendingResume = false;
  bool _suppressAutoResume = false;

  /// Whether the app is currently in a system-requested ducked state.
  bool get ducked => _ducked;

  /// Whether a pause-type interruption started while playback was running.
  bool get pendingResume => _pendingResume;

  /// Whether an explicit pause, unplug or unknown interruption disabled
  /// automatic resume until the user starts playback again.
  bool get suppressAutoResume => _suppressAutoResume;

  /// Handles the beginning of an interruption.
  AudioDuckAction onInterruptionBegan(
    AudioInterruptionType type, {
    required bool playing,
  }) {
    if (!playing) {
      return AudioDuckAction.none;
    }
    switch (type) {
      case AudioInterruptionType.pause:
        _pendingResume = !_suppressAutoResume;
        return AudioDuckAction.pause;
      case AudioInterruptionType.duck:
        _ducked = true;
        return AudioDuckAction.duck;
      case AudioInterruptionType.unknown:
        _pendingResume = false;
        _suppressAutoResume = true;
        return AudioDuckAction.pause;
    }
  }

  /// Handles the end of an interruption.
  AudioResumeAction onInterruptionEnded(AudioInterruptionType type) {
    final pending = _pendingResume;
    _pendingResume = false;
    if (type == AudioInterruptionType.duck && _ducked) {
      _ducked = false;
      return AudioResumeAction.unduck;
    }
    if (type == AudioInterruptionType.pause &&
        pending &&
        !_suppressAutoResume) {
      return AudioResumeAction.resume;
    }
    return AudioResumeAction.none;
  }

  /// Headphones were unplugged or a Bluetooth device disconnected.
  ///
  /// Playback pauses and automatic resume stays suppressed: sound must not
  /// unexpectedly move to the phone speaker, and the next start is explicit.
  AudioDuckAction onBecomingNoisy({required bool playing}) {
    _pendingResume = false;
    _suppressAutoResume = true;
    _ducked = false;
    return playing ? AudioDuckAction.pause : AudioDuckAction.none;
  }

  /// The user (or a notification action) explicitly started playback.
  void onExplicitPlay() {
    _pendingResume = false;
    _suppressAutoResume = false;
  }

  /// The user (or a notification action) explicitly paused playback.
  void onExplicitPause() {
    _pendingResume = false;
    _suppressAutoResume = true;
  }

  /// A new source was loaded or playback was stopped: a pending resume belongs
  /// to the previous scope and must never restart it.
  void onScopeSwitch() {
    _pendingResume = false;
  }

  /// The current source reached its end.
  void onCompleted() {
    _pendingResume = false;
  }
}
