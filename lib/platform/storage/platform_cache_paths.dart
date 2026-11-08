/// 应用私有目录解析：support（偏好/会话 JSON）与 cache（可清理缓存）。
///
/// 只使用 path_provider 的 `getApplicationSupportDirectory` 与
/// `getApplicationCacheDirectory`：前者绝不被缓存清理触碰，后者是清理根。
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 可注入的目录提供器，便于在不触碰平台通道的情况下测试。
typedef PlatformDirectoryProvider = Future<Directory> Function();

typedef PlatformCacheClearListener = Future<void> Function();

/// 平台目录与缓存清理边界。
class PlatformCachePaths {
  PlatformCachePaths({
    PlatformDirectoryProvider? supportDirectory,
    PlatformDirectoryProvider? cacheDirectory,
  })  : _supportProvider = supportDirectory ?? getApplicationSupportDirectory,
        _cacheProvider = cacheDirectory ?? getApplicationCacheDirectory;

  final PlatformDirectoryProvider _supportProvider;
  final PlatformDirectoryProvider _cacheProvider;
  final List<PlatformCacheClearListener> _clearListeners =
      <PlatformCacheClearListener>[];

  /// 注册缓存清理监听器；清理成功后用于通知存活缓存实例失效。
  void addClearListener(PlatformCacheClearListener listener) {
    _clearListeners.add(listener);
  }

  void removeClearListener(PlatformCacheClearListener listener) {
    _clearListeners.remove(listener);
  }

  static final RegExp _segmentPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');

  /// 应用支持目录：偏好、历史/会话 JSON 等不可被“清理缓存”删除的数据。
  Future<Directory> support() => _ensure(_supportProvider, 'support');

  /// 应用缓存根目录：只允许缓存数据，清理时整个根内的实体都会删除。
  Future<Directory> cache() => _ensure(_cacheProvider, 'cache');

  /// 在缓存根下创建并返回一个单段子目录；拒绝任何路径分隔符/点段。
  Future<Directory> cacheSubdirectory(String name) async {
    if (!_segmentPattern.hasMatch(name)) {
      throw ArgumentError.value(name, 'name', '缓存子目录名必须是单一路径段');
    }
    final root = await cache();
    final directory = Directory(_join(root.path, name));
    if (!_isWithin(root.path, directory.path)) {
      throw ArgumentError.value(name, 'name', '缓存子目录越界');
    }
    await directory.create(recursive: true);
    return directory;
  }

  /// 清空缓存根内的所有实体，保留缓存根自身。
  ///
  /// 不触碰 support 目录或 secure storage；符号链接只删除链接本身。
  Future<void> clearCache() async {
    final resolved = await _resolve(_cacheProvider);
    if (!await resolved.exists()) {
      // 清理不存在的缓存不应产生副作用。
      return;
    }
    // 归一化后再做边界判断与删除，避免 provider 返回带 `..` 的路径
    // 绕过“文件系统根目录”与 support 包含关系检查。
    final root = Directory(_normalize(resolved.path));
    final rootType = await FileSystemEntity.type(root.path, followLinks: false);
    if (rootType == FileSystemEntityType.link) {
      throw StateError('缓存根不能是符号链接，拒绝清理');
    }
    final rootReal = await _realPath(root.path);
    final support = await _supportProvider();
    final supportReal = await _realPath(support.path);
    if (_samePath(rootReal, supportReal) || _isWithin(rootReal, supportReal)) {
      throw StateError('缓存目录不能包含支持目录，拒绝清理');
    }
    if (root.parent.path == root.path) {
      throw StateError('拒绝清理文件系统根目录');
    }
    Object? deleteFailure;
    StackTrace? deleteStackTrace;
    try {
      await for (final entity in root.list(followLinks: false)) {
        await _deleteEntity(entity);
      }
    } on FileSystemException catch (error, stackTrace) {
      // 并发清理可能让根目录在列举途中消失；此时磁盘上已无内容可清。
      if (await root.exists()) {
        deleteFailure = error;
        deleteStackTrace = stackTrace;
      }
    } finally {
      for (final listener in List<PlatformCacheClearListener>.of(_clearListeners)) {
        try {
          await listener();
        } catch (_) {
          // 单个监听器失败只影响自身内存镜像，不能跳过其余监听器，
          // 也不能把已经完成的磁盘清理误报为失败。
        }
      }
    }
    if (deleteFailure != null) {
      Error.throwWithStackTrace(deleteFailure, deleteStackTrace!);
    }
  }

  /// target 是否位于缓存根内（按绝对路径与 `.`/`..` 归一化判断）。
  Future<bool> isInsideCache(String path) async {
    final root = await _resolve(_cacheProvider);
    return _isWithin(root.path, path);
  }

  Future<Directory> _ensure(PlatformDirectoryProvider provider, String label) async {
    final directory = await _resolve(provider);
    await directory.create(recursive: true);
    if (!await directory.exists()) {
      throw FileSystemException('无法创建应用$label目录', directory.path);
    }
    return directory;
  }

  static Future<Directory> _resolve(PlatformDirectoryProvider provider) async {
    final directory = await provider();
    return Directory(_normalize(directory.path));
  }

  static Future<String> _realPath(String path) async {
    try {
      return await File(path).resolveSymbolicLinks();
    } on FileSystemException {
      return _normalize(path);
    }
  }

  static Future<void> _deleteEntity(FileSystemEntity entity) async {
    try {
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        await for (final child in Directory(entity.path).list(followLinks: false)) {
          await _deleteEntity(child);
        }
        await Directory(entity.path).delete();
        return;
      }
      if (type == FileSystemEntityType.link) {
        await Link(entity.path).delete();
        return;
      }
      if (type != FileSystemEntityType.notFound) {
        await entity.delete();
      }
    } on FileSystemException {
      // 并发清理可能让实体在 type 与 delete 之间消失；只要它已不存在就视为
      // 删除成功，其余真实 I/O 失败继续上抛，由 clearCache 通知监听器后报告。
      if (await FileSystemEntity.type(entity.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        rethrow;
      }
    }
  }

  static String _join(String base, String segment) =>
      base.endsWith(Platform.pathSeparator)
          ? base + segment
          : base + Platform.pathSeparator + segment;

  static bool _samePath(String left, String right) =>
      _comparisonPath(left) == _comparisonPath(right);

  static String _comparisonPath(String path) {
    final normalized = _trimTrailingSeparator(_normalize(path));
    return Platform.isWindows || Platform.isMacOS
        ? normalized.toLowerCase()
        : normalized;
  }

  static String _trimTrailingSeparator(String path) {
    final separator = Platform.pathSeparator;
    return path.length > 1 && path.endsWith(separator)
        ? path.substring(0, path.length - 1)
        : path;
  }

  static bool _isWithin(String rootPath, String targetPath) {
    final root = _comparisonPath(rootPath);
    final target = _comparisonPath(targetPath);
    final separator = Platform.pathSeparator;
    final rootWithoutSeparator =
        root.endsWith(separator) ? root.substring(0, root.length - 1) : root;
    if (rootWithoutSeparator.isEmpty) {
      return target.startsWith(separator);
    }
    return target == rootWithoutSeparator ||
        target.startsWith(rootWithoutSeparator + separator);
  }

  static String _normalize(String path) {
    final absolute = File(path).absolute.path;
    return Uri.file(absolute, windows: Platform.isWindows)
        .normalizePath()
        .toFilePath(windows: Platform.isWindows);
  }
}
