import 'package:rhine_music_database/domain/domain.dart';

import 'discover_tab.dart';

/// 发现页请求的形态：Bridge 操作 / 网易云原始路由 / 本地数据。
enum DiscoverRouteMode { api, raw, local }

/// 路由接缝产出的请求声明。
///
/// 只描述“去哪取、取什么、怎么解析”，不携带传输实现；真正的调用由注入的
/// 网关（[DiscoverPageLoader]）执行。这样来源差异留在接缝层，控制器与页面
/// 不需要知道网易云用 /personalized 还是其它来源用 discover 操作。
class DiscoverRequest {
  /// 非网易云来源：走 Bridge 的 `discover` / `categories` 操作。
  const DiscoverRequest.api({
    required this.tab,
    required this.offset,
    required this.operation,
    this.args = const <Object?>[],
  })  : mode = DiscoverRouteMode.api,
        route = null,
        params = const <String, Object?>{},
        field = null,
        fallbackField = null,
        moreField = null,
        kind = null;

  /// 网易云：直接命中上游路由，并声明响应体字段。
  const DiscoverRequest.raw({
    required this.tab,
    required this.offset,
    required this.route,
    this.params = const <String, Object?>{},
    this.field,
    this.fallbackField,
    this.moreField,
    this.kind,
  })  : mode = DiscoverRouteMode.raw,
        operation = null,
        args = const <Object?>[];

  /// 本地播放历史：由宿主注入的历史读取器直接给出条目。
  const DiscoverRequest.local({required this.tab, this.offset = 0})
      : mode = DiscoverRouteMode.local,
        operation = null,
        args = const <Object?>[],
        route = null,
        params = const <String, Object?>{},
        field = null,
        fallbackField = null,
        moreField = null,
        kind = null;

  final DiscoverRouteMode mode;
  final DiscoverTab tab;
  final int offset;

  /// [DiscoverRouteMode.api] 的操作名。
  final String? operation;

  /// [DiscoverRouteMode.api] 的位置参数，对齐 Bridge 的 `params.args`。
  final List<Object?> args;

  /// [DiscoverRouteMode.raw] 的上游路由。
  final String? route;

  /// [DiscoverRouteMode.raw] 的查询参数。
  final Map<String, Object?> params;

  /// 响应体中条目数组的字段名；支持点号路径。
  final String? field;

  /// 主字段为空时尝试的备用字段（每日推荐的 `data.dailySongs` 与 `recommend`）。
  final String? fallbackField;

  /// 响应体中 `more` 标记的字段名（`more` / `hasMore`）。
  final String? moreField;

  /// 条目类型；分类列表为 null。
  final MediaKind? kind;

  bool get isLocal => mode == DiscoverRouteMode.local;

  bool get isAppendable => mode != DiscoverRouteMode.local;

  /// 调试与测试用的稳定摘要，不参与相等性判断。
  @override
  String toString() {
    switch (mode) {
      case DiscoverRouteMode.api:
        return 'DiscoverRequest.api($operation, ${tab.wire}, offset: $offset, args: $args)';
      case DiscoverRouteMode.raw:
        return 'DiscoverRequest.raw($route, ${tab.wire}, offset: $offset, field: $field)';
      case DiscoverRouteMode.local:
        return 'DiscoverRequest.local(${tab.wire}, offset: $offset)';
    }
  }
}
