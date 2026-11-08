import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/discover/discover_tab.dart';

void main() {
  group('DiscoverTab', () {
    test('wire 与 Qt/Bridge 的 tab 名一致', () {
      expect(DiscoverTab.playlists.wire, 'playlists');
      expect(DiscoverTab.daily.wire, 'daily');
      expect(DiscoverTab.guess.wire, 'guess');
      expect(DiscoverTab.charts.wire, 'charts');
      expect(DiscoverTab.albums.wire, 'albums');
      expect(DiscoverTab.categories.wire, 'categories');
      expect(DiscoverTab.artists.wire, 'artists');
      expect(DiscoverTab.newSongs.wire, 'new-songs');
      expect(DiscoverTab.history.wire, 'history');
    });

    test('label 与筛选维度', () {
      expect(DiscoverTab.playlists.label, '推荐歌单');
      expect(DiscoverTab.albums.label, '新专辑');
      expect(DiscoverTab.history.label, '历史');
      expect(DiscoverTab.newSongs.label, '新歌速递');
      expect(DiscoverTab.newSongs.usesArea, isTrue);
      expect(DiscoverTab.playlists.usesArea, isFalse);
      expect(DiscoverTab.categories.usesCategory, isTrue);
      expect(DiscoverTab.charts.usesCategory, isFalse);
    });

    test('登录、来源与本地能力', () {
      expect(DiscoverTab.daily.requiresLogin, isTrue);
      expect(DiscoverTab.guess.requiresLogin, isTrue);
      expect(DiscoverTab.playlists.requiresLogin, isFalse);
      expect(DiscoverTab.artists.neteaseOnly, isTrue);
      expect(DiscoverTab.artists.requiresLogin, isTrue);
      expect(DiscoverTab.charts.neteaseOnly, isFalse);
      expect(DiscoverTab.history.local, isTrue);
      expect(DiscoverTab.playlists.local, isFalse);
    });

    test('tryParse 往返并忽略未知值', () {
      for (final tab in DiscoverTab.values) {
        expect(DiscoverTab.tryParse(tab.wire), tab);
        expect(DiscoverTab.tryParse(tab), tab);
      }
      expect(DiscoverTab.tryParse('unknown'), isNull);
      expect(DiscoverTab.tryParse(null), isNull);
      expect(DiscoverTab.tryParse(3), isNull);
    });

    test('tab 栏顺序对齐 Qt（QQ 的 guess/new-songs 在 daily 之后）', () {
      expect(DiscoverTab.bar, <DiscoverTab>[
        DiscoverTab.playlists,
        DiscoverTab.daily,
        DiscoverTab.guess,
        DiscoverTab.newSongs,
        DiscoverTab.charts,
        DiscoverTab.albums,
        DiscoverTab.categories,
        DiscoverTab.artists,
        DiscoverTab.history,
      ]);
    });

    test('visible 只保留支持且有栏位的 tab，并保持栏位顺序', () {
      final visible = DiscoverTab.visible(const <DiscoverTab>[
        DiscoverTab.history,
        DiscoverTab.playlists,
        DiscoverTab.guess,
      ]);
      expect(visible, <DiscoverTab>[
        DiscoverTab.playlists,
        DiscoverTab.guess,
        DiscoverTab.history,
      ]);
      expect(() => visible.add(DiscoverTab.charts), throwsUnsupportedError);
    });

    test('本地音乐没有发现流', () {
      expect(DiscoverTab.providerHasDiscover(MusicProvider.netease), isTrue);
      expect(DiscoverTab.providerHasDiscover(MusicProvider.siren), isFalse);
      expect(DiscoverTab.providerHasDiscover(MusicProvider.qq), isTrue);
      expect(DiscoverTab.providerHasDiscover(MusicProvider.local), isFalse);
    });
  });
}