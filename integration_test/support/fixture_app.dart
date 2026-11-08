/// 仅供 integration_test 使用的组合壳。
///
/// 这里刻意不依赖 AppComposition：app 层构造会被 app-leaseowner 替换，
/// 测试应组合真实的 feature controller + fixture 端口，而不是锁死启动图。
/// 该壳只提供测试导航、收藏面板与播放/歌词面板，不冒充生产 UI 验收。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/content/collections/collections.dart';
import 'package:rhine_music_database/features/content/detail/content_detail_controller.dart';
import 'package:rhine_music_database/features/content/detail/content_detail_page.dart';
import 'package:rhine_music_database/features/lyrics/lyrics.dart';
import 'package:rhine_music_database/features/playback/playback.dart';
import 'package:rhine_music_database/features/queue/queue.dart';
import 'package:rhine_music_database/features/search/search.dart';

import 'fixtures.dart';

/// 把真实控制器和 fake 端口装配在一起；生命周期由用例显式释放。
class FixtureHarness {
  FixtureHarness({
    required this.gateway,
    List<Track>? tracks,
    LyricDocument? lyricsDocument,
  })  : tracks = List<Track>.unmodifiable(tracks ?? <Track>[fixtureTrack()]),
        collectionsStore = FixtureCollectionsStore(),
        lyricsRepository = FixtureLyricsRepository(
          lyricsDocument ?? fixtureLyrics(),
        ) {
    search = SearchController(
      gateway: gateway,
      provider: MusicProvider.siren,
    );
    collections = SirenCollectionController(store: collectionsStore);
    engine = FixtureAudioEngine();
    resolver = FixturePlaybackResolver();
    playback = PlaybackController(
      engine: engine,
      resolver: resolver,
      queue: PlaybackQueue(provider: MusicProvider.siren),
      preferences: MemoryPreferencesStore(),
    );
    lyrics = LyricsController(
      repository: lyricsRepository,
      preferences: MemoryPreferencesStore(),
    );
    playback.onCurrentTrackChanged = _onCurrentTrackChanged;
    playback.onPositionChanged = lyrics.sync;
  }

  final FixtureSearchGateway gateway;
  final List<Track> tracks;
  final FixtureCollectionsStore collectionsStore;
  final FixtureLyricsRepository lyricsRepository;

  late final SearchController search;
  late final SirenCollectionController collections;
  late final FixtureAudioEngine engine;
  late final FixturePlaybackResolver resolver;
  late final PlaybackController playback;
  late final LyricsController lyrics;

  void _onCurrentTrackChanged(Track? track) {
    if (track == null) {
      lyrics.clear();
      return;
    }
    unawaited(lyrics.load(track));
  }

  Future<void> playAll() async {
    if (tracks.isEmpty) {
      return;
    }
    await playback.play(tracks.first, source: tracks, queueIndex: 0);
  }

  Future<void> playTrack(Track track, {List<Track>? queue}) {
    final source = queue ?? tracks;
    final index = source.indexWhere((item) => item.key == track.key);
    return playback.play(
      track,
      source: source,
      queueIndex: index >= 0 ? index : null,
    );
  }

  Future<void> playItem(
    MediaItem item, {
    bool replaceQueue = true,
  }) async {
    final track = item is Track
        ? item
        : item.isSong
            ? Track.fromItem(item)
            : null;
    if (track == null) {
      await playAll();
      return;
    }
    final source = tracks.any((entry) => entry.key == track.key)
        ? tracks
        : <Track>[track, ...tracks];
    final index = source.indexWhere((entry) => entry.key == track.key);
    await playback.play(
      track,
      source: replaceQueue ? source : null,
      queueIndex: index >= 0 ? index : null,
    );
  }

  Future<void> addItemToPlaylist(MediaItem item) async {
    final playlist = collections.playlists.isNotEmpty
        ? collections.playlists.first
        : await collections.createPlaylist('集成测试歌单');
    if (playlist == null) {
      return;
    }
    await collections.addToPlaylist(playlist.id, item.id);
  }

  void enqueue(MediaItem item, {bool next = false}) {
    final track = item is Track
        ? item
        : item.isSong
            ? Track.fromItem(item)
            : null;
    if (track == null) {
      return;
    }
    playback.queue.enqueue(track, next: next);
  }

  void dispose() {
    playback.onCurrentTrackChanged = null;
    playback.onPositionChanged = null;
    playback.dispose();
    lyrics.dispose();
    search.dispose();
    collections.dispose();
  }
}

/// 直接使用 [ContentDetailController] 的动作适配器。
class FixtureDetailActions extends ContentDetailActions {
  FixtureDetailActions(this.harness);

  final FixtureHarness harness;

  @override
  Future<void> play(MediaItem item, {required bool replaceQueue}) =>
      harness.playItem(item, replaceQueue: replaceQueue);

  @override
  Future<void> playTrack(Track track, {required List<Track> queue}) =>
      harness.playTrack(track, queue: queue);

  @override
  Future<void> setLiked(Track track, {required bool liked}) async {
    await harness.collections.setLiked(track.id, liked);
  }

  @override
  Future<void> addToPlaylist(MediaItem item) =>
      harness.addItemToPlaylist(item);

  @override
  Future<void> addToQueue(MediaItem item) async {
    harness.enqueue(item);
  }

  @override
  Future<void> playNext(MediaItem item) async {
    harness.enqueue(item, next: true);
  }

  @override
  Future<void> copyLink(MediaItem item) async {}
}

/// 详情路由：真实页面 + 真实 controller，关闭时释放 controller。
class FixtureDetailRoute extends StatefulWidget {
  const FixtureDetailRoute({
    super.key,
    required this.harness,
    required this.item,
  });

  final FixtureHarness harness;
  final MediaItem item;

  @override
  State<FixtureDetailRoute> createState() => _FixtureDetailRouteState();
}

class _FixtureDetailRouteState extends State<FixtureDetailRoute> {
  late final ContentDetailController controller;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    controller = ContentDetailController(
      item: item,
      tracks: widget.harness.tracks,
      albumTracks: widget.harness.tracks,
      trackCount: item.trackCount == 0
          ? widget.harness.tracks.length
          : item.trackCount,
      liked: widget.harness.collections.isLiked(item.id),
      canSubscribe: false,
      actions: FixtureDetailActions(widget.harness),
    );
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ContentDetailPage(
      controller: controller,
      onBack: () => Navigator.of(context).maybePop(),
    );
  }
}

/// 顶层测试 App。
class FixtureApp extends StatelessWidget {
  const FixtureApp({super.key, required this.harness});

  final FixtureHarness harness;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Rhine integration fixture',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
        useMaterial3: true,
      ),
      home: FixtureShell(harness: harness),
    );
  }
}

/// 三页测试壳：检索 / 收藏 / 播放与歌词。
class FixtureShell extends StatefulWidget {
  const FixtureShell({super.key, required this.harness});

  final FixtureHarness harness;

  @override
  State<FixtureShell> createState() => _FixtureShellState();
}

class _FixtureShellState extends State<FixtureShell> {
  int _index = 0;

  FixtureHarness get harness => widget.harness;

  void _openDetail(MediaItem item) {
    unawaited(
      Navigator.of(context)
          .push<void>(
            MaterialPageRoute<void>(
              builder: (context) => FixtureDetailRoute(
                harness: harness,
                item: item,
              ),
            ),
          )
          .then<void>((_) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: <Widget>[
          SearchScreen(
            controller: harness.search,
            onOpen: _openDetail,
            onPlay: (item) => unawaited(harness.playItem(item)),
            onPlayNext: (item) {
              harness.enqueue(item, next: true);
            },
            onEnqueue: (item) {
              harness.enqueue(item);
            },
            onAddToPlaylist: (item) =>
                unawaited(harness.addItemToPlaylist(item)),
            onCopy: (_) {},
          ),
          _CollectionsPanel(harness: harness),
          _PlaybackPanel(harness: harness),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (value) => setState(() => _index = value),
        destinations: const <NavigationDestination>[
          NavigationDestination(
            key: ValueKey<String>('fixture.nav.search'),
            icon: Icon(Icons.search),
            label: '检索',
          ),
          NavigationDestination(
            key: ValueKey<String>('fixture.nav.collections'),
            icon: Icon(Icons.favorite_border),
            label: '收藏',
          ),
          NavigationDestination(
            key: ValueKey<String>('fixture.nav.playback'),
            icon: Icon(Icons.queue_music),
            label: '播放',
          ),
        ],
      ),
    );
  }
}

class _CollectionsPanel extends StatefulWidget {
  const _CollectionsPanel({required this.harness});

  final FixtureHarness harness;

  @override
  State<_CollectionsPanel> createState() => _CollectionsPanelState();
}

class _CollectionsPanelState extends State<_CollectionsPanel> {
  final TextEditingController _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    await widget.harness.collections.createPlaylist(_name.text);
    if (!mounted) {
      return;
    }
    _name.clear();
  }

  @override
  Widget build(BuildContext context) {
    final collections = widget.harness.collections;
    return Scaffold(
      appBar: AppBar(title: const Text('本地收藏（塞壬）')),
      body: AnimatedBuilder(
        animation: collections,
        builder: (context, _) {
          final status = collections.status;
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        key: const ValueKey<String>(
                          'fixture.collections.playlistName',
                        ),
                        controller: _name,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => unawaited(_create()),
                        decoration: const InputDecoration(
                          labelText: '歌单名',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey<String>(
                        'fixture.collections.create',
                      ),
                      onPressed: () => unawaited(_create()),
                      child: const Text('创建'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '已喜欢 ${collections.likedCount} 首 · '
                  '歌单 ${collections.playlistCount} 个',
                  key: const ValueKey<String>('fixture.collections.count'),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                if (status != null && status.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      status,
                      key: const ValueKey<String>(
                        'fixture.collections.status',
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Expanded(
                  child: collections.playlists.isEmpty
                      ? const Center(child: Text('尚未创建歌单'))
                      : ListView.builder(
                          itemCount: collections.playlists.length,
                          itemBuilder: (context, index) {
                            final playlist = collections.playlists[index];
                            return ListTile(
                              key: ValueKey<String>(
                                'fixture.collections.playlist.'
                                '${playlist.id}',
                              ),
                              leading: const Icon(Icons.queue_music),
                              title: Text(playlist.name),
                              subtitle: Text('${playlist.trackCount} 首'),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PlaybackPanel extends StatefulWidget {
  const _PlaybackPanel({required this.harness});

  final FixtureHarness harness;

  @override
  State<_PlaybackPanel> createState() => _PlaybackPanelState();
}

class _PlaybackPanelState extends State<_PlaybackPanel> {
  FixtureHarness get harness => widget.harness;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('播放 / 歌词')),
      body: AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[
          harness.playback,
          harness.lyrics,
        ]),
        builder: (context, _) {
          final playback = harness.playback;
          final lyrics = harness.lyrics;
          final current = playback.current;
          final queueCount = playback.queue.items.length;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              Text(
                current?.title ?? '未播放',
                key: const ValueKey<String>('fixture.playback.current'),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                playback.status,
                key: const ValueKey<String>('fixture.playback.status'),
              ),
              Text(
                '队列：$queueCount 首',
                key: const ValueKey<String>('fixture.playback.queueCount'),
              ),
              const SizedBox(height: 16),
              Text(
                lyrics.activeText ?? '—',
                key: const ValueKey<String>('fixture.playback.lyricsActive'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Text(
                lyrics.activeTranslation ?? '',
                key: const ValueKey<String>(
                  'fixture.playback.lyricsTranslation',
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  FilledButton.icon(
                    key: const ValueKey<String>(
                      'fixture.playback.playAll',
                    ),
                    onPressed: () => unawaited(harness.playAll()),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('播放合辑'),
                  ),
                  OutlinedButton(
                    key: const ValueKey<String>(
                      'fixture.playback.previous',
                    ),
                    onPressed: current == null
                        ? null
                        : () => unawaited(playback.previous()),
                    child: const Text('上一首'),
                  ),
                  OutlinedButton(
                    key: const ValueKey<String>('fixture.playback.next'),
                    onPressed: current == null
                        ? null
                        : () => unawaited(playback.next()),
                    child: const Text('下一首'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                '当前队列条目：${playback.queue.items.map((item) => item.track.title).join(' / ')}',
                key: const ValueKey<String>('fixture.playback.queueTitles'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          );
        },
      ),
    );
  }
}
