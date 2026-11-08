/// 个人库写入的模态面板：加歌单必须真的写库，不允许空弹窗。
library;

import 'package:flutter/material.dart';

import '../domain/domain.dart';
import '../features/content/content.dart';
import '../features/library/domain/library_gateway.dart';

typedef AccountLookup = Account Function();
typedef PlaylistGatewayLookup = LibraryGateway Function();

Future<void> showAddToPlaylistSheet(
  BuildContext context, {
  required MediaItem item,
  required Track track,
  required AccountLookup account,
  required PlaylistGatewayLookup gateway,
  required SirenCollectionController siren,
}) async {
  final Account current = account();
  final bool local = current.provider == MusicProvider.siren;
  if (local) {
    await siren.load();
    if (!context.mounted) {
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        child: SirenPlaylistPicker(controller: siren, track: track),
      ),
    );
    return;
  }
  if (!current.isSignedIn) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('请先登录后管理歌单')),
    );
    return;
  }
  final PageResult<MediaItem> page = await gateway().playlists(current);
  if (!context.mounted) {
    return;
  }
  final List<Playlist> playlists = page.items
      .map(Playlist.fromItem)
      .where((Playlist playlist) => !playlist.special)
      .toList(growable: false);
  await showModalBottomSheet<void>(
    context: context,
    builder: (BuildContext sheetContext) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: <Widget>[
          const ListTile(title: Text('加入歌单')),
          for (final Playlist playlist in playlists)
            ListTile(
              title: Text(playlist.title),
              subtitle: Text(playlist.trackCount.toString() + ' 首'),
              onTap: () async {
                await gateway().addTrack(current, playlist, track);
                if (sheetContext.mounted) {
                  Navigator.of(sheetContext).pop();
                }
              },
            ),
          if (playlists.isEmpty)
            const ListTile(title: Text('还没有歌单'), subtitle: Text('先在个人库创建歌单')),
        ],
      ),
    ),
  );
}

/// 塞壬本地歌单选择器：直接写 LocalCollections。
class SirenPlaylistPicker extends StatelessWidget {
  const SirenPlaylistPicker({super.key, required this.controller, required this.track});

  final SirenCollectionController controller;
  final Track track;

  @override
  Widget build(BuildContext context) {
    return ListView(
      shrinkWrap: true,
      children: <Widget>[
        const ListTile(title: Text('加入本地歌单')),
        for (final LocalPlaylist playlist in controller.playlists)
          ListTile(
            title: Text(playlist.name),
            subtitle: Text(playlist.trackCount.toString() + ' 首'),
            onTap: () async {
              await controller.addToPlaylist(playlist.id, track.id);
              if (context.mounted) {
                Navigator.of(context).pop();
              }
            },
          ),
        if (controller.playlists.isEmpty)
          const ListTile(title: Text('还没有本地歌单')),
      ],
    );
  }
}
