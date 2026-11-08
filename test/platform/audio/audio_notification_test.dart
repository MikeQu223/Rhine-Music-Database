import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/platform/audio/audio_notification.dart';

void main() {
  group('AudioQueueItem', () {
    test('maps every field to a media item', () {
      const item = AudioQueueItem(
        id: '42',
        title: 'Track title',
        artist: 'Artist',
        album: 'Album',
        genre: 'Genre',
        duration: Duration(seconds: 217),
        artUri: null,
        artHeaders: <String, String>{'Referer': 'https://example.com'},
      );

      final media = item.toMediaItem();
      expect(media.id, '42');
      expect(media.title, 'Track title');
      expect(media.artist, 'Artist');
      expect(media.album, 'Album');
      expect(media.genre, 'Genre');
      expect(media.duration, const Duration(seconds: 217));
      expect(media.artHeaders, const {'Referer': 'https://example.com'});
    });

    test('leaves optional metadata null and artwork headers absent', () {
      const item = AudioQueueItem(id: '1', title: 'Only title');
      final media = item.toMediaItem();
      expect(media.id, '1');
      expect(media.title, 'Only title');
      expect(media.artist, isNull);
      expect(media.album, isNull);
      expect(media.artUri, isNull);
      expect(media.artHeaders, isNull);
    });

    test('passes artwork uri through', () {
      final artUri = Uri.parse('https://cdn.example.com/cover.jpg');
      final item = AudioQueueItem(
        id: '1',
        title: 'With art',
        artUri: artUri,
      );
      expect(item.toMediaItem().artUri, artUri);
    });
  });
}
