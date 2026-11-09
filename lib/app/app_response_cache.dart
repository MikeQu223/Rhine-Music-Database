/// 应用层响应缓存：只缓存可公开重建的元数据，绝不缓存凭据或播放地址。
///
/// 缓存键由“账号作用域（provider/edition/uid）+ 请求键”组成；账号或酷狗版本
/// 切换后旧条目不会再被读到，也不需要跨账号清理。写入变更由仓储适配器显式
/// invalidate 已发出过的键，避免下次打开页面看到旧列表。
library;

import 'dart:convert';

import '../cache/scoped_response_cache.dart';
import '../core/json.dart';
import '../domain/domain.dart';
import '../features/accounts/domain/account_scope.dart';
import '../features/discover/discover_route.dart';

/// 缓存存活时间：详情/维基较长，曲目页与个人库较短，分类页较长。
class ResponseCacheTtls {
  const ResponseCacheTtls._();

  static const Duration detail = Duration(hours: 12);
  static const Duration artistAlbums = Duration(hours: 6);
  static const Duration wiki = Duration(hours: 24);
  // 曲目页会被歌单增删改影响；TTL 与进程内失效登记互为兜底。
  static const Duration trackPage = Duration(minutes: 10);
  static const Duration libraryPage = Duration(minutes: 5);
  static const Duration discoverPage = Duration(minutes: 10);
  static const Duration discoverCategories = Duration(hours: 24);
  static const Duration searchPage = Duration(minutes: 5);
}

/// 作用域键：provider + 酷狗版本 + 当前账号 uid，三者任一变化都不共享缓存。
String responseCacheScopeKey(AccountScope scope, {String? uid}) {
  final String account = (uid ?? '').trim();
  return 'provider=' +
      scope.key +
      ';uid=' +
      (account.isEmpty ? 'anonymous' : account);
}

/// 请求键：参数顺序固定，不参与作用域判断。
///
/// 版本前缀随键格式变化；旧进程写下的键不会被新版本误读。
class ResponseCacheKeys {
  const ResponseCacheKeys._();

  static const String version = 'v2';

  static const String likedPrefix = version + '|library|liked|';
  static const String playlistsPrefix = version + '|library|playlists|';
  static const String albumsPrefix = version + '|library|albums|';
  static const String artistsPrefix = version + '|library|artists|';

  static String detail(MediaItem item) =>
      version + '|detail|' + item.provider + '|' + item.kind.wire + '|' + item.id;

  static String artistAlbums(String artistId, int offset) =>
      version + '|artist-albums|' + artistId + '|' + offset.toString();

  static String wiki(String id) => version + '|wiki|' + id;

  /// 曲目页包含 kind：同 provider 下 album/playlist/artist 的 id 可能相同。
  static String trackPagePrefix(MediaItem item) =>
      version +
      '|tracks|' +
      item.provider +
      '|' +
      item.kind.wire +
      '|' +
      item.id +
      '|';

  static String trackPage(MediaItem item, int offset) =>
      trackPagePrefix(item) + offset.toString();

  static String likedTracks(int offset) => likedPrefix + offset.toString();

  static String playlists(int offset) => playlistsPrefix + offset.toString();

  static String collectedAlbums(int offset) => albumsPrefix + offset.toString();

  static String collectedArtists(int offset) => artistsPrefix + offset.toString();

  static String playlistPrefix(String playlistId) =>
      version + '|library|playlist|' + playlistId + '|';

  static String playlistTracks(String playlistId, int offset) =>
      playlistPrefix(playlistId) + offset.toString();

  static String discover(DiscoverRequest request) => version + '|discover|' +
      _canonicalJson(<Object?>[
        request.mode.name,
        request.tab.wire,
        request.offset,
        request.operation,
        request.route,
        request.field,
        request.fallbackField,
        request.moreField,
        request.kind?.wire,
        request.args,
        request.params,
      ]);

  static const String discoverCategories = version + '|discover|categories';

  static String search(
    MusicProvider provider,
    MediaKind kind,
    String query,
    int offset,
  ) =>
      version + '|search|' +
      provider.wire +
      '|' +
      kind.wire +
      '|' +
      offset.toString() +
      '|' +
      query.length.toString() +
      '|' +
      query;
}

/// 规范化 JSON：Map 按 key 排序，保证相同请求得到同一个缓存键。
String _canonicalJson(Object? value) {
  if (value is Map) {
    final List<MapEntry<Object?, Object?>> entries =
        <MapEntry<Object?, Object?>>[...value.entries]
          ..sort((MapEntry<Object?, Object?> left, MapEntry<Object?, Object?> right) =>
              left.key.toString().compareTo(right.key.toString()));
    return '{' +
        entries
            .map((MapEntry<Object?, Object?> entry) =>
                jsonEncode(entry.key.toString()) +
                ':' +
                _canonicalJson(entry.value))
            .join(',') +
        '}';
  }
  if (value is Iterable) {
    return '[' + value.map(_canonicalJson).join(',') + ']';
  }
  try {
    return jsonEncode(value);
  } on JsonUnsupportedObjectError {
    // 发现页参数理论上都是 JSON 标量；出现不可编码对象时不能拖垮请求。
    // 用实例身份标记避免与其它不可编码值复用同键；该次请求只可能 miss。
    return '<unsupported:' +
        value.runtimeType.toString() +
        '@' +
        identityHashCode(value).toString() +
        '>';
  }
}

/// 永不写入磁盘的字段：播放直链、凭据与签名。键名统一小写比较。
const Set<String> _forbiddenCacheKeys = <String>{
  'url',
  'src',
  'cookie',
  'cookies',
  'token',
  'access_token',
  'refresh_token',
  'authorization',
  'password',
  'secret',
  'signature',
  'sign',
  'apikey',
  'api_key',
  'accesstoken',
  'refreshtoken',
  'session',
  'sessionid',
  'session_id',
  'credential',
  'credentials',
  'privatekey',
  'private_key',
  'accesskey',
  'access_key',
  'secretkey',
  'secret_key',
  'auth',
};

bool _isForbiddenCacheKey(String key) {
  final String lower = key.toLowerCase();
  if (_forbiddenCacheKeys.contains(lower)) {
    return true;
  }
  // 递归去掉所有 *Url 字段（playUrl/picUrl 等），保留封面字段 cover。
  return lower.endsWith('url') ||
      lower.endsWith('_url') ||
      lower.endsWith('token') ||
      lower.endsWith('secret') ||
      lower.endsWith('password') ||
      lower.endsWith('apikey') ||
      lower.endsWith('api_key') ||
      lower.endsWith('credential') ||
      lower.endsWith('credentials') ||
      lower.endsWith('sessionid') ||
      lower.endsWith('session_id');
}

Object? _sanitizeForCache(Object? value) {
  if (value is Map) {
    final Map<String, Object?> result = <String, Object?>{};
    value.forEach((Object? key, Object? item) {
      final String name = key.toString();
      if (_isForbiddenCacheKey(name)) {
        return;
      }
      result[name] = _sanitizeForCache(item);
    });
    return result;
  }
  if (value is Iterable) {
    return value.map(_sanitizeForCache).toList(growable: false);
  }
  return value;
}

/// 编码带凭据/直链清洗；extra 里的私有播放字段不会落盘。
Map<String, Object?> encodeMediaItem(MediaItem item) {
  final Object? sanitized = _sanitizeForCache(item.toJson());
  return asJsonMap(sanitized) ?? <String, Object?>{};
}

List<MediaItem> _decodeItems(Object? value) {
  final List<MediaItem> result = <MediaItem>[];
  for (final Object? entry in asJsonList(value)) {
    // fromJson 按 kind 还原 Track/Album/Playlist/ArtistItem 子类，UI 的
    // whereType<Track>() 不会因为缓存而丢曲目。
    final MediaItem? item = MediaItemCodec.fromJson(entry);
    if (item != null) {
      result.add(item);
    }
  }
  return List<MediaItem>.unmodifiable(result);
}

Object? encodeMediaPage(PageResult<MediaItem> page) => <String, Object?>{
      'items': page.items.map(encodeMediaItem).toList(growable: false),
      'total': page.total,
      'rawCount': page.rawCount,
      'more': page.more,
      'category': page.category,
      'areas': page.areas
          .map((DiscoverArea area) => _sanitizeForCache(area.toJson()))
          .toList(growable: false),
    };

PageResult<MediaItem> decodeMediaPage(Object? json) {
  final JsonMap? map = asJsonMap(json);
  if (map == null) {
    throw const FormatException('缓存的分页响应不是对象');
  }
  final List<DiscoverArea> areas = <DiscoverArea>[];
  for (final Object? entry in asJsonList(map['areas'])) {
    areas.add(DiscoverArea.fromJson(entry));
  }
  return PageResult<MediaItem>(
    items: _decodeItems(map['items']),
    total: asInt(map['total']),
    rawCount: asInt(map['rawCount']),
    more: asBool(map['more']),
    category: asString(map['category']),
    areas: List<DiscoverArea>.unmodifiable(areas),
  );
}

Object? encodeMediaCategories(List<MediaCategory> values) => values
    .map((MediaCategory value) => _sanitizeForCache(value.toJson()))
    .toList(growable: false);

List<MediaCategory> decodeMediaCategories(Object? json) => List<MediaCategory>.unmodifiable(
      asJsonList(json).map(MediaCategory.fromJson),
    );

/// 曲目分页：解码后仍保留 Track 子类。
PageResult<Track> decodeTrackPage(Object? json) {
  final PageResult<MediaItem> page = decodeMediaPage(json);
  return PageResult<Track>(
    items: page.items.whereType<Track>().toList(growable: false),
    total: page.total,
    rawCount: page.rawCount,
    more: page.more,
  );
}

Object? encodeDetailResult(DetailResult value) => <String, Object?>{
      'value': value.value == null ? null : encodeMediaItem(value.value!),
      'tracks':
          value.tracks.map((Track track) => encodeMediaItem(track)).toList(growable: false),
    };

DetailResult decodeDetailResult(Object? json) {
  final JsonMap? map = asJsonMap(json);
  if (map == null) {
    throw const FormatException('缓存的详情响应不是对象');
  }
  final Object? rawValue = map['value'];
  final MediaItem? value =
      rawValue == null ? null : MediaItemCodec.fromJson(rawValue);
  final List<Track> tracks =
      _decodeItems(map['tracks']).whereType<Track>().toList(growable: false);
  // extras 没有消费者且可能夹带平台私有数据，缓存层固定丢弃。
  return DetailResult(value: value, tracks: tracks);
}

/// 面向适配器的薄封装：统一作用域键、记录本进程发出的键，并把失效失败降级为日志。
class ResponseCacheClient {
  ResponseCacheClient({
    required this.cache,
    required this.scopeKeyOf,
    this.log,
  });

  final ScopedResponseCache cache;
  final String Function(AccountScope scope) scopeKeyOf;
  final void Function(String message)? log;

  /// 本进程已发出的缓存键，按作用域分组；写操作只失效这些键。
  final Map<String, Set<String>> _issuedKeys = <String, Set<String>>{};

  /// 单作用域登记上限；超出后丢弃最早登记的键，仅影响失效覆盖率，
  /// 磁盘条目仍由 TTL 兜底，不会无限增长。
  static const int _maxIssuedKeysPerScope = 512;

  void _remember(String scopeKey, String key) {
    final Set<String> keys = _issuedKeys.putIfAbsent(scopeKey, () => <String>{});
    if (!keys.contains(key) && keys.length >= _maxIssuedKeysPerScope) {
      keys.remove(keys.first);
    }
    keys.add(key);
  }

  void _forget(String scopeKey, String key) {
    final Set<String>? keys = _issuedKeys[scopeKey];
    if (keys == null) {
      return;
    }
    keys.remove(key);
    if (keys.isEmpty) {
      _issuedKeys.remove(scopeKey);
    }
  }

  Future<T> readThrough<T>({
    required AccountScope scope,
    required String key,
    required Duration ttl,
    required T Function(Object? json) decode,
    required Object? Function(T value) encode,
    required Future<T> Function() load,
  }) {
    final String scopeKey = scopeKeyOf(scope);
    _remember(scopeKey, key);
    return cache.readThrough<T>(
      scopeKey: scopeKey,
      key: key,
      ttl: ttl,
      decode: decode,
      encode: encode,
      load: load,
    );
  }

  /// 清空该 helper 的整个 store；生产入口为响应缓存单独开 namespace，
  /// 不与歌词 store 共用。清理成功后才丢弃本进程的键登记。
  Future<void> clear() async {
    await cache.clear();
    _issuedKeys.clear();
  }

  /// 写入变更后失效指定键；清理失败只记录并保留登记，供下一次写操作重试。
  Future<bool> invalidate(AccountScope scope, String key) async {
    final String scopeKey = scopeKeyOf(scope);
    try {
      await cache.invalidate(scopeKey: scopeKey, key: key);
      _forget(scopeKey, key);
      return true;
    } catch (error) {
      log?.call('response-cache.invalidate-failed ' + key + ': ' + error.toString());
      return false;
    }
  }

  /// 失效本进程发出过、且以 [prefix] 开头的作用域内键；返回成功数量。
  Future<int> invalidatePrefix(AccountScope scope, String prefix) async {
    final String scopeKey = scopeKeyOf(scope);
    final Set<String>? keys = _issuedKeys[scopeKey];
    if (keys == null || keys.isEmpty) {
      return 0;
    }
    final List<String> matched = keys
        .where((String key) => key.startsWith(prefix))
        .toList(growable: false);
    var invalidated = 0;
    for (final String key in matched) {
      if (await invalidate(scope, key)) {
        invalidated++;
      }
    }
    return invalidated;
  }
}
