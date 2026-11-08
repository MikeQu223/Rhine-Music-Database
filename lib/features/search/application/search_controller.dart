/// 检索页控制器：四类分页、去重、乱序保护与断网重试。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../domain/models/library_item.dart';
import '../../../domain/models/page_result.dart';
import '../../../domain/music_failure.dart';
import '../../../domain/provider.dart';
import '../domain/search_gateway.dart';
import '../domain/search_limits.dart';
import '../domain/search_state.dart';

class SearchController extends ChangeNotifier {
  SearchController({
    required SearchGateway gateway,
    MusicProvider provider = MusicProvider.netease,
    this.onAuthExpired,
  })  : _gateway = gateway,
        _state = SearchState(provider: provider);

  final SearchGateway _gateway;

  /// 检索发现登录失效时通知会话层；本 feature 不直接清账号缓存。
  final void Function()? onAuthExpired;

  SearchState _state;
  int _generation = 0;
  bool _disposed = false;

  SearchState get state => _state;

  MusicProvider get provider => _state.provider;

  MediaKind get kind => _state.kind;

  int get maxQueryLength => searchQueryLimit(_state.provider);

  bool get canLoadMore =>
      _state.more &&
      !_state.loading &&
      !_state.loadingMore &&
      _state.searched &&
      _state.keyword.isNotEmpty &&
      _state.error.isEmpty;

  /// 仅供输入框使用；IME 组合期间也只更新草稿，绝不触发请求。
  void updateDraft(String value) {
    if (_disposed || value == _state.draft) {
      return;
    }
    _state = _state.copyWith(
      draft: value,
      validationError: '',
      cancelled: false,
    );
    _notify();
  }

  /// 切换四类结果时取消当前请求。若已提交关键词且草稿未改动，自动重查。
  void selectKind(MediaKind next) {
    if (_disposed || next == _state.kind) {
      return;
    }
    final committed = _state.keyword;
    final draft = _state.draft;
    _generation++;
    _state = _state.copyWith(
      kind: next,
      keyword: '',
      items: const <MediaItem>[],
      total: 0,
      cursor: 0,
      more: false,
      loading: false,
      loadingMore: false,
      searched: false,
      cancelled: false,
      pageCount: 0,
      error: '',
      validationError: '',
      failure: null,
      retryAvailable: false,
    );
    _notify();
    if (committed.isNotEmpty && normalizeSearchQuery(draft) == committed) {
      unawaited(_startSearch(committed, updateDraft: false));
    }
  }

  /// 平台切换时清空旧平台结果，避免跨平台串数据。
  void setProvider(MusicProvider next) {
    if (_disposed || next == _state.provider) {
      return;
    }
    _generation++;
    _state = SearchState(provider: next);
    _notify();
  }

  Future<void> search([String? raw]) async {
    if (_disposed) {
      return;
    }
    final normalized = normalizeSearchQuery(raw ?? _state.draft);
    final validation = validateSearchQuery(normalized, _state.provider);
    if (validation != null) {
      _generation++;
      _state = _state.copyWith(
        draft: raw ?? _state.draft,
        loading: false,
        loadingMore: false,
        validationError: validation,
        error: '',
        cancelled: false,
        failure: null,
        retryAvailable: false,
      );
      _notify();
      return;
    }

    final sameQuery = _state.keyword == normalized;
    if (_state.loading && sameQuery) {
      return;
    }
    if (!_state.loading &&
        sameQuery &&
        _state.searched &&
        _state.items.isNotEmpty &&
        _state.error.isEmpty) {
      return;
    }
    await _startSearch(normalized, updateDraft: true);
  }

  Future<void> loadMore() async {
    if (!canLoadMore) {
      return;
    }
    await _loadMore(force: false);
  }

  Future<void> retry() async {
    if (_disposed || !_state.retryAvailable) {
      return;
    }
    if (_state.items.isEmpty) {
      await search();
      return;
    }
    await _loadMore(force: true);
  }

  void clear() {
    if (_disposed) {
      return;
    }
    _generation++;
    _state = SearchState(provider: _state.provider, kind: _state.kind);
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }

  Future<void> _startSearch(String query, {required bool updateDraft}) async {
    final token = ++_generation;
    _state = _state.copyWith(
      draft: updateDraft ? query : _state.draft,
      keyword: query,
      items: const <MediaItem>[],
      total: 0,
      cursor: 0,
      more: false,
      loading: true,
      loadingMore: false,
      searched: true,
      cancelled: false,
      pageCount: 0,
      error: '',
      validationError: '',
      failure: null,
      retryAvailable: false,
    );
    _notify();

    try {
      final page = await _gateway.search(
        provider: _state.provider,
        kind: _state.kind,
        query: query,
        offset: 0,
      );
      if (!_isCurrent(token)) {
        return;
      }
      _applyPage(page, offset: 0, reset: true);
    } catch (error) {
      if (!_isCurrent(token)) {
        return;
      }
      _handleFailure(error);
    }
  }

  Future<void> _loadMore({required bool force}) async {
    if (_disposed ||
        _state.loading ||
        _state.loadingMore ||
        !_state.searched ||
        _state.keyword.isEmpty) {
      return;
    }
    if (!_state.more) {
      return;
    }
    if (!force && _state.error.isNotEmpty) {
      return;
    }
    final offset = _state.cursor;
    final token = ++_generation;
    _state = _state.copyWith(
      loadingMore: true,
      cancelled: false,
      error: '',
      validationError: '',
      failure: null,
      retryAvailable: false,
    );
    _notify();

    try {
      final page = await _gateway.search(
        provider: _state.provider,
        kind: _state.kind,
        query: _state.keyword,
        offset: offset,
      );
      if (!_isCurrent(token)) {
        return;
      }
      _applyPage(page, offset: offset, reset: false);
    } catch (error) {
      if (!_isCurrent(token)) {
        return;
      }
      _handleFailure(error);
    }
  }

  void _applyPage(
    PageResult<MediaItem> page, {
    required int offset,
    required bool reset,
  }) {
    if (_disposed) {
      return;
    }
    final base = reset ? const <MediaItem>[] : _state.items;
    final merged = _dedupe(<MediaItem>[...base, ...page.items]);
    final rawCount = page.rawCount > 0 ? page.rawCount : page.items.length;
    final cursor = offset + rawCount;
    final reportedTotal = page.total > 0 ? page.total : _state.total;
    final total = reportedTotal > merged.length ? reportedTotal : merged.length;
    final hasMore = page.more && page.items.isNotEmpty;

    _state = _state.copyWith(
      items: List<MediaItem>.unmodifiable(merged),
      total: total,
      cursor: cursor,
      more: hasMore,
      loading: false,
      loadingMore: false,
      searched: true,
      cancelled: false,
      pageCount: reset ? 1 : _state.pageCount + 1,
      error: '',
      validationError: '',
      failure: null,
      retryAvailable: false,
    );
    _notify();
  }

  void _handleFailure(Object error) {
    final failure = error is MusicFailure
        ? error
        : MusicFailure(
            kind: MusicFailureKind.unknown,
            message: error.toString(),
          );
    if (failure.kind == MusicFailureKind.cancelled) {
      final hasItems = _state.items.isNotEmpty;
      _state = _state.copyWith(
        loading: false,
        loadingMore: false,
        searched: hasItems,
        cancelled: true,
        error: '',
        validationError: '',
        failure: null,
        retryAvailable: false,
      );
      _notify();
      return;
    }

    final authExpired = failure.isAuthExpired;
    if (authExpired) {
      onAuthExpired?.call();
    }
    _state = _state.copyWith(
      loading: false,
      loadingMore: false,
      error: authExpired ? '登录已失效，请重新登录' : '检索失败：${failure.message}',
      validationError: '',
      cancelled: false,
      failure: failure,
      retryAvailable: authExpired || failure.retryable,
    );
    _notify();
  }

  bool _isCurrent(int token) => !_disposed && token == _generation;

  List<MediaItem> _dedupe(List<MediaItem> items) {
    final seen = <String>{};
    final result = <MediaItem>[];
    for (final item in items) {
      if (seen.add(item.key)) {
        result.add(item);
      }
    }
    return result;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }
}
