import 'package:flutter/foundation.dart';
import 'package:rhine_music_database/domain/domain.dart';

import 'detail_sort.dart';

/// 歌曲详情的三个 tab。
enum DetailTab { overview, notes, history }

/// 歌手详情的两个 tab。
enum ArtistTab { songs, albums }

class DetailFact {
  const DetailFact(this.label, this.value);

  final String label;
  final String value;
}

/// 详情页需要的外部动作；由 M3/M4 的会话层注入，本模块不实现业务。
abstract class ContentDetailActions {
  const ContentDetailActions();

  Future<void> play(MediaItem item, {required bool replaceQueue}) async {}
  Future<void> playTrack(Track track, {required List<Track> queue}) async {}
  Future<void> setLiked(Track track, {required bool liked}) async {}
  Future<void> addToPlaylist(MediaItem item) async {}
  Future<void> addToQueue(MediaItem item) async {}
  Future<void> playNext(MediaItem item) async {}
  Future<void> openArtist(Artist artist) async {}
  Future<void> copyLink(MediaItem item) async {}
  Future<void> setSubscribed(MediaItem item, {required bool subscribed}) async {}
  Future<void> removeFromPlaylist(MediaItem item) async {}
  Future<void> renamePlaylist(MediaItem item) async {}
  Future<void> deletePlaylist(MediaItem item) async {}
}

/// 默认空实现：未接入会话层时页面仍可渲染、可浏览。
class NoopContentDetailActions extends ContentDetailActions {
  const NoopContentDetailActions();
}

class ContentDetailController extends ChangeNotifier {
  ContentDetailController({
    required this.item,
    List<Track> tracks = const <Track>[],
    List<Track> albumTracks = const <Track>[],
    List<Album> albums = const <Album>[],
    int? trackCount,
    int? albumTrackCount,
    this.qualityLabel = '',
    this.previewOnly = false,
    bool liked = false,
    bool? subscribed,
    bool canLike = true,
    this.canSubscribe = true,
    this.editablePlaylist = false,
    this.wikiLoading = false,
    bool directoryLoading = false,
    this.actions = const NoopContentDetailActions(),
    this.loadAllTracks,
    this.loadAllAlbumTracks,
    this.fetchMoreTracks,
    this.fetchMoreAlbums,
    bool albumsMore = false,
    List<Album> moreAlbums = const <Album>[],
  })  : _subscribed = subscribed,
        _canLike = canLike,
        _albumsMore = albumsMore,
        _directoryLoading = directoryLoading,
        _trackCount = trackCount,
        _albumTrackCount = albumTrackCount,
        _tracks = List<Track>.of(tracks),
        _albumTracks = List<Track>.of(albumTracks),
        _albums = List<Album>.of(albums),
        _moreAlbums = List<Album>.of(moreAlbums),
        _liked = liked;

  final MediaItem item;
  final ContentDetailActions actions;
  final String qualityLabel;
  final bool previewOnly;
  final bool canSubscribe;
  final bool editablePlaylist;
  final bool wikiLoading;
  final Future<List<Track>> Function()? loadAllTracks;
  final Future<List<Track>> Function()? loadAllAlbumTracks;
  final Future<List<Track>> Function(int offset)? fetchMoreTracks;
  final Future<List<Album>> Function(int offset)? fetchMoreAlbums;

  final bool _canLike;
  bool _albumsMore;
  final int? _trackCount;
  final int? _albumTrackCount;
  final List<Track> _tracks;
  final List<Track> _albumTracks;
  final List<Album> _albums;
  final List<Album> _moreAlbums;

  bool _liked;
  bool? _subscribed;
  DetailTab _tab = DetailTab.overview;
  ArtistTab _artistTab = ArtistTab.songs;
  DetailSortField _sortField = DetailSortField.none;
  bool _sortLoading = false;
  bool _loadingMore = false;
  String? _sortNotice;
  String? _status;
  String? _currentKey;
  bool _directoryLoading;
  bool _disposed = false;
  int _sortGeneration = 0;

  DetailTab get tab => _tab;
  ArtistTab get artistTab => _artistTab;
  DetailSortField get sortField => _sortField;
  bool get sortLoading => _sortLoading;
  bool get loadingMore => _loadingMore;
  String? get sortNotice => _sortNotice;
  String? get status => _status;
  String? get currentKey => _currentKey;
  bool get liked => _liked;
  bool? get subscribed => _subscribed;
  bool get directoryLoading => _directoryLoading;
  bool get isSong => item.kind == MediaKind.song;
  bool get canLike => _canLike && isSong;
  bool get isArtist => item.kind == MediaKind.artist;
  bool get canSort => item.kind == MediaKind.playlist || isSong;

  int get totalTracks => _trackCount ?? item.trackCount;
  int get albumTotal => _albumTrackCount ?? _albumTracks.length;
  bool get hasMoreTracks => !isSong && totalTracks > _tracks.length;
  bool get hasMoreAlbums =>
      _moreAlbums.isNotEmpty || (_albumsMore && fetchMoreAlbums != null);

  List<Track> get tracks => sortTracks(_tracks, _sortField);
  List<Track> get albumTracks => sortTracks(_albumTracks, _sortField);
  List<Album> get albums => List<Album>.unmodifiable(_albums);

  String get description => item.description.trim().isEmpty ? '暂无简介' : item.description;

  String get songOverview {
    if (item.wiki.trim().isNotEmpty) {
      return item.wiki;
    }
    return wikiLoading ? '正在读取歌曲百科…' : '暂无歌曲百科';
  }

  String get songNotes {
    final album = item.album.trim().isEmpty ? '暂无' : item.album;
    final artist = item.artistsLabel.trim().isEmpty ? '暂无' : item.artistsLabel;
    final date = item.date.trim().isEmpty ? '暂无' : item.date;
    final introduction =
        item.description.trim().isEmpty ? '暂无专辑介绍' : item.description;
    return '专辑：$album\n歌手：$artist\n发行日期：$date\n$introduction';
  }

  String get releaseLabel => item.date.trim().isEmpty ? '暂无' : item.date;
  String get albumLabel => item.album.trim().isEmpty ? '暂无' : item.album;

  String get archiveLabel {
    final prefix = switch (item.provider) {
      'qq' => 'QQ MID / ',
      'kugou' => 'KUGOU ID / ',
      'netease' => 'NETEASE ID / ',
      _ => '',
    };
    return prefix + item.id;
  }

  List<DetailFact> get facts => <DetailFact>[
        DetailFact('RELEASE / 发行日期', releaseLabel),
        DetailFact('FORMAT / 收录', '$totalTracks TRACKS / 曲目'),
      ];

  String get historyTabLabel =>
      albumTotal > 0 ? '同专辑曲目 · $albumTotal 首' : '同专辑曲目';

  String get subscribeSubject => switch (item.kind) {
        MediaKind.artist => '歌手',
        MediaKind.playlist => '歌单',
        _ => '专辑',
      };

  String get subscribeLabel {
    if (_subscribed == true) {
      return '✓ 已收藏$subscribeSubject';
    }
    return '＋ 收藏$subscribeSubject';
  }

  void setTab(DetailTab tab) {
    if (_tab == tab) {
      return;
    }
    _tab = tab;
    notifyListeners();
  }

  void setArtistTab(ArtistTab tab) {
    if (_artistTab == tab) {
      return;
    }
    _artistTab = tab;
    notifyListeners();
  }

  void setDirectoryLoading(bool value) {
    if (_directoryLoading == value) {
      return;
    }
    _directoryLoading = value;
    notifyListeners();
  }

  Future<void> setSort(DetailSortField field) async {
    _sortField = field;
    final generation = ++_sortGeneration;
    _sortLoading = false;
    notifyListeners();
    if (field == DetailSortField.none) {
      return;
    }
    final loader = isSong ? loadAllAlbumTracks : loadAllTracks;
    final complete = isSong ? _albumTracks.length >= albumTotal : !hasMoreTracks;
    if (loader == null || complete) {
      return;
    }
    _sortLoading = true;
    notifyListeners();
    try {
      final loaded = await loader();
      if (generation != _sortGeneration || _disposed) {
        return;
      }
      if (isSong) {
        _albumTracks
          ..clear()
          ..addAll(_dedupe(loaded));
      } else {
        _tracks
          ..clear()
          ..addAll(_dedupe(loaded));
      }
      _sortNotice = null;
    } catch (_) {
      _sortNotice = '未能补齐曲目，当前仅排序已载入内容，可加载更多后重试';
    } finally {
      if (generation == _sortGeneration) {
        _sortLoading = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreTracks() async {
    final loader = fetchMoreTracks;
    if (loader == null || _loadingMore || !hasMoreTracks) {
      return;
    }
    _loadingMore = true;
    notifyListeners();
    try {
      final more = await loader(_tracks.length);
      _tracks
        ..clear()
        ..addAll(_dedupe(<Track>[..._tracks, ...more]));
    } catch (error) {
      _status = _message('加载曲目失败', error);
    } finally {
      _loadingMore = false;
      notifyListeners();
    }
  }

  Future<void> loadMoreAlbums() async {
    if (_moreAlbums.isNotEmpty) {
      _albums.addAll(_moreAlbums);
      _moreAlbums.clear();
      _albumsMore = _albumsMore && fetchMoreAlbums != null;
      notifyListeners();
      return;
    }
    final loader = fetchMoreAlbums;
    if (loader == null || _directoryLoading || !_albumsMore) {
      return;
    }
    _directoryLoading = true;
    notifyListeners();
    try {
      final more = await loader(_albums.length);
      final keys = _albums.map((entry) => entry.key).toSet();
      final added = more.where((entry) => keys.add(entry.key)).toList();
      _albums.addAll(added);
      _albumsMore = added.isNotEmpty;
    } catch (error) {
      _status = _message('加载专辑失败', error);
    } finally {
      _directoryLoading = false;
      notifyListeners();
    }
  }

  Future<void> playAll({bool replaceQueue = true}) async {
    try {
      await actions.play(item, replaceQueue: replaceQueue);
    } catch (error) {
      _status = _message('播放失败', error);
      notifyListeners();
    }
  }

  Future<void> openTrack(Track track, {List<Track>? queue}) async {
    final previous = _currentKey;
    _currentKey = track.key;
    notifyListeners();
    try {
      await actions.playTrack(track, queue: queue ?? tracks);
    } catch (error) {
      _currentKey = previous;
      _status = _message('播放失败', error);
      notifyListeners();
    }
  }

  Future<void> toggleLike() async {
    final current = item;
    final track = current is Track ? current : null;
    if (track == null || !canLike) {
      return;
    }
    final next = !_liked;
    _liked = next;
    notifyListeners();
    try {
      await actions.setLiked(track, liked: next);
    } catch (error) {
      _liked = !next;
      _status = _message('喜欢失败', error);
      notifyListeners();
    }
  }

  Future<void> toggleSubscribe() async {
    if (!canSubscribe) {
      return;
    }
    final next = !(_subscribed ?? false);
    final previous = _subscribed;
    _subscribed = next;
    notifyListeners();
    try {
      await actions.setSubscribed(item, subscribed: next);
    } catch (error) {
      _subscribed = previous;
      _status = _message('收藏失败', error);
      notifyListeners();
    }
  }

  Future<void> addToPlaylist() => _run('加入歌单失败', () => actions.addToPlaylist(item));
  Future<void> addToQueue() => _run('加入队列失败', () => actions.addToQueue(item));
  Future<void> playNext() => _run('下一首播放失败', () => actions.playNext(item));
  Future<void> copyLink() => _run('复制失败', () => actions.copyLink(item));
  Future<void> removeFromPlaylist() =>
      _run('移除失败', () => actions.removeFromPlaylist(item));
  Future<void> renamePlaylist() => _run('修改失败', () => actions.renamePlaylist(item));
  Future<void> deletePlaylist() => _run('删除失败', () => actions.deletePlaylist(item));

  Future<void> openArtist() async {
    final artist = item.artists.isNotEmpty
        ? item.artists.first
        : Artist(id: item.creatorId, name: item.artistsLabel);
    if (artist.name.isEmpty) {
      return;
    }
    await _run('打开歌手失败', () => actions.openArtist(artist));
  }

  void acknowledgeStatus() {
    if (_status == null) {
      return;
    }
    _status = null;
    notifyListeners();
  }

  void clearSortNotice() {
    if (_sortNotice == null) {
      return;
    }
    _sortNotice = null;
    notifyListeners();
  }

  Future<void> _run(String fallback, Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      _status = _message(fallback, error);
      notifyListeners();
    }
  }

  String _message(String prefix, Object error) {
    if (error is MusicFailure && error.message.isNotEmpty) {
      return prefix + '：' + error.message;
    }
    return prefix;
  }

  @override
  void notifyListeners() {
    if (_disposed) {
      return;
    }
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  List<Track> _dedupe(List<Track> source) {
    final keys = <String>{};
    return <Track>[
      for (final track in source)
        if (keys.add(track.key)) track,
    ];
  }
}