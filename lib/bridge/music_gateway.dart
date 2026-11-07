/// MusicGateway：封装 22 个 typed operation 与原始路由，负责请求 id、超时、
/// 取消、代数隔离、去重、路由 TTL、cookie jar 与错误分类。
library;

import 'dart:async';

import '../core/json.dart';
import '../domain/models/account.dart';
import '../domain/models/detail_result.dart';
import '../domain/models/library_item.dart';
import '../domain/models/lyrics.dart';
import '../domain/models/page_result.dart';
import '../domain/models/playback_source.dart';
import '../domain/music_failure.dart';
import '../domain/provider.dart';
import 'bridge_types.dart';
import 'route_ttl.dart';

class MusicGateway {
  MusicGateway({
    required BridgeChannel channel,
    MusicProvider provider = MusicProvider.netease,
    String edition = 'standard',
    String? token,
    this.requestTimeout = const Duration(seconds: 30),
    this.maxCacheEntries = RouteTtl.maxEntries,
    void Function(String message)? log,
    DateTime Function()? clock,
  })  : _channel = channel,
        _provider = provider,
        _edition = edition,
        _token = token,
        _log = log,
        _clock = clock ?? DateTime.now {
    _subscription = _channel.envelopes.listen(
      _onEnvelope,
      onError: (Object error) {
        _failAll(MusicFailure.network('音乐服务连接中断，请重试', error));
      },
    );
  }

  final BridgeChannel _channel;
  final void Function(String message)? _log;
  final DateTime Function() _clock;
  final Duration requestTimeout;
  final int maxCacheEntries;

  MusicProvider _provider;
  String _edition;
  String? _token;
  int _generation = 0;
  int _nextId = 0;
  int _metadataRevision = 0;

  final Map<int, _Pending> _pending = <int, _Pending>{};
  final Map<String, _CacheEntry> _cache = <String, _CacheEntry>{};
  final Map<String, Future<Map<String, Object?>>> _flights =
      <String, Future<Map<String, Object?>>>{};
  final Map<String, String> _cookies = <String, String>{};
  final Map<String, Map<String, Object?>> _privateCredentials =
      <String, Map<String, Object?>>{};
  List<Object?> _qqSessions = const <Object?>[];
  final Map<String, Map<String, Object?>> _kugouByEdition =
      <String, Map<String, Object?>>{};

  int _cacheHits = 0;
  int _cacheMisses = 0;
  final List<String> _cacheLog = <String>[];
  StreamSubscription<BridgeEnvelope>? _subscription;
  bool _disposed = false;

  MusicProvider get provider => _provider;

  String get edition => _edition;

  int get generation => _generation;

  int get metadataRevision => _metadataRevision;

  Map<String, String> get cookies => Map<String, String>.unmodifiable(_cookies);

  String? get qqSession => _cookies['qqmusic_session'];

  /// 设备只会拿到不透明 key，真正的酷狗凭据留在内存里等待 CredentialStore 取走。
  List<String> get credentialKeys => List<String>.unmodifiable(_privateCredentials.keys);

  List<Object?> get qqSessions => List<Object?>.unmodifiable(_qqSessions);

  /// 当前 edition 的酷狗凭据副本；仅供安全存储持久化使用。
  Map<String, Object?>? get currentKugouCredential {
    final value = _kugouByEdition[_edition];
    return value == null ? null : Map<String, Object?>.from(value);
  }

  CacheStats get cacheStats =>
      CacheStats(hits: _cacheHits, misses: _cacheMisses, entries: _cache.length);

  List<String> get cacheLog => List<String>.unmodifiable(_cacheLog);

  Future<void> start() => _channel.start();

  /// 切换来源或账号时递增代数；旧代数的响应与在途请求全部作废。
  void setProvider(MusicProvider next, {String? edition}) {
    if (next == MusicProvider.local) {
      throw MusicFailure.unsupported('当前版本不支持本地音乐');
    }
    final nextEdition = edition ?? _edition;
    if (next == _provider && nextEdition == _edition) {
      return;
    }
    _provider = next;
    _edition = nextEdition;
    _token = null;
    _bumpGeneration('切换来源到 ' + next.wire);
  }

  void setEdition(String edition) {
    if (edition == _edition) {
      return;
    }
    _edition = edition;
    _bumpGeneration('切换酷狗版本到 ' + edition);
  }

  void updateToken(String? token) {
    if (token == _token) {
      return;
    }
    _token = token;
    _bumpGeneration('账号凭据变化');
  }

  /// 宿主从安全存储恢复会话时调用；只接受普通 cookie 键。
  void restoreCookies(
    Map<String, String> cookies, {
    List<Object?> qqSessions = const <Object?>[],
  }) {
    _cookies.clear();
    cookies.forEach((key, value) {
      if (!key.startsWith('__') && value.isNotEmpty) {
        _cookies[key] = value;
      }
    });
    _qqSessions = List<Object?>.unmodifiable(qqSessions);
  }

  /// 恢复酷狗凭据（只在内存中使用，不落明文文件）。
  void restoreKugouCredential(String edition, Map<String, Object?> credential) {
    _kugouByEdition[edition] = Map<String, Object?>.unmodifiable(credential);
  }

  /// 退出登录：作废在途请求并清空 cookie、QQ 会话与酷狗凭据。
  void clearSession({String reason = '退出登录'}) {
    _bumpGeneration(reason);
    _cookies.clear();
    _qqSessions = const <Object?>[];
    _kugouByEdition.clear();
  }

  void _bumpGeneration(String reason) {
    _generation++;
    _metadataRevision++;
    cancelAll(reason);
    _cache.clear();
    _flights.clear();
    _privateCredentials.clear();
    _cacheLog.add('cache.clear reason=' + reason);
    _trimCacheLog();
    _log?.call('generation=' + _generation.toString() + ' ' + reason);
  }

  /// 原始路由：调用方给出相对路径，自动按 provider 加前缀。
  Future<Map<String, Object?>> raw(
    String route, {
    Map<String, Object?> params = const <String, Object?>{},
    Set<int> allowedCodes = const <int>{200},
    int? cacheTtl,
    bool dedupe = true,
    Duration? timeout,
  }) =>
      request(
        route,
        params: params,
        adapted: false,
        allowedCodes: allowedCodes,
        cacheTtl: cacheTtl,
        dedupe: dedupe,
        timeout: timeout,
      );

  Future<Map<String, Object?>> request(
    String route, {
    Map<String, Object?> params = const <String, Object?>{},
    bool adapted = false,
    Set<int> allowedCodes = const <int>{200},
    int? cacheTtl,
    bool dedupe = true,
    Duration? timeout,
  }) async {
    if (_disposed) {
      throw MusicFailure.runtimeUnavailable();
    }
    if (_provider == MusicProvider.local) {
      throw MusicFailure.unsupported('当前版本不支持本地音乐');
    }
    final target = _targetRoute(route, adapted: adapted);
    final ttl = cacheTtl ?? (adapted ? RouteTtl.forNative(route) : RouteTtl.forRaw(_provider, route));
    final key = RouteTtl.cacheKey(
      provider: _provider,
      edition: _edition,
      scope: RouteTtl.scopeFor(_token),
      route: target,
      params: params,
    );

    if (ttl > 0) {
      final cached = _cache[key];
      if (cached != null && cached.expiresAt.isAfter(_clock())) {
        _cacheHits++;
        _cacheLog.add('cache.hit ' + target);
        _trimCacheLog();
        return Map<String, Object?>.from(cached.body);
      }
      if (cached != null) {
        _cache.remove(key);
      }
      _cacheMisses++;
    }

    final safeToDedupe = dedupe && ttl > 0 && allowedCodes.length == 1 && allowedCodes.contains(200);
    if (safeToDedupe) {
      final flight = _flights[key];
      if (flight != null) {
        _cacheLog.add('cache.dedupe ' + target);
        _trimCacheLog();
        return flight;
      }
    }

    final future = _send(
      target: target,
      route: route,
      params: params,
      adapted: adapted,
      allowedCodes: allowedCodes,
      cacheKey: ttl > 0 ? key : null,
      ttl: ttl,
      timeout: timeout ?? requestTimeout,
    );
    if (!safeToDedupe) {
      return future;
    }
    _flights[key] = future;
    try {
      return await future;
    } finally {
      _flights.remove(key);
    }
  }

  Future<Map<String, Object?>> _send({
    required String target,
    required String route,
    required Map<String, Object?> params,
    required bool adapted,
    required Set<int> allowedCodes,
    required String? cacheKey,
    required int ttl,
    required Duration timeout,
  }) {
    final id = ++_nextId;
    final generation = _generation;
    final completer = Completer<Map<String, Object?>>();
    late final Timer timer;
    timer = Timer(timeout, () {
      final pending = _pending.remove(id);
      if (pending == null) {
        return;
      }
      _log?.call('timeout id=' + id.toString() + ' route=' + target);
      pending.completer.completeError(MusicFailure.timeout(timeout));
    });
    _pending[id] = _Pending(
      completer: completer,
      timer: timer,
      generation: generation,
      target: target,
      cacheKey: cacheKey,
      ttl: ttl,
      allowedCodes: allowedCodes,
      adapted: adapted,
    );
    final payload = <String, Object?>{
      'id': id,
      'route': target,
      'params': params,
    };
    final outgoingCookies = _outgoingCookies();
    if (outgoingCookies.isNotEmpty) {
      payload['cookies'] = outgoingCookies;
    }
    if (_qqSessions.isNotEmpty) {
      payload['qqSessions'] = _qqSessions;
    }
    try {
      _channel.send(payload);
    } catch (error) {
      _pending.remove(id);
      timer.cancel();
      completer.completeError(MusicFailure.network('音乐服务连接失败，请重试', error));
    }
    return completer.future;
  }

  String _targetRoute(String route, {required bool adapted}) {
    if (adapted) {
      return '/native/' + _provider.wire + '/' + route;
    }
    if (_provider == MusicProvider.netease) {
      return route;
    }
    final prefix = '/' + _provider.wire;
    if (route == prefix || route.startsWith(prefix + '/')) {
      return route;
    }
    return prefix + route;
  }

  void _onEnvelope(BridgeEnvelope envelope) {
    final pending = _pending.remove(envelope.id);
    if (pending == null) {
      _log?.call('late response id=' + envelope.id.toString());
      return;
    }
    pending.timer.cancel();
    if (pending.generation != _generation) {
      pending.completer.completeError(MusicFailure.cancelled('账号或来源已切换，响应作废'));
      return;
    }
    final body = envelope.body;
    final code = body['code'] is num ? asInt(body['code']) : 200;
    if (!pending.allowedCodes.contains(code)) {
      pending.completer.completeError(MusicFailure.fromBody(body));
      return;
    }
    _acceptCookies(envelope);
    if (code == 200 && pending.cacheKey != null && pending.ttl > 0) {
      _storeCache(pending.cacheKey!, body, pending.ttl);
    }
    if (pending.adapted && !body.containsKey('value')) {
      pending.completer.completeError(
        MusicFailure(kind: MusicFailureKind.upstreamFormat, message: '音乐服务返回缺少 data.value'),
      );
      return;
    }
    pending.completer.complete(Map<String, Object?>.from(body));
  }

  void _acceptCookies(BridgeEnvelope envelope) {
    envelope.cookies.forEach((key, value) {
      // "__" 前缀是 Host/Bridge 的内部键（如 __kugou、__qqSessions），不进 cookie jar。
      if (key.startsWith('__')) {
        return;
      }
      if (value.isEmpty) {
        _cookies.remove(key);
        return;
      }
      _cookies[key] = value;
    });
    if (envelope.qqSessions.isNotEmpty) {
      _qqSessions = List<Object?>.unmodifiable(envelope.qqSessions);
    }
    final credential = envelope.kugouCredentials;
    if (credential != null) {
      final key = envelope.credentialKey.isNotEmpty
          ? envelope.credentialKey
          : 'kugou-' + _generation.toString() + '-' + envelope.id.toString();
      _privateCredentials[key] = Map<String, Object?>.unmodifiable(credential);
      _kugouByEdition[_edition] = Map<String, Object?>.unmodifiable(credential);
    }
  }

  Map<String, Object?>? takeKugouCredential(String key) {
    final value = _privateCredentials.remove(key);
    return value == null ? null : Map<String, Object?>.from(value);
  }

  Map<String, Object?> _outgoingCookies() {
    final result = <String, Object?>{};
    _cookies.forEach((key, value) {
      if (!key.startsWith('__')) {
        result[key] = value;
      }
    });
    if (_qqSessions.isNotEmpty) {
      result['__qqSessions'] = _qqSessions;
    }
    final kugou = _kugouByEdition[_edition];
    if (kugou != null) {
      result['__kugou'] = <String, Object?>{_edition: kugou};
    }
    return result;
  }

  void _storeCache(String key, Map<String, Object?> body, int ttl) {
    final now = _clock();
    if (_cache.length >= maxCacheEntries) {
      _cache.removeWhere((entryKey, entry) => !entry.expiresAt.isAfter(now));
      while (_cache.length >= maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
    }
    _cache[key] = _CacheEntry(
      body: Map<String, Object?>.unmodifiable(<String, Object?>{
        for (final entry in body.entries) entry.key: entry.value,
      }),
      expiresAt: now.add(Duration(seconds: ttl)),
    );
    _cacheLog.add('cache.store ' + key);
    _trimCacheLog();
  }

  void _trimCacheLog() {
    if (_cacheLog.length > 200) {
      _cacheLog.removeRange(0, _cacheLog.length - 200);
    }
  }

  void cancel(int id) {
    final pending = _pending.remove(id);
    if (pending == null) {
      return;
    }
    pending.timer.cancel();
    pending.completer.completeError(MusicFailure.cancelled());
  }

  void cancelAll(String reason) {
    final values = List<_Pending>.from(_pending.values);
    _pending.clear();
    for (final pending in values) {
      pending.timer.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(MusicFailure.cancelled(reason));
      }
    }
  }

  void _failAll(MusicFailure failure) {
    final values = List<_Pending>.from(_pending.values);
    _pending.clear();
    for (final pending in values) {
      pending.timer.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(failure);
      }
    }
  }

  /// BridgeWatchdog 在 Worker 退出或握手断开时调用。
  void onWorkerExited(String detail) {
    _log?.call('worker.exited ' + detail);
    _failAll(MusicFailure.workerExited());
  }

  void onRuntimeExited(String detail) {
    _log?.call('runtime.exited ' + detail);
    _failAll(MusicFailure.runtimeUnavailable());
    _disposed = true;
  }

  void clearCache([String reason = 'manual']) {
    _cache.clear();
    _cacheLog.add('cache.clear reason=' + reason);
    _trimCacheLog();
  }

  Future<void> dispose() async {
    _disposed = true;
    cancelAll('gateway dispose');
    await _subscription?.cancel();
    _subscription = null;
    await _channel.close();
  }

  // ---- 22 个 operation ----

  Future<Object?> callOperation(String operation, List<Object?> args) async {
    final body = await request(
      operation,
      params: <String, Object?>{'args': args},
      adapted: true,
    );
    return body['value'];
  }

  Future<PageResult<MediaItem>> search(
    String query, {
    MediaKind kind = MediaKind.song,
    int offset = 0,
  }) async {
    final value = await callOperation('search', <Object?>[query, kind.wire, offset]);
    return PageResult.fromJson(value, kind);
  }

  Future<List<Track>> songs(List<String> ids) async {
    final value = await callOperation('songs', <Object?>[ids]);
    final items = value is Map ? value['items'] : value;
    return MediaItemCodec.tracks(items);
  }

  Future<DetailResult> detail(MediaItem item) async {
    final value = await callOperation('detail', <Object?>[item.playbackPayload()]);
    if (value is! List) {
      throw const MusicFailure(
        kind: MusicFailureKind.upstreamFormat,
        message: '详情返回格式无效',
      );
    }
    MediaItem? primary;
    final tracks = <Track>[];
    final extras = <Object?>[];
    if (value.isNotEmpty) {
      primary = MediaItemCodec.fromJson(value[0]);
    }
    if (value.length > 1) {
      for (final entry in asJsonList(value[1])) {
        final track = MediaItemCodec.track(entry);
        if (track != null) {
          tracks.add(track);
        }
      }
    }
    for (var index = 2; index < value.length; index++) {
      extras.add(value[index]);
    }
    return DetailResult(value: primary, tracks: tracks, extras: extras);
  }

  Future<PageResult<MediaItem>> artistAlbums(String artistId, {int offset = 0}) async {
    final value = await callOperation('artistAlbums', <Object?>[artistId, offset]);
    return PageResult.fromJson(value, MediaKind.album);
  }

  Future<String> wiki(String id) async {
    final value = await callOperation('wiki', <Object?>[id]);
    return value is String ? value : '';
  }

  Future<Account> account() async {
    final value = await callOperation('account', const <Object?>[]);
    if (value is! List || value.isEmpty) {
      throw MusicFailure(
        kind: MusicFailureKind.authExpired,
        message: '请登录' + _provider.displayName,
      );
    }
    final uid = value[0] is String ? value[0] as String : value[0].toString();
    final nickname = value.length > 1 && value[1] is String ? value[1] as String : '';
    if (uid.isEmpty || uid == '0') {
      throw MusicFailure(
        kind: MusicFailureKind.authExpired,
        message: '请登录' + _provider.displayName,
      );
    }
    return Account(
      provider: _provider,
      uid: uid,
      nickname: nickname,
      authenticated: true,
    );
  }

  Future<PageResult<MediaItem>> userPlaylists(String uid) async {
    final value = await callOperation('userPlaylists', <Object?>[uid]);
    return PageResult.fromJson(value, MediaKind.playlist);
  }

  Future<List<String>> likedIDs(String uid) async {
    final value = await callOperation('likedIDs', <Object?>[uid]);
    final result = <String>[];
    for (final entry in asJsonList(value)) {
      if (entry is String && entry.isNotEmpty) {
        result.add(entry);
      } else if (entry is num) {
        result.add(entry.toString());
      }
    }
    return List<String>.unmodifiable(result);
  }

  Future<PageResult<Track>> likedSongs() async {
    final value = await callOperation('likedSongs', const <Object?>[]);
    return PageResult.tracks(value);
  }

  Future<PageResult<MediaItem>> likedAlbums() async {
    final value = await callOperation('likedAlbums', const <Object?>[]);
    return PageResult.fromJson(value, MediaKind.album);
  }

  Future<PlaybackSource> playback(
    Track track, {
    AudioQuality quality = AudioQuality.defaultQuality,
    bool alternative = false,
  }) async {
    final value = await callOperation(
      'playback',
      <Object?>[track.playbackPayload(), quality.wire, alternative],
    );
    return _playbackSource(value, track: track, quality: quality);
  }

  Future<PlaybackSource> preview(
    Track track, {
    AudioQuality quality = AudioQuality.defaultQuality,
    bool alternative = false,
  }) async {
    final value = await callOperation(
      'preview',
      <Object?>[track.playbackPayload(), quality.wire, alternative],
    );
    return _playbackSource(value, track: track, quality: quality);
  }

  PlaybackSource _playbackSource(
    Object? value, {
    required Track track,
    required AudioQuality quality,
  }) {
    final source = PlaybackSource.fromJson(value);
    if (source.url.isEmpty) {
      throw MusicFailure(
        kind: MusicFailureKind.previewUnavailable,
        message: '暂无可用播放地址（' + quality.wire + '）：' + track.title,
      );
    }
    if (!source.isPlayable) {
      throw const MusicFailure(
        kind: MusicFailureKind.upstreamFormat,
        message: '播放地址格式无效',
      );
    }
    return source;
  }

  Future<PageResult<Track>> trackPage(MediaItem item, int offset) async {
    final value = await callOperation('trackPage', <Object?>[item.playbackPayload(), offset]);
    return PageResult.tracks(value);
  }

  Future<PageResult<MediaItem>> catalog() async {
    final value = await callOperation('catalog', const <Object?>[]);
    return PageResult.fromJson(value, MediaKind.album);
  }

  Future<PageResult<MediaItem>> discover(
    String tab, {
    int offset = 0,
    String category = '',
  }) async {
    final third = tab == 'new-songs' ? category : category;
    final value = await callOperation('discover', <Object?>[tab, offset, third]);
    return PageResult.fromJson(value, _discoverKind(tab));
  }

  MediaKind _discoverKind(String tab) {
    switch (tab) {
      case 'playlists':
      case 'charts':
        return MediaKind.playlist;
      case 'albums':
        return MediaKind.album;
      default:
        return MediaKind.song;
    }
  }

  Future<List<MediaCategory>> categories() async {
    final value = await callOperation('categories', const <Object?>[]);
    final result = <MediaCategory>[];
    final raw = value is Map ? value['items'] : value;
    for (final entry in asJsonList(raw)) {
      final category = MediaCategory.fromJson(entry);
      if (category.name.isNotEmpty) {
        result.add(category);
      }
    }
    return List<MediaCategory>.unmodifiable(result);
  }

  Future<LyricDocument> lyrics(Track track) async {
    final value = await callOperation('lyrics', <Object?>[track.playbackPayload()]);
    if (value == null) {
      return LyricDocument.empty(track.provider);
    }
    return LyricDocument.fromJson(value);
  }

  Future<Map<String, Object?>> mutate(
    String route,
    Map<String, Object?> values,
  ) async {
    final value = await callOperation('mutate', <Object?>[route, values]);
    return asJsonMap(value) ?? const <String, Object?>{};
  }

  Future<String> subscriptionStatus(String kind, String id) async {
    final value = await callOperation('subscriptionStatus', <Object?>[kind, id]);
    return value is String ? value : 'unknown';
  }

  Future<Map<String, Object?>> capabilities() async {
    final value = await callOperation('capabilities', const <Object?>[]);
    return asJsonMap(value) ?? const <String, Object?>{};
  }

  Future<Map<String, Object?>> vip() async {
    final value = await callOperation('vip', const <Object?>[]);
    return asJsonMap(value) ?? const <String, Object?>{};
  }

  Future<Map<String, Object?>> requestOperation(
    String route,
    Map<String, Object?> params,
  ) async {
    final value = await callOperation('request', <Object?>[route, params]);
    return asJsonMap(value) ?? const <String, Object?>{};
  }
}

class _Pending {
  _Pending({
    required this.completer,
    required this.timer,
    required this.generation,
    required this.target,
    required this.cacheKey,
    required this.ttl,
    required this.allowedCodes,
    required this.adapted,
  });

  final Completer<Map<String, Object?>> completer;
  final Timer timer;
  final int generation;
  final String target;
  final String? cacheKey;
  final int ttl;
  final Set<int> allowedCodes;
  final bool adapted;
}

class _CacheEntry {
  const _CacheEntry({required this.body, required this.expiresAt});

  final Map<String, Object?> body;
  final DateTime expiresAt;
}
