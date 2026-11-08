/// 详情页宿主：按条目类型拉取真实详情，再把动作接到 AppMediaActions。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../domain/domain.dart';
import '../domain/repositories/repositories.dart';
import '../features/content/content.dart';
import '../features/playback/playback_controller.dart';
import 'app_router.dart';

typedef DetailRepositoryLookup = DetailRepository Function();
typedef PlaybackRepositoryLookup = PlaybackRepository Function();

class AppDetailPageHost extends StatefulWidget {
  const AppDetailPageHost({
    super.key,
    required this.item,
    required this.detailRepository,
    required this.playbackRepository,
    required this.actions,
    required this.playback,
    required this.router,
    this.liked = false,
    this.autoplay,
    this.coverProvider,
  });

  final MediaItem item;
  final DetailRepositoryLookup detailRepository;
  final PlaybackRepositoryLookup playbackRepository;
  final ContentDetailActions actions;
  final PlaybackController playback;
  final AppRouter router;
  final bool liked;

  /// 进入详情自动播放开关的运行时读取器；为空表示不自动播放。
  final bool Function()? autoplay;

  /// 封面解码入口；为空时详情页使用占位，不触网。
  final ImageProvider<Object>? Function(String url)? coverProvider;

  @override
  State<AppDetailPageHost> createState() => _AppDetailPageHostState();
}

class _AppDetailPageHostState extends State<AppDetailPageHost> {
  ContentDetailController? _controller;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final DetailResult result = await widget.detailRepository().detail(widget.item);
      final List<Track> tracks = result.tracks;
      final MediaItem item = result.value ?? widget.item;
      final ContentDetailController controller = ContentDetailController(
        item: item,
        tracks: tracks,
        liked: widget.liked,
        qualityLabel: widget.playback.quality.label,
        editablePlaylist:
            item.kind == MediaKind.playlist && Playlist.fromItem(item).owned,
        actions: widget.actions,
        fetchMoreTracks: (int offset) async {
          final PageResult<Track> page =
              await widget.playbackRepository().trackPage(item, offset);
          return page.items;
        },
        fetchMoreAlbums: item.kind == MediaKind.artist
            ? (int offset) async {
                final PageResult<MediaItem> page =
                    await widget.detailRepository().artistAlbums(item.id, offset: offset);
                return page.items.map(Album.fromItem).toList(growable: false);
              }
            : null,
        trackCount: item.trackCount > 0 ? item.trackCount : tracks.length,
      );
      if (!mounted) {
        controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _loading = false;
      });
      if ((widget.autoplay?.call() ?? false) && tracks.isNotEmpty) {
        unawaited(
          widget.actions.playTrack(tracks.first, queue: tracks),
        );
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ContentDetailController? controller = _controller;
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.item.title)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (controller == null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.item.title)),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(_error?.toString() ?? '详情载入失败'),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    return ContentDetailPage(
      controller: controller,
      coverImage: controller.item.cover.isEmpty
          ? null
          : widget.coverProvider?.call(controller.item.cover),
      onBack: () => Navigator.of(context).maybePop(),
      onOpenCover: () => widget.router.openCover(controller.item),
      onOpenAlbum: (Album album) => widget.router.openAlbum(album),
    );
  }
}
