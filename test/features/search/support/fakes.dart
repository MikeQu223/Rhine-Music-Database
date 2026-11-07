/// 检索测试的纯内存网关与数据构造器。
library;

import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/models/page_result.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/search/domain/search_gateway.dart';

class SearchRequest {
  const SearchRequest({
    required this.provider,
    required this.kind,
    required this.query,
    required this.offset,
  });

  final MusicProvider provider;
  final MediaKind kind;
  final String query;
  final int offset;

  @override
  String toString() =>
      'SearchRequest(provider: ' +
      provider.wire +
      ', kind: ' +
      kind.wire +
      ', query: ' +
      query +
      ', offset: ' +
      offset.toString() +
      ')';
}

typedef SearchHandler = Future<PageResult<MediaItem>> Function(
  SearchRequest request,
);

class FakeSearchGateway implements SearchGateway {
  FakeSearchGateway({this.handler});

  SearchHandler? handler;
  final List<SearchRequest> requests = <SearchRequest>[];

  @override
  Future<PageResult<MediaItem>> search({
    required MusicProvider provider,
    required MediaKind kind,
    required String query,
    int offset = 0,
  }) {
    final request = SearchRequest(
      provider: provider,
      kind: kind,
      query: query,
      offset: offset,
    );
    requests.add(request);
    final current = handler;
    if (current == null) {
      return Future<PageResult<MediaItem>>.value(
        const PageResult<MediaItem>(),
      );
    }
    return current(request);
  }
}

MediaItem searchItem(
  MediaKind kind,
  String id, {
  MusicProvider provider = MusicProvider.netease,
  String? title,
  String artist = '测试歌手',
}) =>
    MediaItem(
      provider: provider.wire,
      kind: kind,
      id: id,
      title: title ?? (kind.wire + id),
      artist: artist,
    );

PageResult<MediaItem> searchPage(
  List<MediaItem> items, {
  int? total,
  int? rawCount,
  bool more = false,
}) =>
    PageResult<MediaItem>(
      items: items,
      total: total ?? items.length,
      rawCount: rawCount ?? items.length,
      more: more,
    );

MusicFailure searchFailure(
  MusicFailureKind kind, {
  String message = '检索失败',
  Duration? retryAfter,
}) =>
    MusicFailure(
      kind: kind,
      message: message,
      retryAfter: retryAfter,
      retryable: kind == MusicFailureKind.network ||
          kind == MusicFailureKind.timeout,
    );
