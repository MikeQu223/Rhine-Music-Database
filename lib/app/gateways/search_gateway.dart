/// 搜索端口的生产适配器：先按平台限制校验关键词，再在目标作用域的租约内搜索。
library;

import '../../data/repositories/gateway_repositories.dart';
import '../../domain/models/library_item.dart';
import '../../domain/models/page_result.dart';
import '../../domain/music_failure.dart';
import '../../domain/provider.dart';
import '../../features/accounts/domain/account_scope.dart';
import '../../features/search/domain/search_gateway.dart';
import '../../features/search/domain/search_limits.dart';
import 'gateway_runtime.dart';

/// 把 `SearchGateway` 接到桥接运行时。
///
/// 校验顺序与 UI 层一致：空串/超长先失败，不触碰桥接通道；本地来源直接拒绝。
/// 搜索在 [GatewayRuntime.withGateway] 的租约内执行，酷狗固定标准版，
/// 保证请求不会落到别的账号或别的酷狗版本上。
class BridgeSearchGateway implements SearchGateway {
  BridgeSearchGateway(this._runtime);

  final GatewayRuntime _runtime;

  @override
  Future<PageResult<MediaItem>> search({
    required MusicProvider provider,
    required MediaKind kind,
    required String query,
    int offset = 0,
  }) async {
    if (provider == MusicProvider.local) {
      throw MusicFailure.unsupported('当前版本不支持本地音乐');
    }
    final normalized = normalizeSearchQuery(query);
    final invalid = validateSearchQuery(normalized, provider);
    if (invalid != null) {
      throw MusicFailure(kind: MusicFailureKind.provider, message: invalid);
    }
    if (offset < 0) {
      throw const MusicFailure(
        kind: MusicFailureKind.provider,
        message: '搜索起始位置无效',
      );
    }
    return _runtime.withGateway(
      AccountScope.forProvider(provider),
      (gateway) => GatewaySearchRepository(gateway).search(
        normalized,
        kind: kind,
        offset: offset,
      ),
    );
  }
}
