/// 检索页：搜索框只在提交时请求，四类结果分页展示。
library;

import 'dart:async';

import 'package:flutter/material.dart' hide SearchController;

import '../../../domain/models/library_item.dart';
import '../../../domain/music_failure.dart';
import '../application/search_controller.dart';
import '../domain/search_state.dart';
import 'widgets/search_result_tile.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.controller,
    this.onOpen,
    this.onPlay,
    this.onPlayNext,
    this.onEnqueue,
    this.onAddToPlaylist,
    this.onCopy,
    this.onLogin,
  });

  final SearchController controller;
  final ValueChanged<MediaItem>? onOpen;
  final ValueChanged<MediaItem>? onPlay;
  final ValueChanged<MediaItem>? onPlayNext;
  final ValueChanged<MediaItem>? onEnqueue;
  final ValueChanged<MediaItem>? onAddToPlaylist;
  final ValueChanged<MediaItem>? onCopy;

  /// 登录失效时由外部会话层打开账号页；为空则不显示登录入口。
  final VoidCallback? onLogin;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final TextEditingController _text;

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: widget.controller.state.draft);
    widget.controller.addListener(_syncDraft);
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncDraft);
      widget.controller.addListener(_syncDraft);
      _syncDraft();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncDraft);
    _text.dispose();
    super.dispose();
  }

  void _syncDraft() {
    final draft = widget.controller.state.draft;
    if (_text.text == draft) {
      return;
    }
    // 组合输入期间不覆盖编辑框，避免中文/日文 IME 丢字。
    if (_text.value.composing.isValid) {
      return;
    }
    _text.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: draft.length),
    );
  }

  void _submit() {
    // 点击搜索/键盘搜索时提交当前文本，并结束 IME 组合，避免提交旧草稿。
    final value = _text.value;
    if (value.composing.isValid) {
      _text.value = value.copyWith(composing: TextRange.empty);
    }
    FocusScope.of(context).unfocus();
    final query = _text.text;
    widget.controller.updateDraft(query);
    unawaited(widget.controller.search(query));
  }

  void _clear() {
    _text.clear();
    widget.controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('search.screen'),
      body: SafeArea(
        child: AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) {
            final state = widget.controller.state;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          key: const Key('search.field'),
                          controller: _text,
                          textInputAction: TextInputAction.search,
                          onChanged: widget.controller.updateDraft,
                          onSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            hintText: '搜索歌曲、专辑、歌单或歌手',
                            errorText: state.validationError.isEmpty
                                ? null
                                : state.validationError,
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: state.draft.isEmpty
                                ? null
                                : IconButton(
                                    key: const Key('search.clear'),
                                    tooltip: '清空',
                                    icon: const Icon(Icons.close),
                                    onPressed: _clear,
                                  ),
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const Key('search.submit'),
                        onPressed: _submit,
                        child: const Text('搜索'),
                      ),
                    ],
                  ),
                ),
                _buildKindBar(state),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
                  child: Row(
                    children: <Widget>[
                      Text(
                        state.provider.displayName,
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      const Spacer(),
                      Flexible(
                        child: Text(
                          state.summary,
                          key: const Key('search.summary'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(child: _buildResults(state)),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildKindBar(SearchState state) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: <Widget>[
          for (final kind in MediaKind.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: Key('search.kind.' + kind.wire),
                label: Text(_kindLabel(kind)),
                selected: state.kind == kind,
                onSelected: (_) => widget.controller.selectKind(kind),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildResults(SearchState state) {
    if (state.items.isEmpty) {
      if (state.loading) {
        return const Center(
          child: CircularProgressIndicator(key: Key('search.loading')),
        );
      }
      if (state.error.isNotEmpty) {
        return _ErrorPanel(
          state: state,
          onRetry: () => unawaited(widget.controller.retry()),
          onLogin: widget.onLogin,
        );
      }
      if (state.cancelled) {
        return const _MessagePanel(
          key: Key('search.cancelled'),
          icon: Icons.cancel_outlined,
          title: '检索已取消',
          message: '可以修改关键词后重新搜索。',
        );
      }
      if (!state.searched || state.validationError.isNotEmpty) {
        return const _MessagePanel(
          key: Key('search.hint'),
          icon: Icons.manage_search,
          title: '搜索音乐',
          message: '输入关键词搜索歌曲、专辑、歌单或歌手；按搜索键或键盘搜索开始。',
        );
      }
      return const _MessagePanel(
        key: Key('search.empty'),
        icon: Icons.search_off,
        title: '没有匹配的音乐',
        message: '换一个关键词，或切换歌曲、专辑、歌单、歌手分类再试。',
      );
    }

    return Column(
      children: <Widget>[
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: ListView.separated(
              key: const Key('search.results'),
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
              itemCount: state.items.length + 1,
              separatorBuilder: (context, index) => const Divider(height: 1),
              itemBuilder: (context, index) {
                if (index == state.items.length) {
                  return _buildFooter(state);
                }
                final item = state.items[index];
                return SearchResultTile(
                  item: item,
                  onOpen: widget.onOpen,
                  onPlay: widget.onPlay,
                  onPlayNext: widget.onPlayNext,
                  onEnqueue: widget.onEnqueue,
                  onAddToPlaylist: widget.onAddToPlaylist,
                  onCopy: widget.onCopy,
                );
              },
            ),
          ),
        ),
        if (state.error.isNotEmpty)
          _InlineError(
            state: state,
            onRetry: () => unawaited(widget.controller.retry()),
            onLogin: widget.onLogin,
          ),
      ],
    );
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification.metrics.extentAfter < 320 &&
        widget.controller.canLoadMore) {
      unawaited(widget.controller.loadMore());
    }
    return false;
  }

  Widget _buildFooter(SearchState state) {
    if (state.error.isNotEmpty) {
      return Center(
        child: TextButton(
          key: const Key('search.retry.loadMore'),
          onPressed: state.retryAvailable
              ? () => unawaited(widget.controller.retry())
              : null,
          child: const Text('重试加载更多'),
        ),
      );
    }
    if (state.loadingMore) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              key: Key('search.loadingMore'),
              strokeWidth: 2,
            ),
          ),
        ),
      );
    }
    if (state.more) {
      return Center(
        child: TextButton(
          key: const Key('search.loadMore'),
          onPressed: () => unawaited(widget.controller.loadMore()),
          child: const Text('加载更多'),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.all(16),
      child: Center(
        child: Text('没有更多了', key: Key('search.end')),
      ),
    );
  }

  static String _kindLabel(MediaKind kind) {
    switch (kind) {
      case MediaKind.song:
        return '歌曲';
      case MediaKind.album:
        return '专辑';
      case MediaKind.playlist:
        return '歌单';
      case MediaKind.artist:
        return '歌手';
    }
  }
}

class _MessagePanel extends StatelessWidget {
  const _MessagePanel({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 48),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorPanel extends StatelessWidget {
  const _ErrorPanel({
    required this.state,
    required this.onRetry,
    this.onLogin,
  });

  final SearchState state;
  final VoidCallback onRetry;
  final VoidCallback? onLogin;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(_failureIcon(state.failure), size: 48),
            const SizedBox(height: 12),
            Text(
              state.error,
              key: const Key('search.error'),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            if (state.failure?.isAuthExpired == true && onLogin != null)
              FilledButton(
                key: const Key('search.login'),
                onPressed: onLogin,
                child: const Text('去登录'),
              )
            else if (state.retryAvailable)
              FilledButton(
                key: const Key('search.retry'),
                onPressed: onRetry,
                child: const Text('重试'),
              ),
          ],
        ),
      ),
    );
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError({
    required this.state,
    required this.onRetry,
    this.onLogin,
  });

  final SearchState state;
  final VoidCallback onRetry;
  final VoidCallback? onLogin;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                state.error,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (state.failure?.isAuthExpired == true && onLogin != null)
              TextButton(
                key: const Key('search.login.more'),
                onPressed: onLogin,
                child: const Text('去登录'),
              )
            else if (state.retryAvailable)
              TextButton(
                key: const Key('search.retry.more'),
                onPressed: onRetry,
                child: const Text('重试'),
              ),
          ],
        ),
      ),
    );
  }
}

IconData _failureIcon(MusicFailure? failure) {
  if (failure == null) {
    return Icons.error_outline;
  }
  if (failure.isAuthExpired) {
    return Icons.lock_outline;
  }
  if (failure.kind == MusicFailureKind.rateLimited) {
    return Icons.hourglass_top;
  }
  if (failure.isNetwork) {
    return Icons.wifi_off;
  }
  return Icons.error_outline;
}
