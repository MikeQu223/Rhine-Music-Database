/// 个人库单个栏目的不可变分页状态。
library;

class LibraryPage<T> {
  const LibraryPage({
    this.items = const [],
    this.total = 0,
    this.cursor = 0,
    this.more = false,
    this.loaded = false,
    this.pageCount = 0,
  });

  final List<T> items;
  final int total;

  /// 下一页偏移；按上游 rawCount 累计，不能用去重后的 items.length。
  final int cursor;
  final bool more;
  final bool loaded;
  final int pageCount;

  bool get isEmpty => items.isEmpty;

  bool get isNotEmpty => items.isNotEmpty;

  int get length => items.length;

  LibraryPage<T> copyWith({
    List<T>? items,
    int? total,
    int? cursor,
    bool? more,
    bool? loaded,
    int? pageCount,
  }) =>
      LibraryPage<T>(
        items: items ?? this.items,
        total: total ?? this.total,
        cursor: cursor ?? this.cursor,
        more: more ?? this.more,
        loaded: loaded ?? this.loaded,
        pageCount: pageCount ?? this.pageCount,
      );
}
