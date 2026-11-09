/// 个人库控制器：分页、红心单一状态源、歌单 CRUD 的乐观更新与失败回滚。
library;

import 'package:flutter/foundation.dart';

import '../../../domain/models/account.dart';
import '../../../domain/models/library_item.dart';
import '../../../domain/models/page_result.dart';
import '../../../domain/music_failure.dart';
import '../../../domain/provider.dart';
import '../domain/library_capabilities.dart';
import '../domain/library_gateway.dart';
import '../domain/library_limits.dart';
import '../domain/library_page.dart';
import '../domain/library_sorting.dart';
import '../domain/library_state.dart';

class LibraryController extends ChangeNotifier {
  LibraryController({
    required LibraryGateway gateway,
    required Account account,
    this.autoFillTarget = 20,
    this.maxAutoFillPages = 5,
    this.onAuthExpired,
  })  : _gateway = gateway,
        _account = account,
        _state = LibraryState(provider: account.provider, uid: account.uid);

  final LibraryGateway _gateway;
  final int autoFillTarget;
  final int maxAutoFillPages;
  final void Function()? onAuthExpired;

  Account _account;
  LibraryState _state;
  int _generation = 0;
  int _writeScope = 0;
  bool _initialized = false;
  bool _disposed = false;

  Account get account => _account;

  LibraryState get state => _state;

  LibraryCapabilities get capabilities =>
      LibraryCapabilities.forAccount(_account);

  bool get isInitialized => _initialized;

  bool get canLoadMore => _state.canLoadMore;

  Future<void> initialize() async {
    if (_initialized || _disposed) {
      return;
    }
    _initialized = true;
    if (!_guardLibrary()) {
      return;
    }
    await _loadSection(LibrarySection.liked, reset: true);
  }

  Future<void> selectSection(LibrarySection section) async {
    if (_disposed) {
      return;
    }
    if (section == LibrarySection.playlistTracks &&
        _state.openPlaylist == null) {
      return;
    }
    if (section == _state.section && _state.pageOf(section).loaded) {
      return;
    }
    _generation++;
    _state = _state.copyWith(
      section: section,
      loading: false,
      loadingMore: false,
      error: '',
    );
    notifyListeners();
    if (!_guardLibrary()) {
      return;
    }
    if (_state.pageOf(section).loaded) {
      return;
    }
    await _loadSection(section, reset: true);
  }

  Future<void> refresh() async {
    if (_disposed || !_guardLibrary()) {
      return;
    }
    await _loadSection(_state.section, reset: true);
  }

  Future<void> loadMore() async {
    if (_disposed) {
      return;
    }
    final section = _state.section;
    if (!_state.canLoadMore) {
      return;
    }
    await _loadMoreSection(section);
  }

  Future<void> retry() async {
    if (_disposed || _state.error.isEmpty) {
      return;
    }
    final section = _state.section;
    final page = _state.pageOf(section);
    if (page.items.isEmpty) {
      await _loadSection(section, reset: true);
    } else {
      await _loadMoreSection(section);
    }
  }

  Future<void> openPlaylist(Playlist playlist) async {
    if (_disposed) {
      return;
    }
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    pages[LibrarySection.playlistTracks] = const LibraryPage<MediaItem>();
    _state = _state.copyWith(
      section: LibrarySection.playlistTracks,
      openPlaylist: playlist,
      pages: Map.unmodifiable(pages),
      loading: false,
      loadingMore: false,
      error: '',
    );
    notifyListeners();
    if (!_guardLibrary()) {
      return;
    }
    await _loadSection(LibrarySection.playlistTracks, reset: true);
  }

  void closePlaylist() {
    if (_disposed) {
      return;
    }
    _state = _state.copyWith(
      section: LibrarySection.myPlaylists,
      openPlaylist: null,
      loading: false,
      loadingMore: false,
      error: '',
    );
    notifyListeners();
  }

  void setSort(LibrarySort sort) {
    if (_disposed || _state.sort == sort) {
      return;
    }
    _state = _state.copyWith(sort: sort);
    notifyListeners();
  }

  void setGroup(LibraryGroup group) {
    if (_disposed || _state.group == group) {
      return;
    }
    _state = _state.copyWith(group: group);
    notifyListeners();
  }

  bool get _needsLogin =>
      !_account.isSignedIn && _account.provider != MusicProvider.siren;

  Future<bool> like(Track track) async {
    if (_disposed || _needsLogin) {
      _status('请先登录');
      return false;
    }
    if (!capabilities.canLike) {
      _status('当前平台不支持红心');
      return false;
    }
    if (_state.busy) {
      return false;
    }

    final writeScope = _writeScope;
    final writeUid = _account.uid;
    final before = _state.likedStatus(track) ?? false;
    final next = !before;
    final previousMap = _state.likedStates;
    final previousPage = _state.pageOf(LibrarySection.liked);
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    pages[LibrarySection.liked] =
        _toggledLikedPage(previousPage, track, next);
    _state = _state.copyWith(
      pages: Map.unmodifiable(pages),
      likedStates: Map.unmodifiable(<String, bool>{
        ...previousMap,
        track.key: next,
      }),
      busy: true,
      error: '',
      status: '正在同步红心…',
    );
    notifyListeners();

    try {
      final authoritative = await _gateway.setLiked(_account, track, next);
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      final syncedPages =
          Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
      if (authoritative != next) {
        syncedPages[LibrarySection.liked] = previousPage;
      }
      _state = _state.copyWith(
        pages: Map.unmodifiable(syncedPages),
        likedStates: Map.unmodifiable(<String, bool>{
          ..._state.likedStates,
          track.key: authoritative,
        }),
        busy: false,
        status: authoritative ? '已加入喜欢' : '已取消喜欢',
      );
      notifyListeners();
      return true;
    } catch (error) {
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      final restoredPages =
          Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
      restoredPages[LibrarySection.liked] = previousPage;
      _state = _state.copyWith(
        pages: Map.unmodifiable(restoredPages),
        likedStates: previousMap,
        busy: false,
        error: '红心操作失败：' + _messageOf(error),
        status: '红心操作失败，已回滚',
      );
      notifyListeners();
      return false;
    }
  }

  Future<bool> createPlaylist(String rawName) async {
    if (_disposed) {
      return false;
    }
    if (_needsLogin) {
      _status('请先登录');
      return false;
    }
    if (!capabilities.canCreatePlaylist) {
      _status('当前平台不支持创建歌单');
      return false;
    }
    final validation = capabilities.validatePlaylistName(rawName);
    if (validation != null) {
      _status(validation);
      return false;
    }
    if (_state.busy) {
      return false;
    }

    final writeScope = _writeScope;
    final writeUid = _account.uid;
    _state = _state.copyWith(busy: true, error: '');
    notifyListeners();
    try {
      final created =
          await _gateway.createPlaylist(_account, rawName.trim());
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      final creatorId = _account.provider == MusicProvider.siren
          ? localCollectionsCreatorId(_account.provider)
          : _account.uid;
      final normalized = created.creatorId.isEmpty
          ? Playlist.fromItem(created.copyWith(creatorId: creatorId))
          : created;
      _insertMyPlaylist(normalized);
      _state = _state.copyWith(
        busy: false,
        status: '已创建歌单：' + normalized.title,
      );
      notifyListeners();
      return true;
    } catch (error) {
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      _state = _state.copyWith(
        busy: false,
        error: '创建歌单失败：' + _messageOf(error),
        status: '创建歌单失败，未写入本地',
      );
      notifyListeners();
      return false;
    }
  }

  Future<bool> renamePlaylist(Playlist playlist, String rawName) async {
    if (_disposed) {
      return false;
    }
    if (!capabilities.canEditPlaylist(playlist)) {
      _status('只能修改自己创建的歌单');
      return false;
    }
    final validation = capabilities.validatePlaylistName(rawName);
    if (validation != null) {
      _status(validation);
      return false;
    }
    if (_state.busy) {
      return false;
    }

    final name = rawName.trim();
    final writeScope = _writeScope;
    final writeUid = _account.uid;
    final previousPage = _state.pageOf(LibrarySection.myPlaylists);
    final previousOpen = _state.openPlaylist;
    _renameLocal(playlist, name);
    _state = _state.copyWith(busy: true, error: '');
    notifyListeners();

    try {
      final renamed = await _gateway.renamePlaylist(_account, playlist, name);
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      _renameLocal(playlist, renamed.title);
      _state = _state.copyWith(
        busy: false,
        status: '歌单已改名为：' + renamed.title,
      );
      notifyListeners();
      return true;
    } catch (error) {
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      final restored =
          Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
      restored[LibrarySection.myPlaylists] = previousPage;
      _state = _state.copyWith(
        pages: Map.unmodifiable(restored),
        openPlaylist: previousOpen,
        busy: false,
        error: '歌单改名失败：' + _messageOf(error),
        status: '歌单改名失败，已回滚',
      );
      notifyListeners();
      return false;
    }
  }

  Future<bool> deletePlaylist(Playlist playlist) async {
    if (_disposed) {
      return false;
    }
    if (!capabilities.canEditPlaylist(playlist)) {
      _status('只能删除自己创建的歌单');
      return false;
    }
    if (_state.busy) {
      return false;
    }

    final writeScope = _writeScope;
    final writeUid = _account.uid;
    final previousSection = _state.section;
    final previousPage = _state.pageOf(LibrarySection.myPlaylists);
    final previousOpen = _state.openPlaylist;
    _removePlaylistLocal(playlist);
    _state = _state.copyWith(busy: true, error: '');
    notifyListeners();

    try {
      await _gateway.deletePlaylist(_account, playlist);
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(
        _state.pages,
      );
      pages[LibrarySection.playlistTracks] = const LibraryPage<MediaItem>();
      _state = _state.copyWith(
        section: previousSection == LibrarySection.playlistTracks
            ? LibrarySection.myPlaylists
            : previousSection,
        pages: Map.unmodifiable(pages),
        openPlaylist: null,
        busy: false,
        status: '歌单已删除',
      );
      notifyListeners();
      return true;
    } catch (error) {
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      final restored =
          Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
      restored[LibrarySection.myPlaylists] = previousPage;
      _state = _state.copyWith(
        section: previousSection,
        pages: Map.unmodifiable(restored),
        openPlaylist: previousOpen,
        busy: false,
        error: '删除歌单失败：' + _messageOf(error),
        status: '删除歌单失败，已回滚',
      );
      notifyListeners();
      return false;
    }
  }

  Future<bool> addTrack(Playlist playlist, Track track) async {
    if (_disposed || !track.isSong) {
      return false;
    }
    if (!capabilities.canEditPlaylist(playlist)) {
      _status('只能修改自己创建的歌单');
      return false;
    }
    if (_state.busy) {
      return false;
    }

    final writeScope = _writeScope;
    final writeUid = _account.uid;
    final previousPage = _state.pageOf(LibrarySection.myPlaylists);
    final previousTracks = _state.pageOf(LibrarySection.playlistTracks);
    final previousOpen = _state.openPlaylist;
    _changeTrackCount(playlist, 1);
    _addTrackToOpenPlaylist(playlist, track);
    _state = _state.copyWith(busy: true, error: '');
    notifyListeners();

    try {
      await _gateway.addTrack(_account, playlist, track);
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      _state = _state.copyWith(
        busy: false,
        status: '已添加到歌单：' + playlist.title,
      );
      notifyListeners();
      return true;
    } catch (error) {
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      _restorePlaylistPages(previousPage, previousTracks, previousOpen);
      _state = _state.copyWith(
        busy: false,
        error: '添加歌曲失败：' + _messageOf(error),
        status: '添加歌曲失败，已回滚',
      );
      notifyListeners();
      return false;
    }
  }

  Future<bool> removeTrack(Playlist playlist, Track track) async {
    if (_disposed || !track.isSong) {
      return false;
    }
    if (!capabilities.canEditPlaylist(playlist)) {
      _status('只能修改自己创建的歌单');
      return false;
    }
    if (_state.busy) {
      return false;
    }

    final writeScope = _writeScope;
    final writeUid = _account.uid;
    final previousPage = _state.pageOf(LibrarySection.myPlaylists);
    final previousTracks = _state.pageOf(LibrarySection.playlistTracks);
    final previousOpen = _state.openPlaylist;
    _changeTrackCount(playlist, -1);
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    final openTracks = pages[LibrarySection.playlistTracks];
    if (openTracks != null) {
      final items = openTracks.items
          .where((item) => item.key != track.key)
          .toList(growable: false);
      pages[LibrarySection.playlistTracks] = openTracks.copyWith(
        items: List.unmodifiable(items),
        total: openTracks.total > 0 ? openTracks.total - 1 : 0,
      );
    }
    _state = _state.copyWith(
      pages: Map.unmodifiable(pages),
      busy: true,
      error: '',
    );
    notifyListeners();

    try {
      await _gateway.removeTrack(_account, playlist, track);
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      _state = _state.copyWith(busy: false, status: '已从歌单移除');
      notifyListeners();
      return true;
    } catch (error) {
      if (_disposed ||
          writeScope != _writeScope ||
          writeUid != _account.uid) {
        return false;
      }
      _restorePlaylistPages(previousPage, previousTracks, previousOpen);
      _state = _state.copyWith(
        busy: false,
        error: '移除歌曲失败：' + _messageOf(error),
        status: '移除歌曲失败，已回滚',
      );
      notifyListeners();
      return false;
    }
  }

  Future<void> updateAccount(Account account) async {
    if (_disposed) {
      return;
    }
    final changedScope = _account.provider != account.provider ||
        _account.uid != account.uid;
    _account = account;
    if (!changedScope) {
      notifyListeners();
      return;
    }
    _writeScope++;
    _generation++;
    _initialized = false;
    _state = LibraryState(provider: account.provider, uid: account.uid);
    notifyListeners();
    if (account.isSignedIn || account.provider == MusicProvider.siren) {
      _initialized = true;
      await _loadSection(LibrarySection.liked, reset: true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _writeScope++;
    super.dispose();
  }

  bool _guardLibrary() {
    if (_needsLogin) {
      _status('请先登录后查看个人库');
      return false;
    }
    if (!_account.provider.isOnline) {
      _status('当前平台不提供在线个人库');
      return false;
    }
    return true;
  }

  Future<void> _loadSection(
    LibrarySection section, {
    required bool reset,
  }) async {
    if (_disposed || !_guardLibrary()) {
      return;
    }
    final storage = _storageSection(section);
    if (section == LibrarySection.playlistTracks &&
        _state.openPlaylist == null) {
      _status('请先打开歌单');
      return;
    }
    if (!_supportsSection(section)) {
      return;
    }

    final offset = reset ? 0 : _state.pageOf(storage).cursor;
    final token = ++_generation;
    _state = _state.copyWith(
      loading: reset,
      loadingMore: false,
      error: '',
    );
    notifyListeners();

    try {
      final page = await _fetchPage(section, offset);
      if (!_isCurrent(token)) {
        return;
      }
      _applyPage(storage, page, offset: offset, reset: reset);
      notifyListeners();
      await _ensureFilled(section);
    } catch (error) {
      if (!_isCurrent(token)) {
        return;
      }
      _handleFailure(error);
    }
  }

  Future<bool> _loadMoreSection(LibrarySection section) async {
    if (_disposed) {
      return false;
    }
    final storage = _storageSection(section);
    final page = _state.pageOf(storage);
    if (!page.loaded ||
        !page.more ||
        _state.loading ||
        _state.loadingMore ||
        _state.busy) {
      return false;
    }
    final token = ++_generation;
    _state = _state.copyWith(loadingMore: true, error: '');
    notifyListeners();

    try {
      final next = await _fetchPage(section, page.cursor);
      if (!_isCurrent(token)) {
        return false;
      }
      _applyPage(storage, next, offset: page.cursor, reset: false);
      notifyListeners();
      return true;
    } catch (error) {
      if (!_isCurrent(token)) {
        return false;
      }
      _handleFailure(error);
      return false;
    }
  }

  Future<void> _ensureFilled(LibrarySection section) async {
    if (autoFillTarget <= 0 || _disposed) {
      return;
    }
    var filled = 0;
    while (filled < maxAutoFillPages) {
      final page = _state.pageOf(_storageSection(section));
      if (_state.section != section ||
          page.items.length >= autoFillTarget ||
          !page.more) {
        break;
      }
      final loaded = await _loadMoreSection(section);
      if (!loaded) {
        break;
      }
      filled++;
    }
  }

  Future<PageResult<MediaItem>> _fetchPage(
    LibrarySection section,
    int offset,
  ) async {
    switch (section) {
      case LibrarySection.liked:
        return _gateway.likedTracks(_account, offset: offset);
      case LibrarySection.myPlaylists:
      case LibrarySection.collectedPlaylists:
        return _gateway.playlists(_account, offset: offset);
      case LibrarySection.albums:
        return _gateway.collectedAlbums(_account, offset: offset);
      case LibrarySection.artists:
        return _gateway.collectedArtists(_account, offset: offset);
      case LibrarySection.playlistTracks:
        final playlist = _state.openPlaylist;
        if (playlist == null) {
          return const PageResult<MediaItem>();
        }
        return _gateway.playlistTracks(
          _account,
          playlist,
          offset: offset,
        );
    }
  }

  void _applyPage(
    LibrarySection section,
    PageResult<MediaItem> page, {
    required int offset,
    required bool reset,
  }) {
    final current = _state.pageOf(section);
    final base = reset ? <MediaItem>[] : current.items;
    final merged = <MediaItem>[];
    final seen = <String>{};
    for (final item in <MediaItem>[...base, ...page.items]) {
      if (seen.add(item.key)) {
        merged.add(item);
      }
    }
    final rawCount = page.rawCount > 0 ? page.rawCount : page.items.length;
    final reported = page.total > 0 ? page.total : current.total;
    final total = reported > merged.length ? reported : merged.length;
    final hasMore = page.more && page.items.isNotEmpty;
    final nextPage = LibraryPage<MediaItem>(
      items: List.unmodifiable(merged),
      total: total,
      cursor: offset + rawCount,
      more: hasMore,
      loaded: true,
      pageCount: reset ? 1 : current.pageCount + 1,
    );
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    pages[section] = nextPage;
    _state = _state.copyWith(
      pages: Map.unmodifiable(pages),
      loading: false,
      loadingMore: false,
      error: '',
    );
  }

  bool _supportsSection(LibrarySection section) {
    switch (section) {
      case LibrarySection.liked:
        if (!_account.provider.isOnline) {
          _status('当前平台不提供喜欢的歌曲');
          return false;
        }
        return true;
      case LibrarySection.myPlaylists:
      case LibrarySection.collectedPlaylists:
        if (!capabilities.canViewPlaylists) {
          _status('当前平台不提供歌单');
          return false;
        }
        return true;
      case LibrarySection.albums:
        if (!capabilities.canViewCollectedAlbums) {
          _status('当前平台不提供收藏专辑');
          return false;
        }
        return true;
      case LibrarySection.artists:
        if (!capabilities.canViewCollectedArtists) {
          _status('当前平台不提供收藏歌手');
          return false;
        }
        return true;
      case LibrarySection.playlistTracks:
        return true;
    }
  }

  void _handleFailure(Object error) {
    final failure =
        error is MusicFailure
            ? error
            : MusicFailure(
                kind: MusicFailureKind.unknown,
                message: error.toString(),
              );
    if (failure.isAuthExpired) {
      onAuthExpired?.call();
    }
    final message = failure.isAuthExpired
        ? '登录已失效，请重新登录'
        : (failure.kind == MusicFailureKind.cancelled
            ? '加载已取消'
            : '加载失败：' + failure.message);
    _state = _state.copyWith(
      loading: false,
      loadingMore: false,
      error: message,
      status: message,
    );
    notifyListeners();
  }

  void _status(String message) {
    if (_disposed) {
      return;
    }
    _state = _state.copyWith(
      loading: false,
      loadingMore: false,
      error: '',
      status: message,
    );
    notifyListeners();
  }

  LibrarySection _storageSection(LibrarySection section) =>
      section == LibrarySection.collectedPlaylists
          ? LibrarySection.myPlaylists
          : section;

  bool _isCurrent(int token) => !_disposed && token == _generation;

  LibraryPage<MediaItem> _toggledLikedPage(
    LibraryPage<MediaItem> page,
    Track track,
    bool liked,
  ) {
    final items = page.items.toList(growable: true);
    final present = items.any((item) => item.key == track.key);
    if (liked && !present) {
      items.insert(0, track);
    } else if (!liked && present) {
      items.removeWhere((item) => item.key == track.key);
    }
    final total = liked && !present
        ? page.total + 1
        : (!liked && present && page.total > 0 ? page.total - 1 : page.total);
    return page.copyWith(
      items: List.unmodifiable(items),
      total: total,
    );
  }

  void _insertMyPlaylist(Playlist playlist) {
    final page = _state.pageOf(LibrarySection.myPlaylists);
    if (page.items.any((item) => item.key == playlist.key)) {
      return;
    }
    final items = <MediaItem>[playlist, ...page.items];
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    pages[LibrarySection.myPlaylists] = page.copyWith(
      items: List.unmodifiable(items),
      total: page.total + 1,
    );
    _state = _state.copyWith(pages: Map.unmodifiable(pages));
  }

  void _renameLocal(Playlist playlist, String name) {
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    final page = _state.pageOf(LibrarySection.myPlaylists);
    final items = page.items.map((item) {
      if (item.key != playlist.key) {
        return item;
      }
      return Playlist.fromItem(item.copyWith(title: name));
    }).toList(growable: false);
    pages[LibrarySection.myPlaylists] = page.copyWith(
      items: List.unmodifiable(items),
    );
    final open = _state.openPlaylist;
    _state = _state.copyWith(
      pages: Map.unmodifiable(pages),
      openPlaylist: open != null && open.key == playlist.key
          ? Playlist.fromItem(open.copyWith(title: name))
          : open,
    );
  }

  void _removePlaylistLocal(Playlist playlist) {
    final page = _state.pageOf(LibrarySection.myPlaylists);
    final items = page.items
        .where((item) => item.key != playlist.key)
        .toList(growable: false);
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    pages[LibrarySection.myPlaylists] = page.copyWith(
      items: List.unmodifiable(items),
      total: page.total > 0 ? page.total - 1 : 0,
    );
    final open = _state.openPlaylist;
    _state = _state.copyWith(
      pages: Map.unmodifiable(pages),
      openPlaylist: open != null && open.key == playlist.key ? null : open,
    );
  }

  void _changeTrackCount(Playlist playlist, int delta) {
    final page = _state.pageOf(LibrarySection.myPlaylists);
    final items = page.items.map((item) {
      if (item.key != playlist.key || item is! Playlist) {
        return item;
      }
      final count = item.trackCount + delta;
      return Playlist.fromItem(
        item.copyWith(trackCount: count < 0 ? 0 : count),
      );
    }).toList(growable: false);
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    pages[LibrarySection.myPlaylists] = page.copyWith(
      items: List.unmodifiable(items),
    );
    final open = _state.openPlaylist;
    Playlist? nextOpen = open;
    if (open != null && open.key == playlist.key) {
      final count = open.trackCount + delta;
      nextOpen = Playlist.fromItem(
        open.copyWith(trackCount: count < 0 ? 0 : count),
      );
    }
    _state = _state.copyWith(
      pages: Map.unmodifiable(pages),
      openPlaylist: nextOpen,
    );
  }

  void _addTrackToOpenPlaylist(Playlist playlist, Track track) {
    final open = _state.openPlaylist;
    if (open == null || open.key != playlist.key) {
      return;
    }
    final page = _state.pageOf(LibrarySection.playlistTracks);
    final items = <MediaItem>[...page.items];
    if (items.any((item) => item.key == track.key)) {
      return;
    }
    items.add(track);
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    pages[LibrarySection.playlistTracks] = page.copyWith(
      items: List.unmodifiable(items),
      total: page.total + 1,
    );
    _state = _state.copyWith(pages: Map.unmodifiable(pages));
  }

  void _restorePlaylistPages(
    LibraryPage<MediaItem> playlists,
    LibraryPage<MediaItem> tracks,
    Playlist? open,
  ) {
    final pages = Map<LibrarySection, LibraryPage<MediaItem>>.from(_state.pages);
    pages[LibrarySection.myPlaylists] = playlists;
    pages[LibrarySection.playlistTracks] = tracks;
    _state = _state.copyWith(
      pages: Map.unmodifiable(pages),
      openPlaylist: open,
    );
  }

  String _messageOf(Object error) =>
      error is MusicFailure ? error.message : error.toString();
}
