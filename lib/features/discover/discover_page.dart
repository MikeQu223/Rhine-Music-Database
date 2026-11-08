import 'dart:async';

import 'package:flutter/material.dart';
import 'package:rhine_music_database/domain/domain.dart';

import 'discover_controller.dart';

/// 发现页：tab、分类/地区筛选与分页列表。
///
/// 只渲染 [DiscoverController] 的状态并通过注入回调交回交互，不直接访问来源。
class DiscoverPage extends StatefulWidget {
  const DiscoverPage({
    super.key,
    required this.controller,
    this.onOpenItem,
  });

  final DiscoverController controller;
  final void Function(MediaItem item)? onOpenItem;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  DiscoverController get controller => widget.controller;
  void Function(MediaItem item)? get onOpenItem => widget.onOpenItem;

  @override
  void initState() {
    super.initState();
    // 页面自举：宿主只需创建控制器，首次挂载即读取当前 tab。
    unawaited(controller.initialize());
  }

  @override
  void didUpdateWidget(covariant DiscoverPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      unawaited(controller.initialize());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _tabBar(),
            if (controller.usesCategory) _categoryBar(),
            if (controller.usesArea) _areaBar(),
            _statusRow(context),
            Expanded(child: _content(context)),
          ],
        );
      },
    );
  }

  Widget _tabBar() {
    return SingleChildScrollView(
      key: const ValueKey('discover-tabs'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: <Widget>[
          for (final tab in controller.tabs)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: ValueKey('discover-tab-${tab.wire}'),
                label: Text(tab.label),
                selected: controller.tab == tab,
                onSelected: (_) => controller.selectTab(tab),
              ),
            ),
        ],
      ),
    );
  }

  Widget _categoryBar() {
    final choices = controller.categoryChoices;
    return SingleChildScrollView(
      key: const ValueKey('discover-categories'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: <Widget>[
          for (final entry in choices)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                key: ValueKey('discover-category-${entry.id}'),
                label: Text(entry.name),
                selected: controller.category == entry.id,
                onSelected: (_) => controller.selectCategory(entry.id),
              ),
            ),
        ],
      ),
    );
  }

  Widget _areaBar() {
    final areas = controller.areas;
    if (areas.isEmpty) {
      return const SizedBox.shrink();
    }
    return SingleChildScrollView(
      key: const ValueKey('discover-areas'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: <Widget>[
          for (final area in areas)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                key: ValueKey('discover-area-${area.id}'),
                label: Text(area.name),
                selected: controller.area == area.id,
                onSelected: (_) => controller.selectArea(area.id),
              ),
            ),
        ],
      ),
    );
  }

  Widget _statusRow(BuildContext context) {
    final status = controller.status;
    final failure = controller.failure;
    if (status == null && failure == null) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              status ?? failure?.message ?? '',
              key: const ValueKey('discover-status'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (failure != null)
            TextButton(
              key: const ValueKey('discover-retry'),
              onPressed: controller.retry,
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }

  Widget _content(BuildContext context) {
    final items = controller.items;
    if (controller.loading && items.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(key: ValueKey('discover-loading')),
      );
    }
    if (items.isEmpty) {
      return const Center(
        child: Text('暂无内容', key: ValueKey('discover-empty')),
      );
    }
    return ListView.builder(
      key: const ValueKey('discover-list'),
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: items.length + (controller.more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= items.length) {
          if (controller.loadingMore) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    key: ValueKey('discover-loading-more'),
                    strokeWidth: 2,
                  ),
                ),
              ),
            );
          }
          return Center(
            child: TextButton(
              key: const ValueKey('discover-load-more'),
              onPressed: controller.loadMore,
              child: const Text('加载更多'),
            ),
          );
        }
        final item = items[index];
        return ListTile(
          key: ValueKey('discover-item-${item.key}'),
          leading: CircleAvatar(
            backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Icon(_iconFor(item.kind), size: 20),
          ),
          title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            _subtitleFor(item),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: onOpenItem == null ? null : () => onOpenItem!(item),
        );
      },
    );
  }

  static IconData _iconFor(MediaKind kind) {
    switch (kind) {
      case MediaKind.song:
        return Icons.music_note;
      case MediaKind.album:
        return Icons.album;
      case MediaKind.playlist:
        return Icons.queue_music;
      case MediaKind.artist:
        return Icons.person_outline;
    }
  }

  static String _subtitleFor(MediaItem item) {
    final artist = item.artistsLabel.trim().isEmpty ? '未知歌手' : item.artistsLabel;
    if (item.kind == MediaKind.song) {
      return item.album.trim().isEmpty ? artist : '$artist · ${item.album}';
    }
    if (item.trackCount > 0) {
      return '$artist · ${item.trackCount} 首';
    }
    return artist;
  }
}
