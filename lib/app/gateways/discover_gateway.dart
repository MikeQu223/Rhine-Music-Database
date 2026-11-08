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
          final parsed = PageResult.fromJson(
            value,
            request.kind ?? MediaKind.song,
          );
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
