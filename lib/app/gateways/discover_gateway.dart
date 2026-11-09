/// 发现页端口的生产适配器：把 [DiscoverRequest] 的描述转成受租约保护的网关调用。
///
/// 本地播放历史属于应用层数据，这里明确报不支持，绝不假装成远端空页；
/// api/raw 两种远端形态照旧执行，解析规则与旧组合根一致。
library;

import '../../core/json.dart';
import '../../data/repositories/gateway_repositories.dart';
import '../../domain/domain.dart';
import '../../features/accounts/domain/account_scope.dart';
import '../../features/discover/discover_route.dart';
import 'gateway_runtime.dart';

class BridgeDiscoverGateway {
  BridgeDiscoverGateway(this._runtime);

  final GatewayRuntime _runtime;

  Future<PageResult<MediaItem>> page(
    DiscoverRequest request, {
    required AccountScope scope,
  }) {
    switch (request.mode) {
      case DiscoverRouteMode.local:
        throw MusicFailure.unsupported('本地播放历史由应用层直接提供');
      case DiscoverRouteMode.api:
        final third = request.args.length > 2 ? request.args[2] : null;
        final areaTab = request.tab.usesArea;
        return _runtime.withGateway(
          scope,
          (gateway) => gateway.discover(
            request.tab.wire,
            offset: request.offset,
            category: areaTab || third is! String || third.isEmpty
                ? '全部'
                : third,
            newSongArea: areaTab && third is String && third.isNotEmpty
                ? third
                : '5',
          ),
        );
      case DiscoverRouteMode.raw:
        final route = request.route ?? '';
        if (route.isEmpty) {
          return Future<PageResult<MediaItem>>.value(
            const PageResult<MediaItem>(),
          );
        }
        return _runtime.withGateway(scope, (gateway) async {
          final body = await gateway.raw(
            route,
            params: request.params,
            dedupe: false,
          );
          var value = _lookup(body, request.field);
          final fallback = request.fallbackField;
          if (!_hasItems(value) && fallback != null) {
            value = _lookup(body, fallback);
          }
          final kind = request.kind ?? MediaKind.song;
          // 网易云原始路由直接返回条目数组（result/playlists/albums/data…），
          // 不是带 items/total 包装的分页 Map；交给 PageResult.fromJson 会解成空页。
          final parsed = value is List
              ? _rawListPage(value, body, kind)
              : PageResult.fromJson(value, kind);
          final moreField = request.moreField;
          if (moreField == null) {
            return parsed;
          }
          final more = parsed.more || _truthy(_lookup(body, moreField));
          return parsed.copyWith(more: more);
        });
    }
  }

  Future<List<MediaCategory>> categories(AccountScope scope) =>
      _runtime.withGateway(
        scope,
        (gateway) => GatewayDiscoverRepository(gateway).categories(),
      );

  /// 原始路由的条目数组 → 分页结果。
  ///
  /// total 只取上游真实字段（多数路由没有，保持 0）；rawCount 是本次实际返回
  /// 的条目数（与 Qt MusicDiscover::accept 同口径）；more 留给调用方的
  /// moreField 再叠加，这里不猜测。
  static PageResult<MediaItem> _rawListPage(
    List<Object?> values,
    Object? body,
    MediaKind kind,
  ) {
    final items = <MediaItem>[];
    for (final entry in values) {
      final item = _rawItem(entry, kind);
      if (item != null) {
        items.add(item);
      }
    }
    return PageResult<MediaItem>(
      items: List<MediaItem>.unmodifiable(items),
      total: asInt(asJsonMap(body)?['total']),
      rawCount: values.length,
      more: false,
    );
  }

  /// 网易云原始条目归一（Qt MusicData::parse 与 MusicGateway 网易云适配同口径）：
  /// id 允许数字或字符串，标题取 name，ar/al/creator 等原始字段翻译成公共条目
  /// JSON 后仍交给 [MediaItemCodec] 复核，单条脏数据只丢自己。
  static MediaItem? _rawItem(Object? value, MediaKind kind) {
    final map = asJsonMap(value);
    if (map == null) {
      return null;
    }
    final id = _identifier(map['id']);
    final title = asString(map['name']);
    if (id == null || title.isEmpty) {
      return null;
    }
    final creator = asJsonMap(map['creator']) ?? const <String, Object?>{};
    final album = asJsonMap(map['al']) ??
        asJsonMap(map['album']) ??
        const <String, Object?>{};
    var rawArtists = map['ar'] ?? map['artists'];
    if (rawArtists == null && map['artist'] is Map) {
      rawArtists = <Object?>[map['artist']];
    }
    final artists = <Artist>[];
    for (final entry in asJsonList(rawArtists)) {
      final artist = asJsonMap(entry);
      final name = asString(artist?['name']);
      if (artist == null || name.isEmpty) {
        continue;
      }
      artists.add(Artist(id: _identifier(artist['id']) ?? '', name: name));
    }
    final publishTime = asInt(map['publishTime']);
    final canonical = <String, Object?>{
      'provider': MusicProvider.netease.wire,
      'id': id,
      'title': title,
      'artist': kind == MediaKind.playlist
          ? asString(creator['nickname'], '暂无创建者')
          : artists.map((entry) => entry.name).join(' / '),
      'artists': artists
          .map((entry) => entry.toJson())
          .toList(growable: false),
      'creatorID': _identifier(creator['userId']) ?? '',
      'albumID': _identifier(album['id']) ?? '',
      'album': asString(album['name']),
      'cover': asString(
        map['picUrl'],
        asString(map['coverImgUrl'], asString(album['picUrl'])),
      ),
      'description': asString(map['description'], asString(map['briefDesc'])),
      'date': publishTime <= 0
          ? ''
          : DateTime.fromMillisecondsSinceEpoch(publishTime, isUtc: true)
              .toIso8601String()
              .substring(0, 10),
      'duration': asInt(map['dt'], asInt(map['duration'])),
      'trackCount': asInt(map['trackCount'], asInt(map['size'])),
      if (kind == MediaKind.playlist) ...<String, Object?>{
        'specialType': asInt(map['specialType']),
        'special': asInt(map['specialType']) == 5,
      },
    };
    return MediaItemCodec.parse(canonical, kind);
  }

  static String? _identifier(Object? value) {
    if (value is String && value.isNotEmpty) {
      return value;
    }
    if (value is num && value.isFinite) {
      return value.toInt().toString();
    }
    return null;
  }

  static bool _hasItems(Object? value) {
    if (value is List) {
      return value.isNotEmpty;
    }
    if (value is Map) {
      return value.isNotEmpty;
    }
    return value != null;
  }

  static bool _truthy(Object? value) {
    if (value is bool) {
      return value;
    }
    if (value is num) {
      return value != 0;
    }
    if (value is String) {
      return value == 'true' || value == '1';
    }
    return false;
  }

  static Object? _lookup(Object? body, String? path) {
    if (path == null || path.isEmpty) {
      return body;
    }
    Object? node = body;
    for (final segment in path.split('.')) {
      final map = asJsonMap(node);
      if (map == null) {
        return null;
      }
      node = map[segment];
    }
    return node;
  }
}
