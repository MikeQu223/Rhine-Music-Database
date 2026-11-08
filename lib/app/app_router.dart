/// 应用路由：所有二级页面都推在 shell 之上，返回时 shell 的 tab 与滚动位置保持不变。
library;

import 'package:flutter/material.dart';

import '../domain/domain.dart';
import '../features/accounts/accounts.dart';
import '../features/content/content.dart';
import '../features/lyrics/lyrics_controller.dart';
import '../features/queue/queue.dart';
import '../legal/rhine_licenses.dart';
import '../ui/core/motion/rhine_transitions.dart';
import 'app_detail_page_host.dart';
import 'app_pages.dart';

typedef DetailPageBuilder = Widget Function(MediaItem item);

/// 宿主打开二级页面的唯一入口；组合根注入页面构造器，避免路由反向依赖控制器。
class AppRouter {
  AppRouter({required this.navigatorKey});

  final GlobalKey<NavigatorState> navigatorKey;
  DetailPageBuilder? detailBuilder;

  /// 封面解码入口：生产组合根注入磁盘缓存 provider，缺失时退化为网络 provider。
  ImageProvider<Object>? Function(String url)? coverProvider;

  NavigatorState? get _navigator => navigatorKey.currentState;
  BuildContext? get context => navigatorKey.currentContext;

  Future<T?> push<T>(Widget page) async {
    final NavigatorState? navigator = _navigator;
    if (navigator == null) {
      return null;
    }
    return navigator.push<T>(RhinePageRoute<T>(builder: (_) => page));
  }

  Future<void> openItem(MediaItem item) async {
    final DetailPageBuilder? builder = detailBuilder;
    if (builder == null) {
      return;
    }
    await push<void>(builder(item));
  }

  Future<void> openArtist(Artist artist, {required String provider}) => openItem(
        ArtistItem(provider: provider, id: artist.id, title: artist.name),
      );

  Future<void> openAlbum(Album album) => openItem(album);

  Future<void> openCover(MediaItem item) async {
    if (item.cover.isEmpty) {
      return;
    }
    final ImageProvider<Object>? provided = coverProvider?.call(item.cover);
    // 注入了缓存 provider 却拒绝该 URL（非 http(s) 等）时不触网；
    // 只有未注入 provider 的测试/极简组合才退回 NetworkImage。
    if (coverProvider != null && provided == null) {
      return;
    }
    await push<void>(
      CoverViewerPage(
        title: item.title,
        subtitle: item.artistsLabel,
        image: provided ?? NetworkImage(item.cover),
      ),
    );
  }

  Future<void> openAccounts(SessionController session) async {
    await push<void>(AccountsScreen(session: session));
  }

  /// 开源许可页自身会防御性注册许可文本，入口不依赖 main 的注册顺序。
  Future<void> openLicenses() => push<void>(const RhineLicensePage());

  Future<void> openQueue(
    PlaybackQueueController controller, {
    ValueChanged<int>? onSelect,
    VoidCallback? onClearUpcoming,
  }) async {
    await push<void>(
      QueuePage(
        controller: controller,
        onSelect: onSelect,
        onClearUpcoming: onClearUpcoming,
      ),
    );
  }

  Future<void> openLyrics(
    LyricsController controller, {
    Track? track,
    ValueChanged<Duration>? onSeek,
  }) async {
    await push<void>(
      LyricsPage(controller: controller, track: track, onSeek: onSeek),
    );
  }
}
