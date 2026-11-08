import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Receives short, non-identifying cover-cache diagnostics.
///
/// Sink failures are isolated: an exception from the sink never changes the
/// outcome of a cache operation. Messages never contain URLs or tokens.
typedef RhineCoverLogSink = void Function(String message);

/// Injection seam for the cover-cache implementation.
///
/// Production code uses the default backend; tests can supply an in-memory
/// implementation so constructing [RhineCoverCache] performs no plugin IO.
abstract class RhineCoverCacheBackend {
  /// Creates an image provider for an already validated absolute http(s) URL.
  ImageProvider<Object> provider(String url, {int? maxWidth});

  /// Downloads [url] into the disk cache without decoding it.
  Future<void> prefetch(String url);

  /// Removes only the cover cache's files and metadata.
  Future<void> clear();

  /// Releases backend resources. Called once by [RhineCoverCache.dispose].
  Future<void> dispose();
}

/// App-owned disk cache for cover art.
///
/// The default backend wraps [CachedNetworkImageProvider] with one dedicated
/// [CacheManager] named `rhine_covers_v1`: at most 256 objects, 30-day stale
/// period, files under `getTemporaryDirectory()/rhine_covers_v1`. That folder
/// is inside the Android app cache root, so the app's broad cache cleanup also
/// removes it; flutter_cache_manager drops metadata whose file disappeared.
///
/// The manager is created lazily on the first [provider], [prefetch] or
/// [clear] call, so constructing [RhineCoverCache] performs no plugin IO.
///
/// [prefetch], [clear] and [dispose] share one serial queue. Consequently
/// [clear] waits for prefetches queued before it. Images already decoded into
/// Flutter's in-memory [ImageCache] are outside this class, and no device or
/// runtime proof is implied by these static guarantees.
///
/// Pass public cover URLs only. This cache has no headers/token API and never
/// logs URLs, but it cannot detect a credential-bearing URL.
class RhineCoverCache {
  RhineCoverCache({
    RhineCoverCacheBackend? backend,
    RhineCoverLogSink? log,
  })  : _backend = backend ?? _CachedNetworkCoverBackend(),
        _log = log;

  static const String _cacheKey = 'rhine_covers_v1';

  final RhineCoverCacheBackend _backend;
  final RhineCoverLogSink? _log;

  Future<void> _queue = Future<void>.value();
  Future<void>? _disposeFuture;
  bool _disposed = false;

  /// Returns a provider for [url], optionally asking the manager to store a
  /// resized copy capped at [maxWidth].
  ///
  /// Empty, relative or non-http(s) URLs return a provider that reports an
  /// explicit [FlutterError] when resolved. They never reach the backend and
  /// never cause network access.
  ImageProvider<Object> provider(String url, {int? maxWidth}) {
    _ensureOpen();
    if (maxWidth != null && maxWidth <= 0) {
      throw ArgumentError.value(maxWidth, 'maxWidth', 'must be positive');
    }
    final String? valid = _validatedUrl(url);
    if (valid == null) {
      _logSafely('cover cache: invalid cover url rejected');
      return _InvalidCoverImageProvider(
        url.trim().isEmpty ? 'empty url' : 'not an absolute http(s) url',
      );
    }
    return _backend.provider(valid, maxWidth: maxWidth);
  }

  /// Warms the disk cache for [url] without decoding it into Flutter's image
  /// cache. Invalid URLs fail through the returned future.
  Future<void> prefetch(String url) async {
    _ensureOpen();
    final String? valid = _validatedUrl(url);
    if (valid == null) {
      _logSafely('cover cache: invalid cover url rejected');
      throw ArgumentError('prefetch requires an absolute http(s) url');
    }
    await _enqueue(() async {
      try {
        await _backend.prefetch(valid);
        _logSafely('cover cache: prefetch completed');
      } on Object catch (error, stackTrace) {
        _logSafely('cover cache: prefetch failed');
        Error.throwWithStackTrace(error, stackTrace);
      }
    });
  }

  /// Deletes only this cover cache's files and metadata.
  ///
  /// Account, theme, preferences, collections and other caches are untouched.
  /// Failures propagate to the caller and are also reported to the log sink as
  /// a generic category.
  Future<void> clear() async {
    _ensureOpen();
    await _enqueue(() async {
      try {
        await _backend.clear();
        _logSafely('cover cache: cleared');
      } on Object catch (error, stackTrace) {
        _logSafely('cover cache: clear failed');
        Error.throwWithStackTrace(error, stackTrace);
      }
    });
  }

  /// Waits for queued work, then releases the backend exactly once.
  ///
  /// Later calls to [provider], [prefetch] or [clear] throw [StateError].
  Future<void> dispose() {
    final Future<void>? existing = _disposeFuture;
    if (existing != null) {
      return existing;
    }
    _disposed = true;
    final Future<void> future = _enqueue(() async {
      try {
        await _backend.dispose();
        _logSafely('cover cache: disposed');
      } on Object catch (error, stackTrace) {
        _logSafely('cover cache: dispose failed');
        Error.throwWithStackTrace(error, stackTrace);
      }
    }, requireOpen: false);
    _disposeFuture = future;
    return future;
  }

  Future<void> _enqueue(
    Future<void> Function() action, {
    bool requireOpen = true,
  }) {
    if (requireOpen) {
      _ensureOpen();
    }
    final Future<void> result = _queue.then<void>((_) => action());
    _queue = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    );
    return result;
  }

  void _ensureOpen() {
    if (_disposed) {
      throw StateError('RhineCoverCache has been disposed');
    }
  }

  void _logSafely(String message) {
    final RhineCoverLogSink? sink = _log;
    if (sink == null) {
      return;
    }
    try {
      sink(message);
    } on Object {
      // Diagnostics must never break the cache path.
      return;
    }
  }

  static String? _validatedUrl(String url) {
    final String trimmed = url.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return null;
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return null;
    }
    if (uri.host.isEmpty) {
      return null;
    }
    return trimmed;
  }
}

class _CachedNetworkCoverBackend implements RhineCoverCacheBackend {
  CacheManager? _manager;

  CacheManager get _cacheManager {
    final CacheManager? existing = _manager;
    if (existing != null) {
      return existing;
    }
    final _RhineCoverCacheManager manager = _RhineCoverCacheManager(
      Config(
        RhineCoverCache._cacheKey,
        stalePeriod: const Duration(days: 30),
        maxNrOfCacheObjects: 256,
      ),
    );
    _manager = manager;
    return manager;
  }

  @override
  ImageProvider<Object> provider(String url, {int? maxWidth}) {
    return CachedNetworkImageProvider(
      url,
      maxWidth: maxWidth,
      cacheManager: _cacheManager,
    );
  }

  @override
  Future<void> prefetch(String url) async {
    await _cacheManager.getSingleFile(url);
  }

  @override
  Future<void> clear() => _cacheManager.emptyCache();

  @override
  Future<void> dispose() async {
    final CacheManager? manager = _manager;
    _manager = null;
    if (manager != null) {
      await manager.dispose();
    }
  }
}

/// Gives the named manager `getImageFile` so maxWidth resizing is real rather
/// than the debug assertion that a plain [CacheManager] would hit.
class _RhineCoverCacheManager extends CacheManager with ImageCacheManager {
  _RhineCoverCacheManager(super.config);
}

class _InvalidCoverImageProvider
    extends ImageProvider<_InvalidCoverImageProvider> {
  const _InvalidCoverImageProvider(this.reason);

  final String reason;

  @override
  Future<_InvalidCoverImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<_InvalidCoverImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _InvalidCoverImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      Future<ImageInfo>.error(
        FlutterError('RhineCoverCache rejected cover image: $reason'),
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is _InvalidCoverImageProvider && other.reason == reason;
  }

  @override
  int get hashCode => Object.hash(_InvalidCoverImageProvider, reason);

  @override
  String toString() => 'RhineCoverCache.invalidCover($reason)';
}