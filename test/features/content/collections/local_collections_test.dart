import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/content/collections/local_collections.dart';

void main() {
  group('LocalPlaylist', () {
    test('去掉空 id 与重复曲目并保持加入顺序', () {
      final playlist = LocalPlaylist(
        id: 'p1',
        name: '通勤',
        createdAt: 100,
        trackIds: const <String>['a', '', 'b', 'a'],
      );
      expect(playlist.trackIds, <String>['a', 'b']);
      expect(playlist.trackCount, 2);
    });

    test('JSON 使用 Qt 的 trackIDs 字段并可往返解析', () {
      final playlist = LocalPlaylist(
        id: 'p1',
        name: '通勤',
        createdAt: 100,
        trackIds: const <String>['a', 'b'],
      );
      final json = playlist.toJson();
      expect(json['id'], 'p1');
      expect(json['trackIDs'], <String>['a', 'b']);
      expect(LocalPlaylist.tryParse(json), playlist);
    });

    test('损坏条目返回 null，名称会 trim', () {
      expect(LocalPlaylist.tryParse(<String, Object?>{'id': 'p1', 'name': '  通勤  '})?.name, '通勤');
      expect(LocalPlaylist.tryParse(<String, Object?>{'id': 'p1', 'name': '   '}), isNull);
      expect(LocalPlaylist.tryParse(null), isNull);
      expect(LocalPlaylist.tryParse('x'), isNull);
      expect(LocalPlaylist.tryParse(<String, Object?>{'id': '', 'name': 'x'}), isNull);
      expect(LocalPlaylist.tryParse(<String, Object?>{'id': 'p1', 'name': ''}), isNull);
    });

    test('copyWith 只改名称或曲目，不动创建时间', () {
      final playlist = LocalPlaylist(id: 'p1', name: '通勤', createdAt: 100);
      final renamed = playlist.copyWith(name: '夜间');
      expect(renamed.id, 'p1');
      expect(renamed.name, '夜间');
      expect(renamed.createdAt, 100);
      expect(renamed.trackIds, isEmpty);
    });
  });

  group('LocalCollections', () {
    test('liked 文件顺序保留，展示顺序反转', () {
      final collections = LocalCollections(
        provider: MusicProvider.siren,
        liked: const <String>['a', 'b', 'a', ''],
      );
      expect(collections.likedInOrder, <String>['a', 'b']);
      expect(collections.likedIds, <String>['b', 'a']);
      expect(collections.likedCount, 2);
      expect(collections.isLiked('a'), isTrue);
    });

    test('歌单按创建时间倒序，同一时间保持插入顺序', () {
      final collections = LocalCollections(
        provider: MusicProvider.siren,
        playlists: <LocalPlaylist>[
          LocalPlaylist(id: 'b', name: 'B', createdAt: 200),
          LocalPlaylist(id: 'a', name: 'A', createdAt: 200),
          LocalPlaylist(id: 'old', name: '旧', createdAt: 100),
          LocalPlaylist(id: 'b', name: '重复', createdAt: 300),
        ],
      );
      expect(
        collections.playlists.map((entry) => entry.id),
        <String>['b', 'a', 'old'],
      );
      expect(collections.playlists.first.name, 'B');
      expect(collections.playlistCount, 3);
      expect(
        () => collections.playlists.add(
          LocalPlaylist(id: 'x', name: 'X', createdAt: 0),
        ),
        throwsUnsupportedError,
      );
    });

    test('setLiked 未变化时返回自身，变化时追加到末尾', () {
      final collections = LocalCollections(provider: MusicProvider.siren);
      expect(identical(collections.setLiked('a', false), collections), isTrue);
      final liked = collections.setLiked('a', true);
      expect(liked.likedInOrder, <String>['a']);
      expect(identical(liked.setLiked('a', true), liked), isTrue);
      expect(liked.setLiked('a', false).likedInOrder, isEmpty);
      expect(identical(collections.setLiked('', true), collections), isTrue);
    });

    test('歌单增删改与曲目加入移除', () {
      final base = LocalCollections(provider: MusicProvider.siren);
      final created = base.upsertPlaylist(
        LocalPlaylist(id: 'p1', name: '通勤', createdAt: 10),
      );
      expect(created.playlistById('p1')?.name, '通勤');

      final renamed = created.renamePlaylist('p1', '夜间');
      expect(renamed.playlistById('p1')?.name, '夜间');
      expect(identical(created.renamePlaylist('missing', 'x'), created), isTrue);

      final withTrack = renamed.setTrackInPlaylist('p1', 't1', present: true);
      expect(withTrack.playlistById('p1')?.trackIds, <String>['t1']);
      expect(
        identical(withTrack.setTrackInPlaylist('p1', 't1', present: true), withTrack),
        isTrue,
      );
      final withoutTrack = withTrack.setTrackInPlaylist('p1', 't1', present: false);
      expect(withoutTrack.playlistById('p1')?.trackIds, isEmpty);
      expect(
        identical(withoutTrack.setTrackInPlaylist('missing', 't1', present: true), withoutTrack),
        isTrue,
      );

      expect(withTrack.removePlaylist('p1').playlistById('p1'), isNull);
      expect(identical(withTrack.removePlaylist('p1'), withTrack), isFalse);
      expect(identical(withTrack.removePlaylist('missing'), withTrack), isTrue);
    });

    test('toJson/tryParse 往返并丢弃损坏歌单', () {
      final collections = LocalCollections(
        provider: MusicProvider.siren,
        liked: const <String>['a', 'b'],
        playlists: <LocalPlaylist>[
          LocalPlaylist(id: 'p1', name: '通勤', createdAt: 10),
        ],
      );
      final parsed = LocalCollections.tryParse(collections.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.provider, MusicProvider.siren);
      expect(parsed.likedInOrder, <String>['a', 'b']);
      expect(parsed.playlistById('p1')?.name, '通勤');

      final withBroken = LocalCollections.tryParse(<String, Object?>{
        'version': 1,
        'provider': 'siren',
        'liked': <Object?>['a', '', 3],
        'playlists': <Object?>[
          <String, Object?>{'id': 'p1', 'name': '通勤', 'createdAt': 10},
          <String, Object?>{'id': '', 'name': '坏'},
          'x',
        ],
      });
      expect(withBroken!.likedInOrder, <String>['a']);
      expect(withBroken.playlistCount, 1);
    });

    test('版本或来源不匹配时拒绝', () {
      final json = LocalCollections(
        provider: MusicProvider.siren,
      ).toJson();
      expect(
        LocalCollections.tryParse(
          <String, Object?>{...json, 'version': 2},
        ),
        isNull,
      );
      expect(
        LocalCollections.tryParse(
          <String, Object?>{...json, 'provider': 'unknown' },
        ),
        isNull,
      );
      expect(
        LocalCollections.tryParse(
          json,
          expectedProvider: MusicProvider.qq,
        ),
        isNull,
      );
      expect(LocalCollections.tryParse(null), isNull);
    });
  });
}