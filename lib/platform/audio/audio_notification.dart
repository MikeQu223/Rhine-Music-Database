import 'package:audio_service/audio_service.dart';

/// Display metadata for one queue entry in the media notification.
///
/// This is a platform-layer value object: it deliberately does not depend on
/// the app's domain `Track`, so the host decides which fields to expose.
class AudioQueueItem {
  const AudioQueueItem({
    required this.id,
    required this.title,
    this.artist,
    this.album,
    this.genre,
    this.duration,
    this.artUri,
    this.artHeaders,
  });

  final String id;
  final String title;
  final String? artist;
  final String? album;
  final String? genre;
  final Duration? duration;
  final Uri? artUri;
  final Map<String, String>? artHeaders;

  /// Converts this item to the `audio_service` model.
  MediaItem toMediaItem() => MediaItem(
        id: id,
        title: title,
        artist: artist,
        album: album,
        genre: genre,
        duration: duration,
        artUri: artUri,
        artHeaders: artHeaders,
      );
}
