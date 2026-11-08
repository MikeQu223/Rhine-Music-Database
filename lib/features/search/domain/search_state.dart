/// 检索页的单一不可变状态；UI 只读此状态并发送意图。
library;

import '../../../domain/models/library_item.dart';
import '../../../domain/music_failure.dart';
import '../../../domain/provider.dart';

const Object _unsetState = Object();

class SearchState {
  const SearchState({
    this.provider = MusicProvider.netease,
    this.kind = MediaKind.song,
    this.draft = '',
    this.keyword = '',
    this.items = const <MediaItem>[],
    this.total = 0,
    this.cursor = 0,
    this.more = false,
    this.loading = false,
    this.loadingMore = false,
    this.searched = false,
    this.cancelled = false,
    this.pageCount = 0,
    this.error = '',
    this.validationError = '',
    this.failure,
    this.retryAvailable = false,
  });

  final MusicProvider provider;
  final MediaKind kind;

  /// 输入框内容，可能包含尚未提交的 IME 组合文本。
  final String draft;

  /// 最近一次真正提交给网关的关键词。
  final String keyword;
  final List<MediaItem> items;
  final int total;

  /// 下一页起始偏移；按上游 rawCount 累计，不能用去重后的 items.length。
  final int cursor;
  final bool more;
  final bool loading;
  final bool loadingMore;
  final bool searched;

  /// 用户主动取消；不是错误，不显示错误面板，也不阻塞再次加载。
  final bool cancelled;
  final int pageCount;
  final String error;

  /// 关键词校验提示；不进入结果错误面板，也不清空已有结果。
  final String validationError;

  /// 最近一次失败的分类；用于选择图标/登录入口，不把错误降级成纯字符串。
  final MusicFailure? failure;
  final bool retryAvailable;

  bool get hasQuery => keyword.isNotEmpty;

  bool get hasResults => items.isNotEmpty;

  bool get isInitial =>
      !searched &&
      !loading &&
      !cancelled &&
      error.isEmpty &&
      validationError.isEmpty;

  bool get isEmptyResult =>
      searched &&
      !loading &&
      !cancelled &&
      error.isEmpty &&
      validationError.isEmpty &&
      items.isEmpty;

  int get resultCount => total >= items.length ? total : items.length;

  String get summary {
    if (loading) {
      return '正在搜索…';
    }
    if (validationError.isNotEmpty) {
      return validationError;
    }
    if (error.isNotEmpty) {
      return error;
    }
    if (cancelled && items.isEmpty) {
      return '检索已取消';
    }
    if (!searched) {
      return '输入关键词开始搜索';
    }
    if (items.isEmpty) {
      return '没有匹配的音乐';
    }
    return '找到 $resultCount 条结果';
  }

  SearchState copyWith({
    MusicProvider? provider,
    MediaKind? kind,
    String? draft,
    String? keyword,
    List<MediaItem>? items,
    int? total,
    int? cursor,
    bool? more,
    bool? loading,
    bool? loadingMore,
    bool? searched,
    bool? cancelled,
    int? pageCount,
    Object? error = _unsetState,
    Object? validationError = _unsetState,
    Object? failure = _unsetState,
    bool? retryAvailable,
  }) =>
      SearchState(
        provider: provider ?? this.provider,
        kind: kind ?? this.kind,
        draft: draft ?? this.draft,
        keyword: keyword ?? this.keyword,
        items: items ?? this.items,
        total: total ?? this.total,
        cursor: cursor ?? this.cursor,
        more: more ?? this.more,
        loading: loading ?? this.loading,
        loadingMore: loadingMore ?? this.loadingMore,
        searched: searched ?? this.searched,
        cancelled: cancelled ?? this.cancelled,
        pageCount: pageCount ?? this.pageCount,
        error: identical(error, _unsetState) ? this.error : (error as String? ?? ''),
        validationError: identical(validationError, _unsetState)
            ? this.validationError
            : (validationError as String? ?? ''),
        failure: identical(failure, _unsetState)
            ? this.failure
            : failure as MusicFailure?,
        retryAvailable: retryAvailable ?? this.retryAvailable,
      );
}
