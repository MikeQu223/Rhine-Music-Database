import 'dart:async';

import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/discover/discover_controller.dart';
import 'package:rhine_music_database/features/discover/discover_route.dart';

MediaItem buildDiscoverItem({
  String id = 'x1',
  MediaKind kind = MediaKind.playlist,
  String title = '条目',
  String provider = 'netease',
  String artist = '歌手',
  int trackCount = 0,
}) {
  return MediaItem(
    provider: provider,
    kind: kind,
    id: id,
    title: title,
    artist: artist,
    trackCount: trackCount,
  );
}

PageResult<MediaItem> buildPage({
  List<MediaItem> items = const <MediaItem>[],
  int? rawCount,
  bool more = false,
  List<DiscoverArea> areas = const <DiscoverArea>[],
}) {
  return PageResult<MediaItem>(
    items: items,
    rawCount: rawCount ?? items.length,
    more: more,
    areas: areas,
  );
}

/// 记录请求并按队列返回结果的发现页网关。
class FakeDiscoverGateway {
  FakeDiscoverGateway({
    List<PageResult<MediaItem>> pages = const <PageResult<MediaItem>>[],
    List<Object> failures = const <Object>[],
  })  : _pages = List<PageResult<MediaItem>>.of(pages),
        _failures = List<Object>.of(failures);

  final List<DiscoverRequest> requests = <DiscoverRequest>[];
  final List<PageResult<MediaItem>> _pages;
  final List<Object> _failures;

  Future<PageResult<MediaItem>> load(DiscoverRequest request) async {
    requests.add(request);
    if (_failures.isNotEmpty) {
      throw _failures.removeAt(0);
    }
    if (_pages.isEmpty) {
      return const PageResult<MediaItem>();
    }
    if (_pages.length == 1) {
      return _pages.first;
    }
    return _pages.removeAt(0);
  }
}

/// 手动控制完成时机的网关，用于验证竞态。
class ManualDiscoverGateway {
  final List<DiscoverRequest> requests = <DiscoverRequest>[];
  final List<Completer<PageResult<MediaItem>>> pending =
      <Completer<PageResult<MediaItem>>>[];

  Future<PageResult<MediaItem>> load(DiscoverRequest request) {
    requests.add(request);
    final completer = Completer<PageResult<MediaItem>>();
    pending.add(completer);
    return completer.future;
  }

  void complete(int index, PageResult<MediaItem> page) {
    pending[index].complete(page);
  }

  void fail(int index, Object error) {
    pending[index].completeError(error);
  }
}

class FakeCategoryGateway {
  FakeCategoryGateway({
    List<MediaCategory> values = const <MediaCategory>[],
    this.failure,
  }) : _values = List<MediaCategory>.of(values);

  final List<DiscoverRequest> requests = <DiscoverRequest>[];
  final List<MediaCategory> _values;
  final Object? failure;

  Future<List<MediaCategory>> load(DiscoverRequest request) async {
    requests.add(request);
    final error = failure;
    if (error != null) {
      throw error;
    }
    return List<MediaCategory>.unmodifiable(_values);
  }
}

DiscoverController buildDiscoverController({
  MusicProvider provider = MusicProvider.netease,
  FakeDiscoverGateway? gateway,
  FakeCategoryGateway? categories,
  DiscoverHistoryLoader? history,
  bool signedIn = false,
  String category = discoverAllCategory,
  String area = discoverDefaultArea,
}) {
  final pageGateway = gateway ?? FakeDiscoverGateway();
  return DiscoverController(
    provider: provider,
    loadPage: pageGateway.load,
    loadCategories: categories?.load,
    loadHistory: history,
    signedIn: signedIn,
    category: category,
    area: area,
  );
}