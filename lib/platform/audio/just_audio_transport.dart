import 'package:just_audio/just_audio.dart';

/// Thin wrapper around [AudioPlayer] so the engine is not coupled to every
/// `just_audio` type. Header forwarding relies on `AudioSource.uri`, which
/// makes `just_audio` use its local proxy for authenticated requests.
class JustAudioTransport {
  JustAudioTransport() : _player = AudioPlayer(handleInterruptions: false);

  final AudioPlayer _player;

  Stream<PlayerState> get playerStateStream => _player.playerStateStream;
  Stream<Duration> get positionStream => _player.positionStream;
  Stream<Duration?> get durationStream => _player.durationStream;
  Stream<PlayerException> get errorStream => _player.errorStream;

  Duration get position => _player.position;
  Duration get bufferedPosition => _player.bufferedPosition;

  Future<Duration?> load(
    Uri uri, {
    Map<String, String>? headers,
    Duration initialPosition = Duration.zero,
  }) {
    final source = AudioSource.uri(
      uri,
      headers: headers == null || headers.isEmpty
          ? null
          : Map<String, String>.unmodifiable(headers),
    );
    return _player.setAudioSource(
      source,
      preload: true,
      initialPosition: initialPosition,
    );
  }

  Future<void> play() => _player.play();

  Future<void> pause() => _player.pause();

  Future<void> seek(Duration position) => _player.seek(position);

  Future<void> stop() => _player.stop();

  Future<void> setVolume(double volume) => _player.setVolume(volume);

  Future<void> dispose() => _player.dispose();
}
