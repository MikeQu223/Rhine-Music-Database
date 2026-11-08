/// 路由 TTL 与缓存键，数值对齐 Qt/src/Host.cpp 的 lifetime()。
library;

import '../domain/provider.dart';

class RouteTtl {
  const RouteTtl._();

  /// 256 条缓存上限，与 Qt 一致。
  static const int maxEntries = 256;

  static int forNative(String operation) {
    switch (operation) {
      case 'songs':
      case 'wiki':
        return 86400;
      case 'detail':
      case 'artistAlbums':
        return 21600;
      case 'userPlaylists':
      case 'likedIDs':
      case 'likedSongs':
      case 'likedAlbums':
        return 60;
      case 'search':
      case 'categories':
        return 900;
      default:
        return 0;
    }
  }

  /// 原始路由按 provider 分组；返回 0 表示不缓存。
  static int forRaw(MusicProvider provider, String route) {
    if (provider == MusicProvider.qq) {
      final normalized = route.startsWith('/qq/') ? route.substring(3) : route;
      if (_qqWrites.contains(normalized) ||
          normalized.startsWith('/login/') ||
          normalized == '/logout' ||
          normalized == '/getMusicPlay') {
        return 0;
      }
      if (normalized.startsWith('/user/')) {
        return 60;
      }
      return 900;
    }
    if (provider == MusicProvider.kugou) {
      final normalized = route.startsWith('/kugou/') ? route.substring(6) : route;
      if (normalized.startsWith('/login/') ||
          normalized == '/song/url' ||
          normalized == '/register/dev') {
        return 0;
      }
      if (normalized.startsWith('/user/')) {
        return 60;
      }
      return 900;
    }
    if (provider != MusicProvider.netease) {
      return 0;
    }
    switch (route) {
      case '/song/detail':
      case '/song/wiki/summary':
        return 86400;
      case '/album':
      case '/artists':
      case '/artist/album':
        return 21600;
      case '/playlist/detail':
      case '/user/playlist':
      case '/likelist':
      case '/album/sublist':
      case '/artist/sublist':
        return 600;
      case '/user/account':
        return 1800;
      case '/personalized':
      case '/toplist':
      case '/album/newest':
      case '/top/playlist':
      case '/playlist/catlist':
        return 900;
      case '/recommend/songs':
        return 60;
      case '/search':
      case '/search/suggest':
        return 900;
      default:
        return 0;
    }
  }

  /// 前 8 条是 UI 层写语义（走 native mutate），后 8 条是 qq.mjs 实际发出的
  /// 网络写路由；Qt Host::lifetime 对两者都返回 0，禁止缓存与 in-flight 去重。
  static const Set<String> _qqWrites = <String>{
    '/like',
    '/playlist/create',
    '/playlist/name/update',
    '/playlist/delete',
    '/playlist/tracks',
    '/playlist/subscribe',
    '/album/sub',
    '/artist/sub',
    '/user/song/like',
    '/user/album/subscribe',
    '/user/playlist/subscribe',
    '/user/playlist/tracks',
    '/user/playlist/create',
    '/user/playlist/rename',
    '/user/playlist/delete',
    '/user/subscription-status',
  };

  /// 与 Host::cacheKey 相同：去掉 timestamp 后按稳定顺序生成键。
  static String cacheKey({
    required MusicProvider provider,
    required String edition,
    required String scope,
    required String route,
    required Map<String, Object?> params,
  }) {
    final filtered = <String, Object?>{};
    params.forEach((key, value) {
      if (key == 'timestamp') {
        return;
      }
      filtered[key] = value;
    });
    return provider.wire +
        '|' +
        edition +
        '|' +
        scope +
        '|' +
        route +
        '|' +
        canonicalJson(filtered);
  }

  /// 账号/游客隔离缓存：token 为空按 guest，否则哈希成一个短 scope。
  static String scopeFor(String? token) {
    if (token == null || token.isEmpty) {
      return 'guest';
    }
    var hash = 0;
    for (final unit in token.codeUnits) {
      hash = 0x1fffffff & (hash * 31 + unit);
    }
    return 'token-' + hash.toRadixString(16);
  }

  /// 稳定 JSON：对象键排序，去除空白，保证同一参数得到同一个缓存键。
  static String canonicalJson(Object? value) {
    final buffer = StringBuffer();
    _writeCanonical(value, buffer);
    return buffer.toString();
  }

  static void _writeCanonical(Object? value, StringBuffer buffer) {
    if (value == null) {
      buffer.write('null');
      return;
    }
    if (value is String) {
      buffer.write(_quote(value));
      return;
    }
    if (value is num || value is bool) {
      buffer.write(value.toString());
      return;
    }
    if (value is List) {
      buffer.write('[');
      for (var index = 0; index < value.length; index++) {
        if (index > 0) {
          buffer.write(',');
        }
        _writeCanonical(value[index], buffer);
      }
      buffer.write(']');
      return;
    }
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      buffer.write('{');
      for (var index = 0; index < keys.length; index++) {
        if (index > 0) {
          buffer.write(',');
        }
        final key = keys[index];
        buffer.write(_quote(key));
        buffer.write(':');
        _writeCanonical(value[key], buffer);
      }
      buffer.write('}');
      return;
    }
    buffer.write(_quote(value.toString()));
  }

  static String _quote(String value) {
    final escaped = value
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"')
        .replaceAll('\n', '\\n')
        .replaceAll('\r', '\\r')
        .replaceAll('\t', '\\t');
    return '"' + escaped + '"';
  }
}

/// 供日志与调试使用的缓存快照。
class CacheStats {
  const CacheStats({required this.hits, required this.misses, required this.entries});

  final int hits;
  final int misses;
  final int entries;
}
