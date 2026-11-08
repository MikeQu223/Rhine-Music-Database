/// 塞壬本地收藏控制器：读取、乐观更新、失败回滚与状态提示。
///
/// 只依赖注入的 [LocalCollectionsStore]，不直接访问 Bridge、文件或网络；
/// 塞壬的收藏在 Bridge 端尚未提供（mutate 会抛错），因此 P1 在客户端落地，
/// 文件结构对齐 Qt 的 LocalCollections。
library;

import 'package:flutter/foundation.dart';

import '../../../domain/domain.dart';
import 'local_collections.dart';
import 'local_collections_store.dart';

class SirenCollectionController extends ChangeNotifier {
  SirenCollectionController({
    required this.store,
    this.provider = MusicProvider.siren,
    String Function()? idGenerator,
    int Function()? clock,
  })  : _idGenerator = idGenerator ?? _defaultIdGenerator,
        _clock = clock ?? _defaultClock,
        _collections = LocalCollections(provider: provider);

  final LocalCollectionsStore store;
  final MusicProvider provider;
  final String Function() _idGenerator;
  final int Function() _clock;

  LocalCollections _collections;
  bool _loading = false;
  bool _saving = false;
  bool _loaded = false;
  bool _disposed = false;
  String? _status;
  MusicFailure? _failure;

  static String _defaultIdGenerator() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  static int _defaultClock() => DateTime.now().millisecondsSinceEpoch;

  LocalCollections get collections => _collections;
  List<String> get likedIds => _collections.likedIds;
  int get likedCount => _collections.likedCount;
  List<LocalPlaylist> get playlists => _collections.playlists;
  int get playlistCount => _collections.playlistCount;
  bool get loading => _loading;
  bool get saving => _saving;
  bool get busy => _loading || _saving;
  bool get loaded => _loaded;
  String? get status => _status;
  MusicFailure? get failure => _failure;

  bool isLiked(String trackId) => _collections.isLiked(trackId);

  LocalPlaylist? playlistById(String playlistId) =>
      _collections.playlistById(playlistId);

  /// 读取收藏；已有收藏时直接返回，避免重复读盘。
  Future<void> load({bool force = false}) async {
    // 写盘期间不读盘，避免旧快照覆盖在途的乐观更新。
    if (_loading || _saving || (_loaded && !force)) {
      return;
    }
    _loading = true;
    _failure = null;
    _notify();
    try {
      final value = await store.load(provider);
      if (_disposed) {
        return;
      }
      if (value != null) {
        _collections = value;
      }
      _loaded = true;
      _status = _collections.isEmpty
          ? '本地收藏为空'
          : '已载入 ${_collections.likedCount} 首收藏、${_collections.playlistCount} 个歌单';
    } on MusicFailure catch (failure) {
      if (_disposed) {
        return;
      }
      _failure = failure;
      _status = failure.message;
    } catch (error) {
      if (_disposed) {
        return;
      }
      _failure = MusicFailure.runtimeUnavailable();
      _status = '本地收藏读取失败';
    } finally {
      if (!_disposed) {
        _loading = false;
        _notify();
      }
    }
  }

  Future<bool> setLiked(String trackId, bool liked) async {
    if (trackId.isEmpty) {
      return false;
    }
    if (!await _ensureLoaded()) {
      return false;
    }
    final next = _collections.setLiked(trackId, liked);
    if (identical(next, _collections)) {
      return true;
    }
    return _persist(next, liked ? '已收藏' : '已取消收藏');
  }

  Future<bool> toggleLike(String trackId) =>
      setLiked(trackId, !isLiked(trackId));

  /// 新建歌单；名称为空或 id 冲突时只提示，不写盘。
  Future<LocalPlaylist?> createPlaylist(
    String name, {
    String? id,
    int? createdAt,
  }) async {
    final title = name.trim();
    if (title.isEmpty) {
      _setStatus('歌单名不能为空');
      return null;
    }
    if (!await _ensureLoaded()) {
      return null;
    }
    if (title.runes.length > 100) {
      _setStatus('歌单名过长');
      return null;
    }
    if (_collections.playlistCount >= 200) {
      _setStatus('歌单数量已达上限');
      return null;
    }
    final playlistId = (id ?? 'local-${_idGenerator()}').trim();
    if (playlistId.isEmpty || _collections.playlistById(playlistId) != null) {
      _setStatus('歌单已存在');
      return null;
    }
    final playlist = LocalPlaylist(
      id: playlistId,
      name: title,
      createdAt: createdAt ?? _clock(),
    );
    final saved = await _persist(
      _collections.upsertPlaylist(playlist),
      '已创建歌单「$title」',
    );
    return saved ? playlist : null;
  }

  Future<bool> renamePlaylist(String playlistId, String name) async {
    if (!await _ensureLoaded()) {
      return false;
    }
    final playlist = _collections.playlistById(playlistId);
    if (playlist == null) {
      _setStatus('歌单不存在');
      return false;
    }
    final title = name.trim();
    if (title.isEmpty) {
      _setStatus('歌单名不能为空');
      return false;
    }
    if (title.runes.length > 100) {
      _setStatus('歌单名过长');
      return false;
    }
    if (title == playlist.name) {
      return true;
    }
    return _persist(
      _collections.renamePlaylist(playlistId, title),
      '已重命名为「$title」',
    );
  }

  Future<bool> deletePlaylist(String playlistId) async {
    if (!await _ensureLoaded()) {
      return false;
    }
    if (_collections.playlistById(playlistId) == null) {
      _setStatus('歌单不存在');
      return false;
    }
    return _persist(_collections.removePlaylist(playlistId), '已删除歌单');
  }

  Future<bool> addToPlaylist(String playlistId, String trackId) async {
    if (!await _ensureLoaded()) {
      return false;
    }
    final playlist = _collections.playlistById(playlistId);
    if (playlist == null) {
      _setStatus('歌单不存在');
      return false;
    }
    if (trackId.isEmpty) {
      return false;
    }
    final next = _collections.setTrackInPlaylist(
      playlistId,
      trackId,
      present: true,
    );
    if (identical(next, _collections)) {
      return true;
    }
    return _persist(next, '已加入歌单「${playlist.name}」');
  }

  Future<bool> removeFromPlaylist(String playlistId, String trackId) async {
    if (trackId.isEmpty) {
      return false;
    }
    if (!await _ensureLoaded()) {
      return false;
    }
    final playlist = _collections.playlistById(playlistId);
    if (playlist == null) {
      _setStatus('歌单不存在');
      return false;
    }
    final next = _collections.setTrackInPlaylist(
      playlistId,
      trackId,
      present: false,
    );
    if (identical(next, _collections)) {
      return true;
    }
    return _persist(next, '已从歌单「${playlist.name}」移除');
  }

  void clearStatus() {
    if (_status == null && _failure == null) {
      return;
    }
    _status = null;
    _failure = null;
    _notify();
  }

  /// 写盘前确保已经成功读过一次盘；否则整体覆盖会丢掉磁盘上的旧收藏。
  Future<bool> _ensureLoaded() async {
    if (_loaded) {
      return true;
    }
    await load(force: true);
    return _loaded;
  }

  /// 乐观更新：先切换内存状态并通知，写盘失败时回滚到上一个快照。
  Future<bool> _persist(LocalCollections next, String message) async {
    if (!_loaded && !await _ensureLoaded()) {
      return false;
    }
    if (_saving) {
      _setStatus('正在保存，请稍后重试');
      return false;
    }
    final previous = _collections;
    _collections = next;
    _saving = true;
    _failure = null;
    _notify();
    try {
      await store.save(next);
      if (_disposed) {
        return true;
      }
      _status = message;
      _failure = null;
      return true;
    } on MusicFailure catch (failure) {
      if (_disposed) {
        return false;
      }
      _collections = previous;
      _failure = failure;
      _status = failure.message;
      return false;
    } catch (error) {
      if (_disposed) {
        return false;
      }
      _collections = previous;
      _failure = MusicFailure.runtimeUnavailable();
      _status = '本地收藏保存失败';
      return false;
    } finally {
      if (!_disposed) {
        _saving = false;
        _notify();
      }
    }
  }

  void _setStatus(String value) {
    _status = value;
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}