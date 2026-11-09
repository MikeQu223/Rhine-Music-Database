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
      onDone: () {
        // 流正常关闭同样意味着 Worker 进程已退出；不能让在途请求挂到 30 秒超时。
        if (!_disposed) {
          _failAll(MusicFailure.workerExited());
        }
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
  // QQ 会话按来源隔离：netease/kugou 的响应不能改写 QQ 的会话，
  // 也不能把 QQ 会话随其他来源的请求发出去。
  final Map<MusicProvider, List<Object?>> _qqSessionsByProvider =
      <MusicProvider, List<Object?>>{};
  final Map<String, Map<String, Object?>> _kugouByEdition =
      <String, Map<String, Object?>>{};

  /// 与 Qt Host::token 对齐：缓存 scope 必须取当前来源已登录的凭据，
  /// 不能只看构造参数，否则登录后仍按 guest 作用域共享缓存。
  String? get _scopeToken {
    if (_provider == MusicProvider.qq) {
      return _cookies['qqmusic_session'] ?? _token;
    }
    if (_provider == MusicProvider.kugou) {
      final credential = _kugouByEdition[_edition];
      final token = credential?['token'];
      if (token is String && token.isNotEmpty) {
        return token;
      }
      return _token;
    }
    return _cookies['MUSIC_U'] ?? _token;
  }

  int _cacheHits = 0;
  int _cacheMisses = 0;
  final List<String> _cacheLog = <String>[];
  StreamSubscription<BridgeEnvelope>? _subscription;
  bool _disposed = false;
  bool _closed = false;

  MusicProvider get provider => _provider;

  String get edition => _edition;

  int get generation => _generation;

  int get metadataRevision => _metadataRevision;

  Map<String, String> get cookies => Map<String, String>.unmodifiable(_cookies);

  String? get qqSession => _cookies['qqmusic_session'];

  /// 设备只会拿到不透明 key，真正的酷狗凭据留在内存里等待 CredentialStore 取走。
  List<String> get credentialKeys => List<String>.unmodifiable(_privateCredentials.keys);

  List<Object?> get qqSessions {
    final sessions = _qqSessionsByProvider[_provider];
    return List<Object?>.unmodifiable(sessions ?? const <Object?>[]);
  }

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
    _qqSessionsByProvider[_provider] =
        List<Object?>.unmodifiable(qqSessions);
    _bumpGeneration('恢复登录凭据');
  }

  /// 恢复酷狗凭据（只在内存中使用，不落明文文件）。
  void restoreKugouCredential(String edition, Map<String, Object?> credential) {
    _kugouByEdition[edition] = Map<String, Object?>.unmodifiable(credential);
    _bumpGeneration('恢复酷狗凭据');
  }

  /// 退出登录：作废在途请求并清空 cookie、QQ 会话与酷狗凭据。
  void clearSession({String reason = '退出登录'}) {
    _bumpGeneration(reason);
    _token = null;
    _cookies.clear();
    // cookie jar 是全局单桶：清 cookie 会连 QQ 登录 cookie 一起清掉，
    // 因此不能只删当前来源的会话桶，否则切回 QQ 时会把没有登录态的旧会话重新发出去。
    _qqSessionsByProvider.clear();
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
    void Function(int requestId)? onRequestId,
  }) =>
      request(
        route,
        params: params,
        adapted: false,
        allowedCodes: allowedCodes,
        cacheTtl: cacheTtl,
        dedupe: dedupe,
        timeout: timeout,
        onRequestId: onRequestId,
      );

  Future<Map<String, Object?>> request(
    String route, {
    Map<String, Object?> params = const <String, Object?>{},
    bool adapted = false,
    Set<int> allowedCodes = const <int>{200},
    int? cacheTtl,
    bool dedupe = true,
    Duration? timeout,
    void Function(int requestId)? onRequestId,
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
      scope: RouteTtl.scopeFor(_scopeToken),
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
      onRequestId: onRequestId,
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
    void Function(int requestId)? onRequestId,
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
    onRequestId?.call(id);
    final payload = <String, Object?>{
      'id': id,
      'route': target,
      'params': params,
    };
    final outgoingCookies = _outgoingCookies();
    if (outgoingCookies.isNotEmpty) {
      payload['cookies'] = outgoingCookies;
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
    // 先吸收 cookie：301/401/800 等失败响应也可能携带刷新或清空登录态的 Set-Cookie。
    _acceptCookies(envelope, target: pending.target);
    if (!pending.allowedCodes.contains(code)) {
      pending.completer.completeError(MusicFailure.fromBody(body));
      return;
    }
    if (pending.adapted && !body.containsKey('value')) {
      pending.completer.completeError(
        MusicFailure(kind: MusicFailureKind.upstreamFormat, message: '音乐服务返回缺少 data.value'),
      );
      return;
    }
    // 只有通过结构校验的 200 响应才允许进入 TTL 缓存，防止畸形值把空结果锁死一整个 TTL。
    if (code == 200 && pending.cacheKey != null && pending.ttl > 0) {
      _storeCache(pending.cacheKey!, body, pending.ttl);
    }
    pending.completer.complete(Map<String, Object?>.from(body));
  }

  void _acceptCookies(BridgeEnvelope envelope, {required String target}) {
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
    // 字段缺席 = 本条响应不涉及 QQ 会话；显式空数组 = 清空（退出登录）。
    // 只判 isNotEmpty 会让旧会话在退出后一直残留并随请求重发。
    if (envelope.hasQqSessions && _isQqTarget(target)) {
      _qqSessionsByProvider[MusicProvider.qq] =
          List<Object?>.unmodifiable(envelope.qqSessions);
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

  bool _isQqTarget(String target) {
    return target == '/qq' ||
        target.startsWith('/qq/') ||
        target == '/native/qq' ||
        target.startsWith('/native/qq/');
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
    if (_provider == MusicProvider.qq) {
      // QQ 请求必须始终显式携带会话数组（包括空数组）。worker 用
      // 「字段缺席」表示保留当前会话，用「明确数组」表示同步；退出登录后
      // 若省略该键，worker 会把旧会话继续带回来。
      final sessions =
          _qqSessionsByProvider[MusicProvider.qq] ?? const <Object?>[];
      result['__qqSessions'] = List<Object?>.from(sessions);
    }
    final kugou = _kugouByEdition[_edition];
    if (kugou != null && _provider == MusicProvider.kugou) {
      // Qt Host 只在 routeProvider 为 kugou 时把 __kugou 压平成当前 edition 的
      // 凭据对象；worker/kugou.cjs 直接读 cookies.__kugou.token，不能套 edition 层。
      result['__kugou'] = Map<String, Object?>.from(kugou);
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

  /// BridgeWatchdog 用它在 Worker/runtime 退出时结束在途请求，保留失败类型。
  void failPending(MusicFailure failure) => _failAll(failure);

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
    if (_closed) {
      return;
    }
    _closed = true;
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
    final rawUid = value[0];
    final uid = rawUid is String
        ? rawUid
        : rawUid is num && rawUid.isFinite
            ? rawUid.toInt().toString()
            : '';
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

  Future<PageResult<Track>> likedSongs({int offset = 0}) async {
    final value = await callOperation('likedSongs', <Object?>[offset]);
    return PageResult.tracks(value);
  }

  Future<PageResult<MediaItem>> likedAlbums({int offset = 0}) async {
    final value = await callOperation('likedAlbums', <Object?>[offset]);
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
    return _playbackSource(value, track: track, quality: quality, preview: false);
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
    return _playbackSource(value, track: track, quality: quality, preview: true);
  }

  PlaybackSource _playbackSource(
    Object? value, {
    required Track track,
    required AudioQuality quality,
    required bool preview,
  }) {
    final source = PlaybackSource.fromJson(value);
    if (source.url.isEmpty) {
      // playback 的空地址是上游协议缺值，不是「试听」；只有 preview 才应
      // 标记为试听不可用，避免把会员/版权问题误报成试听片段。
      throw MusicFailure(
        kind: preview ? MusicFailureKind.previewUnavailable : MusicFailureKind.upstreamFormat,
        message: (preview ? '暂无可用试听地址（' : '音乐服务未返回播放地址（') +
            quality.wire +
            '）：' +
            track.title,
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
    // 塞壬适配层返回 {songs, albums} 两个泳道（MusicBridge/client/siren.mjs），
    // Qt MusicSiren.cpp 也是分别读这两项，不存在 'items' 包装。
    final map = asJsonMap(value);
    if (map != null && (map.containsKey('songs') || map.containsKey('albums'))) {
      final songs = MediaItemCodec.tracks(map['songs']);
      final albums = MediaItemCodec.list(map['albums'], MediaKind.album);
      final items = <MediaItem>[...songs, ...albums];
      return PageResult<MediaItem>(
        items: List<MediaItem>.unmodifiable(items),
        total: items.length,
        rawCount: items.length,
        more: false,
      );
    }
    return PageResult.fromJson(value, MediaKind.album);
  }

  Future<PageResult<MediaItem>> discover(
    String tab, {
    int offset = 0,
    String category = '全部',
    String newSongArea = '5',
  }) async {
    // 网易云适配层没有 discover operation；发现页六类与分类必须走原始路由，
    // 与 Qt MusicDiscover.cpp 的分支保持一致。QQ/酷狗仍使用 typed operation。
    if (_provider == MusicProvider.netease) {
      return _neteaseDiscover(tab, offset, category);
    }
    // Qt MusicDiscover.cpp: 新歌榜的第三参是分区 id（默认 "5"），其余榜单才是分类。
    final third = tab == 'new-songs' ? newSongArea : category;
    final value = await callOperation('discover', <Object?>[tab, offset, third]);
    return PageResult.fromJson(value, _discoverKind(tab));
  }

  Future<PageResult<MediaItem>> _neteaseDiscover(
    String tab,
    int offset,
    String category,
  ) async {
    final spec = _neteaseDiscoverSpec(tab, offset, category);
    if (spec == null) {
      throw MusicFailure.unsupported('不支持的发现类别');
    }
    final body = await raw(spec.route, params: spec.params);
    Object? data = body[spec.field];
    if (spec.daily) {
      final daily = asJsonMap(asJsonMap(data)?['data']);
      data = daily?['dailySongs'] ?? body['recommend'];
    }
    final rawItems = asJsonList(data);
    final items = <MediaItem>[];
    for (final entry in rawItems) {
      final item = _neteaseRawItem(entry, spec.kind);
      if (item != null) {
        items.add(item);
      }
    }
    final more = spec.moreField == null ? false : asBool(body[spec.moreField!]);
    final pageCategory = asString(body['category']);
    return PageResult<MediaItem>(
      items: List<MediaItem>.unmodifiable(items),
      total: asInt(body['total']),
      rawCount: rawItems.length,
      more: more,
      category: pageCategory.isEmpty ? category : pageCategory,
    );
  }

  _NeteaseDiscoverSpec? _neteaseDiscoverSpec(
    String tab,
    int offset,
    String category,
  ) {
    switch (tab) {
      case 'playlists':
        return const _NeteaseDiscoverSpec(
          route: '/personalized',
          params: <String, Object?>{'limit': 30},
          field: 'result',
          kind: MediaKind.playlist,
        );
      case 'daily':
        return const _NeteaseDiscoverSpec(
          route: '/recommend/songs',
          field: 'data',
          kind: MediaKind.song,
          daily: true,
        );
      case 'charts':
        return const _NeteaseDiscoverSpec(
          route: '/toplist',
          field: 'list',
          kind: MediaKind.playlist,
        );
      case 'albums':
        return const _NeteaseDiscoverSpec(
          route: '/album/newest',
          field: 'albums',
          kind: MediaKind.album,
        );
      case 'categories':
        return _NeteaseDiscoverSpec(
          route: '/top/playlist',
          params: <String, Object?>{'cat': category, 'limit': 30, 'offset': offset},
          field: 'playlists',
          kind: MediaKind.playlist,
          moreField: 'more',
        );
      case 'artists':
        return _NeteaseDiscoverSpec(
          route: '/artist/sublist',
          params: <String, Object?>{'limit': 30, 'offset': offset},
          field: 'data',
          kind: MediaKind.artist,
          moreField: 'hasMore',
        );
      default:
        return null;
    }
  }

  /// MusicData::parse 的 Dart 版本：只接受数字/字符串 id 与字符串 name，
  /// 其余缺失字段用安全默认值，避免单条脏数据毁掉整页。
  MediaItem? _neteaseRawItem(Object? value, MediaKind kind) {
    final map = asJsonMap(value);
    if (map == null) {
      return null;
    }
    final id = _neteaseIdentifier(map['id']);
    final title = asString(map['name']);
    if (id == null || title.isEmpty) {
      return null;
    }
    final creator = asJsonMap(map['creator']) ?? const <String, Object?>{};
    final album = asJsonMap(map['al']) ??
        asJsonMap(map['album']) ??
        const <String, Object?>{};
    final artists = <Artist>[];
    Object? rawArtists = map['ar'];
    if (rawArtists == null) {
      rawArtists = map['artists'];
    }
    if (rawArtists == null && map['artist'] is Map) {
      rawArtists = <Object?>[map['artist']];
    }
    for (final entry in asJsonList(rawArtists)) {
      final artist = asJsonMap(entry);
      if (artist == null) {
        continue;
      }
      final name = asString(artist['name']);
      if (name.isEmpty) {
        continue;
      }
      artists.add(Artist(
        id: _neteaseIdentifier(artist['id']) ?? '',
        name: name,
      ));
    }
    final artistName = kind == MediaKind.playlist
        ? asString(creator['nickname'], '暂无创建者')
        : artists.map((entry) => entry.name).join(' / ');
    final publishTime = asInt(map['publishTime']);
    final extra = <String, Object?>{};
    if (kind == MediaKind.playlist) {
      extra['specialType'] = asInt(map['specialType']);
      extra['special'] = asInt(map['specialType']) == 5;
    }
    return MediaItem(
      provider: MusicProvider.netease.wire,
      kind: kind,
      id: id,
      title: title,
      artist: artistName,
      artists: List<Artist>.unmodifiable(artists),
      creatorId: _neteaseIdentifier(creator['userId']) ?? '',
      albumId: _neteaseIdentifier(album['id']) ?? '',
      album: asString(album['name']),
      cover: asString(
        map['picUrl'],
        asString(
          map['coverImgUrl'],
          asString(album['picUrl']),
        ),
      ),
      description: asString(
        map['description'],
        asString(map['briefDesc']),
      ),
      date: publishTime <= 0
          ? ''
          : DateTime.fromMillisecondsSinceEpoch(publishTime, isUtc: true)
              .toIso8601String()
              .substring(0, 10),
      duration: Duration(
        milliseconds: asInt(map['dt'], asInt(map['duration'])),
      ),
      trackCount: asInt(map['trackCount'], asInt(map['size'])),
      extra: Map<String, Object?>.unmodifiable(extra),
    );
  }

  String? _neteaseIdentifier(Object? value) {
    if (value is String && value.isNotEmpty) {
      return value;
    }
    if (value is num && value.isFinite) {
      return value.toInt().toString();
    }
    return null;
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
    if (_provider == MusicProvider.netease) {
      final body = await raw('/playlist/catlist');
      final result = <MediaCategory>[];
      for (final entry in asJsonList(body['sub'])) {
        final name = asString(asJsonMap(entry)?['name']);
        if (name.isNotEmpty) {
          result.add(MediaCategory(id: name, name: name));
        }
      }
      return List<MediaCategory>.unmodifiable(result);
    }
    final value = await callOperation('categories', const <Object?>[]);
    final result = <MediaCategory>[];
    final payload = value is Map ? value['items'] : value;
    for (final entry in asJsonList(payload)) {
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
    final result = asJsonMap(value);
    if (result == null) {
      // 写操作不能把空/畸形响应当成功；QQ 的 502 + writeAttempted 由上游分类处理。
      throw MusicFailure.writeUnconfirmed('写操作结果未确认，请刷新后重试');
    }
    return result;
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

/// 网易云发现原始路由的分派规格；params 与 Qt MusicDiscover 对齐。
class _NeteaseDiscoverSpec {
  const _NeteaseDiscoverSpec({
    required this.route,
    required this.field,
    required this.kind,
    this.params = const <String, Object?>{},
    this.moreField,
    this.daily = false,
  });

  final String route;
  final Map<String, Object?> params;
  final String field;
  final MediaKind kind;
  final String? moreField;
  final bool daily;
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
