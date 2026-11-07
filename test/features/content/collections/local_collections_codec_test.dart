import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/content/collections/local_collections.dart';
import 'package:rhine_music_database/features/content/collections/local_collections_codec.dart';

void main() {
  const codec = LocalCollectionsCodec();

  LocalCollections sample() => LocalCollections(
        provider: MusicProvider.siren,
        liked: const <String>['a', 'b'],
        playlists: <LocalPlaylist>[
          LocalPlaylist(
            id: 'p1',
            name: '通勤',
            createdAt: 1700000000000,
            trackIds: const <String>['t1', 't2'],
          ),
        ],
      );

  test('encode 输出 Qt 兼容的 version/provider 结构', () {
    final encoded = codec.encode(sample());
    final json = jsonDecode(encoded) as Map<String, Object?>;
    expect(json['version'], 1);
    expect(json['provider'], 'siren');
    expect(json['liked'], <String>['a', 'b']);
    final playlists = json['playlists'] as List<Object?>;
    expect(playlists, hasLength(1));
    final playlist = playlists.single as Map<String, Object?>;
    expect(playlist['trackIDs'], <String>['t1', 't2']);
  });

  test('decode 往返保留收藏与歌单', () {
    final decoded = codec.decode(codec.encode(sample()));
    expect(decoded, isNotNull);
    expect(decoded!.provider, MusicProvider.siren);
    expect(decoded.likedInOrder, <String>['a', 'b']);
    expect(decoded.playlistById('p1')?.trackIds, <String>['t1', 't2']);
  });

  test('空串与非法 JSON 返回 null', () {
    expect(codec.decode(''), isNull);
    expect(codec.decode('   '), isNull);
    expect(codec.decode('{oops'), isNull);
    expect(codec.decode('[]'), isNull);
  });

  test('版本或来源不匹配返回 null', () {
    final json = jsonDecode(codec.encode(sample())) as Map<String, Object?>;
    expect(codec.decode(jsonEncode(<String, Object?>{...json, 'version': 2})), isNull);
    expect(
      codec.decode(codec.encode(sample()), expectedProvider: MusicProvider.qq),
      isNull,
    );
  });
}
