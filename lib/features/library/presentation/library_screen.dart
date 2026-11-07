/// 个人库页面：喜欢歌曲与我的歌单两个栏目，所有写操作经 LibraryController。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../domain/models/library_item.dart';
import '../application/library_controller.dart';
import '../domain/library_state.dart';
import 'widgets/library_likes_panel.dart';
import 'widgets/library_playlists_panel.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.controller,
    this.onPlay,
    this.onPlayNext,
    this.onEnqueue,
    this.onCopy,
  });

  final LibraryController controller;
  final ValueChanged<Track>? onPlay;
  final ValueChanged<Track>? onPlayNext;
  final ValueChanged<Track>? onEnqueue;
  final ValueChanged<Track>? onCopy;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 2,
      vsync: this,
      initialIndex: _tabIndexFor(widget.controller.state.section),
    )..addListener(_onTabChanged);
    unawaited(widget.controller.initialize());
  }

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      unawaited(widget.controller.initialize());
    }
  }

  @override
  void dispose() {
    _tabs
      ..removeListener(_onTabChanged)
      ..dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (_tabs.indexIsChanging) {
      return;
    }
    final section = _tabs.index == 0
        ? LibrarySection.liked
        : LibrarySection.myPlaylists;
    if (widget.controller.state.section != section) {
      unawaited(widget.controller.selectSection(section));
    }
  }

  static int _tabIndexFor(LibrarySection section) =>
      section == LibrarySection.myPlaylists ||
              section == LibrarySection.collectedPlaylists
          ? 1
          : 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('library.screen'),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Text('个人库'),
            Text(
              widget.controller.account.provider.displayName,
              key: const Key('library.provider'),
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) {
            final state = widget.controller.state;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (state.status.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Text(
                      state.status,
                      key: const Key('library.status'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                TabBar(
                  key: const Key('library.tabs'),
                  controller: _tabs,
                  tabs: const <Widget>[
                    Tab(
                      key: Key('library.tab.likes'),
                      text: '喜欢的歌曲',
                      icon: Icon(Icons.favorite_border),
                    ),
                    Tab(
                      key: Key('library.tab.playlists'),
                      text: '我的歌单',
                      icon: Icon(Icons.queue_music),
                    ),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tabs,
                    children: <Widget>[
                      LibraryLikesPanel(
                        controller: widget.controller,
                        onPlay: widget.onPlay,
                        onPlayNext: widget.onPlayNext,
                        onEnqueue: widget.onEnqueue,
                        onCopy: widget.onCopy,
                      ),
                      LibraryPlaylistsPanel(
                        controller: widget.controller,
                        onPlay: widget.onPlay,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
