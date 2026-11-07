import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/library/domain/library_capabilities.dart';

Account _account(
  MusicProvider provider, {
  String uid = 'u1',
  bool authenticated = true,
  Map<String, Object?> capabilities = const <String, Object?>{},
}) => Account(
  provider: provider,
  uid: uid,
  nickname: '测试用户',
  authenticated: authenticated,
  capabilities: capabilities,
);

Playlist _playlist({
  MusicProvider provider = MusicProvider.netease,
  String creatorId = 'u1',
  bool owned = false,
  bool special = false,
  Object? dirId,
}) => Playlist(
  provider: provider.wire,
  id: 'p1',
  title: '测试歌单',
  creatorId: creatorId,
  extra: <String, Object?>{
    'owned': owned,
    'special': special,
    if (dirId != null) 'dirId': dirId,
  },
);

void main() {
  group('LibraryCapabilities.forAccount', () {
    test('netease signed-in account grants all capabilities', () {
      final capabilities =
          LibraryCapabilities.forAccount(_account(MusicProvider.netease));

      expect(capabilities.canLike, isTrue);
      expect(capabilities.canViewPlaylists, isTrue);
      expect(capabilities.canViewCollectedAlbums, isTrue);
      expect(capabilities.canViewCollectedArtists, isTrue);
      expect(capabilities.canCreatePlaylist, isTrue);
      expect(capabilities.canRenamePlaylist, isTrue);
      expect(capabilities.canDeletePlaylist, isTrue);
      expect(capabilities.canUpdatePlaylistTracks, isTrue);
      expect(capabilities.isReadOnly, isFalse);
    });

    test('kugou is view-only and cannot edit playlists', () {
      final capabilities =
          LibraryCapabilities.forAccount(_account(MusicProvider.kugou));

      expect(capabilities.canLike, isFalse);
      expect(capabilities.canViewPlaylists, isTrue);
      expect(capabilities.canViewCollectedAlbums, isFalse);
      expect(capabilities.canViewCollectedArtists, isFalse);
      expect(capabilities.canCreatePlaylist, isFalse);
      expect(capabilities.canRenamePlaylist, isFalse);
      expect(capabilities.canDeletePlaylist, isFalse);
      expect(capabilities.canUpdatePlaylistTracks, isFalse);
      expect(capabilities.isReadOnly, isTrue);
      expect(capabilities.canEditPlaylist(_playlist()), isFalse);
    });

    test('qq empty capability map is permissive', () {
      final capabilities =
          LibraryCapabilities.forAccount(_account(MusicProvider.qq));

      expect(capabilities.canLike, isTrue);
      expect(capabilities.canCreatePlaylist, isTrue);
      expect(capabilities.canRenamePlaylist, isTrue);
      expect(capabilities.canDeletePlaylist, isTrue);
      expect(capabilities.canUpdatePlaylistTracks, isTrue);
    });

    test('qq partial capability map gates writes independently', () {
      final capabilities = LibraryCapabilities.forAccount(
        _account(
          MusicProvider.qq,
          capabilities: <String, Object?>{
            'mutations': <String, Object?>{
              'likeSong': true,
              'updatePlaylistTracks': false,
            },
            'playlistManagement': <String, Object?>{
              'createPlaylist': true,
              'renamePlaylist': false,
              'deletePlaylist': true,
            },
          },
        ),
      );

      expect(capabilities.canLike, isTrue);
      expect(capabilities.canCreatePlaylist, isTrue);
      expect(capabilities.canRenamePlaylist, isFalse);
      expect(capabilities.canDeletePlaylist, isTrue);
      expect(capabilities.canUpdatePlaylistTracks, isFalse);
      expect(capabilities.canViewPlaylists, isTrue);
    });

    test('siren local collections allow playlist editing without login', () {
      final capabilities = LibraryCapabilities.forAccount(
        _account(MusicProvider.siren, uid: '', authenticated: false),
      );

      expect(capabilities.canLike, isTrue);
      expect(capabilities.canCreatePlaylist, isTrue);
      expect(
        capabilities.canEditPlaylist(
          _playlist(
            provider: MusicProvider.siren,
            creatorId: 'siren-local',
          ),
        ),
        isTrue,
      );
      expect(
        capabilities.canEditPlaylist(
          _playlist(provider: MusicProvider.siren, creatorId: 'other'),
        ),
        isFalse,
      );
    });
  });

  group('canEditPlaylist', () {
    test('netease requires a signed-in owner and rejects special playlists', () {
      final capabilities =
          LibraryCapabilities.forAccount(_account(MusicProvider.netease));

      expect(capabilities.canEditPlaylist(_playlist()), isTrue);
      expect(
        capabilities.canEditPlaylist(_playlist(special: true)),
        isFalse,
      );
      expect(
        capabilities.canEditPlaylist(_playlist(creatorId: 'u2')),
        isFalse,
      );
      final guest =
          LibraryCapabilities.forAccount(_account(MusicProvider.netease, uid: ''));
      expect(guest.canEditPlaylist(_playlist(creatorId: '')), isFalse);
    });

    test('qq requires owned playlist with dirId in 1..199', () {
      final capabilities =
          LibraryCapabilities.forAccount(_account(MusicProvider.qq));

      expect(
        capabilities.canEditPlaylist(
          _playlist(provider: MusicProvider.qq, owned: true, dirId: '5'),
        ),
        isTrue,
      );
      expect(
        capabilities.canEditPlaylist(
          _playlist(provider: MusicProvider.qq, owned: true, dirId: 199),
        ),
        isTrue,
      );
      expect(
        capabilities.canEditPlaylist(
          _playlist(provider: MusicProvider.qq, owned: true, dirId: 200),
        ),
        isFalse,
      );
      expect(
        capabilities.canEditPlaylist(
          _playlist(provider: MusicProvider.qq, owned: false, dirId: 5),
        ),
        isFalse,
      );
    });
  });

  group('validatePlaylistName', () {
    test('uses 20 runes for qq and 100 runes for other providers', () {
      final qq = LibraryCapabilities.forAccount(_account(MusicProvider.qq));
      final netease =
          LibraryCapabilities.forAccount(_account(MusicProvider.netease));

      expect(qq.validatePlaylistName('   '), '请输入 1–20 字歌单名称');
      expect(qq.validatePlaylistName('a' * 20), isNull);
      expect(qq.validatePlaylistName('a' * 21), '请输入 1–20 字歌单名称');
      expect(netease.validatePlaylistName('a' * 100), isNull);
      expect(netease.validatePlaylistName('a' * 101), '请输入 1–100 字歌单名称');
      expect(netease.validatePlaylistName('🎵' * 100), isNull);
      expect(netease.validatePlaylistName('🎵' * 101), '请输入 1–100 字歌单名称');
    });

    test('trims surrounding whitespace before validating', () {
      final capabilities =
          LibraryCapabilities.forAccount(_account(MusicProvider.netease));

      expect(capabilities.validatePlaylistName('  歌单  '), isNull);
    });
  });
}
