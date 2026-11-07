/// 个人库的唯一状态源；UI 只读，写意图交给 LibraryController。
library;

import '../../../domain/models/library_item.dart';
import '../../../domain/provider.dart';
import 'library_limits.dart';
import 'library_page.dart';
import 'library_sorting.dart';

enum LibrarySection {
  liked('喜欢的歌曲'),
  myPlaylists('我的歌单'),
  collectedPlaylists('收藏歌单'),
  albums('收藏专辑'),
  artists('收藏歌手'),
  playlistTracks('歌单曲目');

  const LibrarySection(this.label);

  final String label;
}

const Object _unsetLibrary = Object();

class LibraryState {
  const LibraryState({
    this.provider = MusicProvider.netease,
    this.uid = '',
    this.section = LibrarySection.liked,
    this.pages = const <LibrarySection, LibraryPage<MediaItem>>{},
    this.likedStates = const <String, bool>{},
    this.openPlaylist,
    this.sort = LibrarySort.none,
    this.group = LibraryGroup.none,
    this.loading = false,
    this.loadingMore = false,
    this.busy = false,
    this.error = '',
    this.status = '',
  });

  final MusicProvider provider;
  final String uid;
  final LibrarySection section;
  final Map<LibrarySection, LibraryPage<MediaItem>> pages;

  /// 红心单一状态源：key -> 是否为喜欢；未出现表示未知，绝不能默认 false。
  final Map<String, bool> likedStates;
  final Playlist? openPlaylist;
  final LibrarySort sort;
  final LibraryGroup group;
  final bool loading;
  final bool loadingMore;
  final bool busy;
  final String error;
  final String status;

  bool get isSignedIn => uid.isNotEmpty;

  LibraryPage<MediaItem> pageOf(LibrarySection section) {
    final key = section == LibrarySection.collectedPlaylists
        ? LibrarySection.myPlaylists
        : section;
    return pages[key] ?? const LibraryPage<MediaItem>();
  }

  LibraryPage<MediaItem> get currentPage => pageOf(section);

  List<Track> get likedTracks =>
      pageOf(LibrarySection.liked).items.whereType<Track>().toList(
            growable: false,
          );

  List<Playlist> get playlists =>
      pageOf(LibrarySection.myPlaylists).items.whereType<Playlist>().toList(
            growable: false,
          );

  bool _isMine(Playlist playlist) {
    if (provider == MusicProvider.siren &&
        playlist.creatorId == localCollectionsCreatorId(provider)) {
      return true;
    }
    return playlist.owned || (uid.isNotEmpty && playlist.creatorId == uid);
  }

  List<Playlist> get myPlaylists =>
      playlists.where(_isMine).toList(growable: false);

  List<Playlist> get collectedPlaylists =>
      playlists.where((playlist) => !_isMine(playlist)).toList(growable: false);

  List<Album> get albums =>
      pageOf(LibrarySection.albums).items.whereType<Album>().toList(
            growable: false,
          );

  List<ArtistItem> get artists =>
      pageOf(LibrarySection.artists).items.whereType<ArtistItem>().toList(
            growable: false,
          );

  List<Track> get playlistTracks =>
      pageOf(LibrarySection.playlistTracks).items.whereType<Track>().toList(
            growable: false,
          );

  List<Track> get visibleLikedTracks => sortTracks(likedTracks, sort);

  List<Track> get visiblePlaylistTracks => sortTracks(playlistTracks, sort);

  /// 未知返回 null；已完整加载且不在喜欢列表时才返回 false。
  bool? likedStatus(Track track) {
    final known = likedStates[track.key];
    if (known != null) {
      return known;
    }
    final page = pageOf(LibrarySection.liked);
    if (page.items.any((item) => item.key == track.key)) {
      return true;
    }
    if (page.loaded && !page.more) {
      return false;
    }
    return null;
  }

  bool get canLoadMore =>
      currentPage.more && !loading && !loadingMore && error.isEmpty;

  LibraryState copyWith({
    MusicProvider? provider,
    String? uid,
    LibrarySection? section,
    Map<LibrarySection, LibraryPage<MediaItem>>? pages,
    Map<String, bool>? likedStates,
    Object? openPlaylist = _unsetLibrary,
    LibrarySort? sort,
    LibraryGroup? group,
    bool? loading,
    bool? loadingMore,
    bool? busy,
    Object? error = _unsetLibrary,
    String? status,
  }) =>
      LibraryState(
        provider: provider ?? this.provider,
        uid: uid ?? this.uid,
        section: section ?? this.section,
        pages: pages ?? this.pages,
        likedStates: likedStates ?? this.likedStates,
        openPlaylist: identical(openPlaylist, _unsetLibrary)
            ? this.openPlaylist
            : openPlaylist as Playlist?,
        sort: sort ?? this.sort,
        group: group ?? this.group,
        loading: loading ?? this.loading,
        loadingMore: loadingMore ?? this.loadingMore,
        busy: busy ?? this.busy,
        error: identical(error, _unsetLibrary)
            ? this.error
            : (error as String? ?? ''),
        status: status ?? this.status,
      );
}
