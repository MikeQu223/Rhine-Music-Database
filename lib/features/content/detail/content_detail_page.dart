import 'package:flutter/material.dart';
import 'package:rhine_music_database/domain/domain.dart';

import 'content_detail_controller.dart';
import 'detail_sort.dart';

/// 歌曲 / 专辑 / 歌单 / 歌手详情页。
///
/// 只依赖 [ContentDetailController] 的注入回调，不直接访问仓储或平台接口。
class ContentDetailPage extends StatelessWidget {
  const ContentDetailPage({
    super.key,
    required this.controller,
    this.onBack,
    this.onOpenCover,
    this.onOpenAlbum,
    this.coverImage,
  });

  final ContentDetailController controller;
  final VoidCallback? onBack;
  final VoidCallback? onOpenCover;
  final void Function(Album album)? onOpenAlbum;
  final ImageProvider? coverImage;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        return Scaffold(
          appBar: AppBar(
            leading: onBack == null
                ? null
                : IconButton(
                    key: const ValueKey('detail-back'),
                    onPressed: onBack,
                    icon: const Icon(Icons.arrow_back),
                  ),
            title: Text(controller.item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: <Widget>[
              if (controller.canSort &&
                  (!controller.isSong || controller.tab == DetailTab.history))
                IconButton(
                  key: const ValueKey('detail-sort'),
                  tooltip: '排序方式',
                  onPressed: () => _openSortSheet(context),
                  icon: const Icon(Icons.sort),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: <Widget>[
              _header(context, theme),
              const SizedBox(height: 12),
              _actions(context),
              if (controller.status != null) _statusBanner(context),
              const SizedBox(height: 8),
              if (controller.isSong)
                _songBody(context)
              else if (controller.isArtist)
                _artistBody(context)
              else
                _containerBody(context),
              if (controller.sortNotice != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    controller.sortNotice!,
                    key: const ValueKey('detail-sort-notice'),
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _header(BuildContext context, ThemeData theme) {
    final item = controller.item;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        GestureDetector(
          key: const ValueKey('detail-cover'),
          onTap: onOpenCover,
          child: Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              gradient: const LinearGradient(
                colors: <Color>[Color(0xFF2C2C34), Color(0xFF141418)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: coverImage == null
                ? const Icon(Icons.album, size: 40, color: Colors.white70)
                : Image(image: coverImage!, fit: BoxFit.cover),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(item.title, style: theme.textTheme.titleLarge, maxLines: 2),
              const SizedBox(height: 4),
              Text(
                item.artistsLabel.isEmpty ? '未知歌手' : item.artistsLabel,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.primary),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: <Widget>[
                  if (controller.qualityLabel.isNotEmpty)
                    _chip(controller.qualityLabel, keyName: 'detail-quality'),
                  if (controller.previewOnly)
                    _chip('试听片段', keyName: 'detail-preview'),
                  if (item.duration > Duration.zero)
                    _chip(_duration(item.duration), keyName: 'detail-duration'),
                ],
              ),
              const SizedBox(height: 8),
              for (final fact in controller.facts)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    fact.label + '  ' + fact.value,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _chip(String label, {required String keyName}) {
    return Builder(
      builder: (context) {
        final theme = Theme.of(context);
        return Container(
          key: ValueKey(keyName),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            border: Border.all(color: theme.colorScheme.outlineVariant),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(label, style: theme.textTheme.labelSmall),
        );
      },
    );
  }

  Widget _actions(BuildContext context) {
    final item = controller.item;
    final subscribed = controller.subscribed;
    final unknownSubscribe = subscribed == null && item.provider == 'qq';
    final subscribeLabel = unknownSubscribe
        ? '＋ 收藏' + controller.subscribeSubject + ' / 核实'
        : controller.subscribeLabel;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        FilledButton.icon(
          key: const ValueKey('detail-play-all'),
          onPressed: () => controller.playAll(),
          icon: const Icon(Icons.play_arrow, size: 18),
          label: Text(controller.isSong ? '播放歌曲' : '播放全部'),
        ),
        IconButton(
          key: const ValueKey('detail-like'),
          tooltip: controller.liked ? '已喜欢' : '喜欢',
          onPressed: controller.canLike ? () => controller.toggleLike() : null,
          icon: Icon(controller.liked ? Icons.favorite : Icons.favorite_border),
        ),
        TextButton(
          key: const ValueKey('detail-add-playlist'),
          onPressed: () => controller.addToPlaylist(),
          child: const Text('＋ 加入歌单'),
        ),
        if (!controller.isSong && controller.canSubscribe)
          OutlinedButton(
            key: const ValueKey('detail-subscribe'),
            onPressed: () => controller.toggleSubscribe(),
            child: Text(subscribeLabel),
          ),
        PopupMenuButton<String>(
          key: const ValueKey('detail-more'),
          tooltip: '更多操作',
          onSelected: (value) {
            switch (value) {
              case 'queue':
                controller.addToQueue();
              case 'next':
                controller.playNext();
              case 'artist':
                controller.openArtist();
              case 'copy':
                controller.copyLink();
              case 'remove':
                controller.removeFromPlaylist();
              case 'rename':
                controller.renamePlaylist();
              case 'delete':
                controller.deletePlaylist();
            }
          },
          itemBuilder: (context) => <PopupMenuEntry<String>>[
            const PopupMenuItem<String>(value: 'queue', child: Text('加入队列')),
            const PopupMenuItem<String>(value: 'next', child: Text('下一首播放')),
            const PopupMenuItem<String>(value: 'artist', child: Text('歌手作品')),
            const PopupMenuItem<String>(value: 'copy', child: Text('复制')),
            if (controller.editablePlaylist)
              const PopupMenuItem<String>(value: 'rename', child: Text('修改名称')),
            if (controller.editablePlaylist)
              const PopupMenuItem<String>(value: 'delete', child: Text('删除歌单')),
            if (controller.editablePlaylist)
              const PopupMenuItem<String>(value: 'remove', child: Text('从歌单移除')),
          ],
        ),
      ],
    );
  }

  Widget _statusBanner(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const ValueKey('detail-status'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      color: theme.colorScheme.errorContainer,
      child: Row(
        children: <Widget>[
          Expanded(child: Text(controller.status!, style: theme.textTheme.bodySmall)),
          TextButton(
            key: const ValueKey('detail-status-dismiss'),
            onPressed: controller.acknowledgeStatus,
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Widget _tabs(BuildContext context, List<({String key, String label, bool selected, VoidCallback onTap})> tabs) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: 4,
      children: <Widget>[
        for (final tab in tabs)
          TextButton(
            key: ValueKey(tab.key),
            onPressed: tab.onTap,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  tab.label,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: tab.selected ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Container(
                  height: 2,
                  width: 42,
                  color: tab.selected ? theme.colorScheme.primary : Colors.transparent,
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _songBody(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _tabs(context, <({String key, String label, bool selected, VoidCallback onTap})>[
          (key: 'detail-tab-overview', label: controller.item.provider == 'local' ? '文件信息' : '歌曲百科', selected: controller.tab == DetailTab.overview, onTap: () => controller.setTab(DetailTab.overview)),
          (key: 'detail-tab-notes', label: '专辑信息', selected: controller.tab == DetailTab.notes, onTap: () => controller.setTab(DetailTab.notes)),
          (key: 'detail-tab-history', label: controller.historyTabLabel, selected: controller.tab == DetailTab.history, onTap: () => controller.setTab(DetailTab.history)),
        ]),
        const SizedBox(height: 12),
        if (controller.tab == DetailTab.overview)
          SelectableText(controller.songOverview, key: const ValueKey('detail-overview-text'))
        else if (controller.tab == DetailTab.notes)
          SelectableText(controller.songNotes, key: const ValueKey('detail-notes-text'))
        else ...<Widget>[
          if (controller.sortField != DetailSortField.none || controller.sortLoading)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                controller.sortLoading ? '正在补齐曲目以排序…' : '排序：' + controller.sortField.label,
                key: const ValueKey('detail-sort-hint'),
                style: theme.textTheme.bodySmall,
              ),
            ),
          _albumTrackViewport(context),
        ],
      ],
    );
  }

  Widget _albumTrackViewport(BuildContext context) {
    final theme = Theme.of(context);
    final tracks = controller.albumTracks;
    if (tracks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text(
            controller.directoryLoading ? '正在载入曲目…' : '暂无曲目信息',
            key: const ValueKey('detail-history-empty'),
            style: theme.textTheme.bodyMedium,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          height: 6 * 56,
          child: ListView.builder(
            key: const ValueKey('detail-history-viewport'),
            itemCount: tracks.length,
            itemBuilder: (context, index) => SizedBox(
              height: 56,
              child: _trackRow(context, tracks[index], index, tracks),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text('滚轮浏览曲目 · 点击查看歌曲', style: theme.textTheme.bodySmall),
      ],
    );
  }

  Widget _artistBody(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _tabs(context, <({String key, String label, bool selected, VoidCallback onTap})>[
          (key: 'detail-tab-songs', label: '热门歌曲', selected: controller.artistTab == ArtistTab.songs, onTap: () => controller.setArtistTab(ArtistTab.songs)),
          (key: 'detail-tab-albums', label: '发行专辑', selected: controller.artistTab == ArtistTab.albums, onTap: () => controller.setArtistTab(ArtistTab.albums)),
        ]),
        const SizedBox(height: 12),
        if (controller.artistTab == ArtistTab.songs)
          _trackList(context, controller.tracks, controller.hasMoreTracks)
        else if (controller.albums.isEmpty && !controller.directoryLoading)
          Text('暂无专辑', key: const ValueKey('detail-albums-empty'), style: theme.textTheme.bodyMedium)
        else ...<Widget>[
          for (final album in controller.albums)
            ListTile(
              key: ValueKey('detail-album-' + album.key),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.album),
              title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(album.date.isEmpty ? '专辑' : album.date),
              onTap: onOpenAlbum == null ? null : () => onOpenAlbum!(album),
            ),
          if (controller.hasMoreAlbums)
            TextButton(
              key: const ValueKey('detail-load-more-albums'),
              onPressed: controller.directoryLoading ? null : controller.loadMoreAlbums,
              child: Text(controller.directoryLoading ? '载入中…' : '更多专辑 ↓'),
            ),
        ],
      ],
    );
  }

  Widget _containerBody(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(controller.description, key: const ValueKey('detail-description'), style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        Text(controller.archiveLabel, style: theme.textTheme.bodySmall),
        const SizedBox(height: 12),
        _trackList(context, controller.tracks, controller.hasMoreTracks),
      ],
    );
  }

  Widget _trackList(BuildContext context, List<Track> tracks, bool hasMore) {
    final theme = Theme.of(context);
    if (tracks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text(
            controller.directoryLoading ? '正在载入曲目…' : '暂无可读取曲目',
            key: const ValueKey('detail-tracks-empty'),
            style: theme.textTheme.bodyMedium,
          ),
        ),
      );
    }
    return Column(
      children: <Widget>[
        for (var index = 0; index < tracks.length; index += 1)
          SizedBox(
            height: 56,
            child: _trackRow(context, tracks[index], index, tracks),
          ),
        if (hasMore)
          TextButton(
            key: const ValueKey('detail-load-more'),
            onPressed: controller.loadingMore ? null : controller.loadMoreTracks,
            child: Text(controller.loadingMore ? '载入中…' : '加载更多 ↓'),
          ),
      ],
    );
  }

  Widget _trackRow(BuildContext context, Track track, int index, List<Track> queue) {
    final theme = Theme.of(context);
    final active = controller.currentKey == track.key;
    return InkWell(
      key: ValueKey('detail-track-' + track.key),
      onTap: () => controller.openTrack(track, queue: queue),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 32,
            child: Text(
              (index + 1).toString().padLeft(2, '0'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: active ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: active ? theme.colorScheme.primary : null,
                  ),
                ),
                Text(
                  track.album.isEmpty ? track.artistsLabel : track.album + ' · ' + track.artistsLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          Text(_duration(track.duration), style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }

  Future<void> _openSortSheet(BuildContext context) async {
    final selected = await showModalBottomSheet<DetailSortField>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const ListTile(title: Text('排序方式')),
            for (final field in DetailSortField.values)
              ListTile(
                key: ValueKey('detail-sort-' + field.name),
                title: Text(field.label),
                trailing: field == controller.sortField ? const Icon(Icons.check) : null,
                onTap: () => Navigator.of(sheetContext).pop(field),
              ),
          ],
        ),
      ),
    );
    if (selected != null) {
      await controller.setSort(selected);
    }
  }

  String _duration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds.remainder(60);
    return minutes.toString().padLeft(2, '0') + ':' + seconds.toString().padLeft(2, '0');
  }
}