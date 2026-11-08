/// 作者测试（不执行）：路由把磁盘封面 provider 注入封面查看页。
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_router.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/content/content.dart';

class _CapturingRouter extends AppRouter {
  _CapturingRouter() : super(navigatorKey: GlobalKey<NavigatorState>());

  Widget? pushed;

  @override
  Future<T?> push<T>(Widget page) async {
    pushed = page;
    return null;
  }
}

const MediaItem _item = MediaItem(
  provider: 'netease',
  kind: MediaKind.song,
  id: '1',
  title: '封面测试',
  cover: 'https://example.com/cover.jpg',
);

void main() {
  test('openCover 使用注入的 coverProvider', () async {
    final _CapturingRouter router = _CapturingRouter();
    final ImageProvider<Object> provider =
        MemoryImage(Uint8List.fromList(<int>[1, 2, 3]));
    router.coverProvider = (String url) => provider;

    await router.openCover(_item);

    final CoverViewerPage page = router.pushed! as CoverViewerPage;
    expect(page.image, same(provider));
    expect(page.title, '封面测试');
  });

  test('未注入 provider 时退回 NetworkImage', () async {
    final _CapturingRouter router = _CapturingRouter();

    await router.openCover(_item);

    final CoverViewerPage page = router.pushed! as CoverViewerPage;
    expect(page.image, isA<NetworkImage>());
    expect((page.image! as NetworkImage).url, 'https://example.com/cover.jpg');
  });

  test('provider 拒绝非 http(s) 封面时不触网也不打开', () async {
    final _CapturingRouter router = _CapturingRouter();
    router.coverProvider = (String url) => null;

    await router.openCover(
      const MediaItem(
        provider: 'netease',
        kind: MediaKind.song,
        id: '3',
        title: '本地封面',
        cover: 'file:///tmp/cover.jpg',
      ),
    );

    expect(router.pushed, isNull);
  });

  test('空封面不打开查看页，也不询问 provider', () async {
    final _CapturingRouter router = _CapturingRouter();
    var asked = 0;
    router.coverProvider = (String url) {
      asked++;
      return const AssetImage('cover.png');
    };

    await router.openCover(
      const MediaItem(
        provider: 'netease',
        kind: MediaKind.song,
        id: '2',
        title: '无封面',
      ),
    );

    expect(router.pushed, isNull);
    expect(asked, 0);
  });
}
