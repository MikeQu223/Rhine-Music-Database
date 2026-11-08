import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/platform/audio/audio_source_validation.dart';

void main() {
  group('parseHttpAudioUri', () {
    test('accepts https and keeps query parameters', () {
      final uri = parseHttpAudioUri(
        ' https://cdn.example.com/a.flac?token=1 ',
      );
      expect(uri, isNotNull);
      expect(uri!.scheme, 'https');
      expect(uri.host, 'cdn.example.com');
      expect(uri.path, '/a.flac');
      expect(uri.queryParameters['token'], '1');
    });

    test('accepts plain http', () {
      expect(parseHttpAudioUri('http://127.0.0.1:8080/a.mp3'), isNotNull);
    });

    test('rejects empty, relative, hostless and non-http(s) values', () {
      const invalid = <String>[
        '',
        '   ',
        '/music/a.mp3',
        'music/a.mp3',
        'ftp://example.com/a.mp3',
        'file:///tmp/a.mp3',
        'content://media/a.mp3',
        'https://',
        'http:///a.mp3',
        'not a url',
      ];
      for (final value in invalid) {
        expect(parseHttpAudioUri(value), isNull, reason: value);
      }
    });

    test('accepts upper-case scheme and rejects empty host', () {
      expect(parseHttpAudioUri('HTTPS://Example.com/a.mp3'), isNotNull);
      expect(parseHttpAudioUri('https:///a.mp3'), isNull);
    });
  });
}
