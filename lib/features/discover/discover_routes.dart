import 'package:rhine_music_database/domain/domain.dart';

import 'discover_route.dart';
import 'discover_tab.dart';

/// 把发现页 tab 翻译成具体来源请求的接缝。
///
/// 控制器只依赖这一层抽象：网易云的原始路由与其它来源的 Bridge 操作各自
/// 实现自己的接缝，新增来源时不需要改控制器和页面。
abstract class DiscoverRouteSeam {
  const DiscoverRouteSeam();

  MusicProvider get provider;

  /// 该来源是否支持某个 tab；不支持的 tab 不渲染也不发请求。
  bool supports(DiscoverTab tab);

  /// 构造一页发现内容请求。
  DiscoverRequest page(
    DiscoverTab tab, {
    required int offset,
    required String category,
    required String area,
  });

  /// 构造分类列表请求。
  DiscoverRequest categories({int offset = 0});

  /// 当前来源可见的 tab（保持 [DiscoverTab.bar] 的顺序）。
  List<DiscoverTab> get tabs => DiscoverTab.visible(
        DiscoverTab.values.where(supports),
      );

  static DiscoverRouteSeam of(MusicProvider provider) {
    if (provider == MusicProvider.netease) {
      return const NeteaseDiscoverRouteSeam();
    }
    if (provider == MusicProvider.local) {
      return const LocalDiscoverRouteSeam();
    }
    return ApiDiscoverRouteSeam(provider);
  }
}

/// 非网易云来源：统一走 Bridge 的 `discover` / `categories` 操作。
///
/// 塞壬也走这条接缝；官网没有发现流，页面入口由 providerHasDiscover 关闭。
class ApiDiscoverRouteSeam extends DiscoverRouteSeam {
  // 注：适配器负责把原始 id 字符串化，并用解析前数组长度作为 rawCount。
  const ApiDiscoverRouteSeam(this.provider);

  @override
  final MusicProvider provider;

  /// 网易云专属 tab 不开放；猜你喜欢与新歌速递只有 QQ 有对应路由。
  @override
  bool supports(DiscoverTab tab) {
    if (tab.neteaseOnly) {
      return false;
    }
    if (tab == DiscoverTab.guess || tab == DiscoverTab.newSongs) {
      return provider == MusicProvider.qq;
    }
    return true;
  }

  @override
  DiscoverRequest page(
    DiscoverTab tab, {
    required int offset,
    required String category,
    required String area,
  }) {
    if (tab.local) {
      return DiscoverRequest.local(tab: tab, offset: offset);
    }
    return DiscoverRequest.api(
      tab: tab,
      offset: offset,
      operation: 'discover',
      args: <Object?>[tab.wire, offset, tab.usesArea ? area : category],
    );
  }

  @override
  DiscoverRequest categories({int offset = 0}) => const DiscoverRequest.api(
        tab: DiscoverTab.categories,
        offset: 0,
        operation: 'categories',
      );
}

/// 网易云：直接命中上游路由，响应字段与分页标记随请求一起声明。
class NeteaseDiscoverRouteSeam extends DiscoverRouteSeam {
  const NeteaseDiscoverRouteSeam();

  @override
  MusicProvider get provider => MusicProvider.netease;

  /// 网易云没有“猜你喜欢”路由；新歌速递只存在于其它来源的 discover 操作。
  @override
  bool supports(DiscoverTab tab) =>
      tab != DiscoverTab.guess && tab != DiscoverTab.newSongs;

  @override
  DiscoverRequest page(
    DiscoverTab tab, {
    required int offset,
    required String category,
    required String area,
  }) {
    switch (tab) {
      case DiscoverTab.playlists:
        return DiscoverRequest.raw(
          tab: tab,
          offset: offset,
          route: '/personalized',
          params: const <String, Object?>{'limit': 30},
          field: 'result',
          kind: MediaKind.playlist,
        );
      case DiscoverTab.daily:
        return DiscoverRequest.raw(
          tab: tab,
          offset: offset,
          route: '/recommend/songs',
          field: 'data.dailySongs',
          fallbackField: 'recommend',
          kind: MediaKind.song,
        );
      case DiscoverTab.charts:
        return DiscoverRequest.raw(
          tab: tab,
          offset: offset,
          route: '/toplist',
          field: 'list',
          kind: MediaKind.playlist,
        );
      case DiscoverTab.albums:
        return DiscoverRequest.raw(
          tab: tab,
          offset: offset,
          route: '/album/newest',
          field: 'albums',
          kind: MediaKind.album,
        );
      case DiscoverTab.categories:
        return DiscoverRequest.raw(
          tab: tab,
          offset: offset,
          route: '/top/playlist',
          params: <String, Object?>{
            'cat': category,
            'limit': 30,
            'offset': offset,
          },
          field: 'playlists',
          moreField: 'more',
          kind: MediaKind.playlist,
        );
      case DiscoverTab.artists:
        return DiscoverRequest.raw(
          tab: tab,
          offset: offset,
          route: '/artist/sublist',
          params: <String, Object?>{'limit': 30, 'offset': offset},
          field: 'data',
          moreField: 'hasMore',
          kind: MediaKind.artist,
        );
      case DiscoverTab.history:
        return DiscoverRequest.local(tab: tab, offset: offset);
      case DiscoverTab.guess:
      case DiscoverTab.newSongs:
        throw ArgumentError.value(tab, 'tab', '不支持的发现类别');
    }
  }

  @override
  DiscoverRequest categories({int offset = 0}) => const DiscoverRequest.raw(
        tab: DiscoverTab.categories,
        offset: 0,
        route: '/playlist/catlist',
        field: 'sub',
      );
}

/// 本地音乐：首版不可达（PlatformFeatures.localMusic = false），只保留最近播放。
class LocalDiscoverRouteSeam extends DiscoverRouteSeam {
  const LocalDiscoverRouteSeam();

  @override
  MusicProvider get provider => MusicProvider.local;

  @override
  bool supports(DiscoverTab tab) => tab.local;

  @override
  DiscoverRequest page(
    DiscoverTab tab, {
    required int offset,
    required String category,
    required String area,
  }) {
    if (!tab.local) {
      throw ArgumentError.value(tab, 'tab', '不支持的发现类别');
    }
    return DiscoverRequest.local(tab: tab, offset: offset);
  }

  @override
  DiscoverRequest categories({int offset = 0}) => throw UnsupportedError('本地音乐没有分类歌单');
}
