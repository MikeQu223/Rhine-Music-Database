import '../../../core/json.dart';
import '../../../domain/models/account.dart';
import '../../../domain/models/library_item.dart';
import '../../../domain/provider.dart';
import 'library_limits.dart';

/// 各平台在资料库内允许执行的读/写操作；与 Qt MusicMutation::canMutate 对齐。
class LibraryCapabilities {
  const LibraryCapabilities({
    this.provider = MusicProvider.netease,
    this.uid = '',
    this.isSignedIn = false,
    this.canLike = false,
    this.canViewPlaylists = false,
    this.canViewCollectedAlbums = false,
    this.canViewCollectedArtists = false,
    this.canCreatePlaylist = false,
    this.canRenamePlaylist = false,
    this.canDeletePlaylist = false,
    this.canUpdatePlaylistTracks = false,
  });

  static const LibraryCapabilities none = LibraryCapabilities();

  /// 账号能力快照；QQ 的空能力表按 Qt 语义视为全部开放。
  factory LibraryCapabilities.forAccount(Account account) {
    switch (account.provider) {
      case MusicProvider.netease:
        return LibraryCapabilities(
          provider: account.provider,
          uid: account.uid,
          isSignedIn: account.isSignedIn,
          canLike: true,
          canViewPlaylists: true,
          canViewCollectedAlbums: true,
          canViewCollectedArtists: true,
          canCreatePlaylist: true,
          canRenamePlaylist: true,
          canDeletePlaylist: true,
          canUpdatePlaylistTracks: true,
        );
      case MusicProvider.qq:
        final permissive = account.capabilities.isEmpty;
        bool allows(String group, String key) =>
            permissive ||
            asBool(asJsonMap(account.capabilities[group])?[key]);
        return LibraryCapabilities(
          provider: account.provider,
          uid: account.uid,
          isSignedIn: account.isSignedIn,
          canLike: allows('mutations', 'likeSong'),
          canViewPlaylists: true,
          canViewCollectedAlbums: true,
          canViewCollectedArtists: false,
          canCreatePlaylist:
              allows('playlistManagement', 'createPlaylist'),
          canRenamePlaylist:
              allows('playlistManagement', 'renamePlaylist'),
          canDeletePlaylist:
              allows('playlistManagement', 'deletePlaylist'),
          canUpdatePlaylistTracks:
              allows('mutations', 'updatePlaylistTracks'),
        );
      case MusicProvider.kugou:
        return LibraryCapabilities(
          provider: account.provider,
          uid: account.uid,
          isSignedIn: account.isSignedIn,
          canViewPlaylists: true,
          canViewCollectedAlbums: false,
          canViewCollectedArtists: false,
        );
      case MusicProvider.siren:
        // 塞壬使用本地收藏夹，不要求账号体系；写权限由本地集合承载。
        return LibraryCapabilities(
          provider: account.provider,
          uid: account.uid,
          isSignedIn: account.isSignedIn,
          canLike: true,
          canViewPlaylists: true,
          canCreatePlaylist: true,
          canRenamePlaylist: true,
          canDeletePlaylist: true,
          canUpdatePlaylistTracks: true,
        );
      case MusicProvider.local:
        return const LibraryCapabilities(provider: MusicProvider.local);
    }
  }

  final MusicProvider provider;
  final String uid;
  final bool isSignedIn;
  final bool canLike;
  final bool canViewPlaylists;
  final bool canViewCollectedAlbums;
  final bool canViewCollectedArtists;
  final bool canCreatePlaylist;
  final bool canRenamePlaylist;
  final bool canDeletePlaylist;
  final bool canUpdatePlaylistTracks;

  bool get isReadOnly =>
      !canLike &&
      !canCreatePlaylist &&
      !canRenamePlaylist &&
      !canDeletePlaylist &&
      !canUpdatePlaylistTracks;

  /// 只判断歌单归属与平台写权限，不含“是否登录”的通用文案。
  bool canEditPlaylist(Playlist playlist) {
    if (playlist.special) {
      return false;
    }
    if (provider == MusicProvider.siren) {
      return playlist.creatorId == localCollectionsCreatorId(provider);
    }
    if (!isSignedIn || uid.isEmpty || playlist.creatorId != uid) {
      return false;
    }
    final hasEditCapability =
        canRenamePlaylist || canDeletePlaylist || canUpdatePlaylistTracks;
    if (!hasEditCapability) {
      return false;
    }
    switch (provider) {
      case MusicProvider.netease:
        return true;
      case MusicProvider.qq:
        final rawDirId = playlist.extra['dirId'];
        final dirId = rawDirId is int
            ? rawDirId
            : int.tryParse(asString(rawDirId));
        return playlist.owned &&
            dirId != null &&
            dirId >= 1 &&
            dirId <= 199;
      case MusicProvider.kugou:
      case MusicProvider.local:
      case MusicProvider.siren:
        return false;
    }
  }

  String? validatePlaylistName(String raw) {
    final name = normalizePlaylistName(raw);
    final limit = playlistNameLimit(provider);
    if (name.isEmpty || name.runes.length > limit) {
      return '请输入 1–$limit 字歌单名称';
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is LibraryCapabilities &&
      other.provider == provider &&
      other.uid == uid &&
      other.isSignedIn == isSignedIn &&
      other.canLike == canLike &&
      other.canViewPlaylists == canViewPlaylists &&
      other.canViewCollectedAlbums == canViewCollectedAlbums &&
      other.canViewCollectedArtists == canViewCollectedArtists &&
      other.canCreatePlaylist == canCreatePlaylist &&
      other.canRenamePlaylist == canRenamePlaylist &&
      other.canDeletePlaylist == canDeletePlaylist &&
      other.canUpdatePlaylistTracks == canUpdatePlaylistTracks;

  @override
  int get hashCode => Object.hash(
    provider,
    uid,
    isSignedIn,
    canLike,
    canViewPlaylists,
    canViewCollectedAlbums,
    canViewCollectedArtists,
    canCreatePlaylist,
    canRenamePlaylist,
    canDeletePlaylist,
    canUpdatePlaylistTracks,
  );
}
