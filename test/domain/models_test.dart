import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/models/lyrics.dart';
import 'package:rhine_music_database/domain/models/page_result.dart';
import 'package:rhine_music_database/domain/models/session.dart';
import 'package:rhine_music_database/domain/provider.dart';

import '../support/fixtures.dart';

void main() {
  group('Account', () {
    test('guest 按 provider 给出占位名', () {
      expect(Account.guest(MusicProvider.netease).nickname, '未登录');
      expect(Account.guest(MusicProvider.local).nickname, '本地音乐');
      expect(Account.guest(MusicProvider.siren).nickname, '本地收藏');
      expect(Account.guest(MusicProvider.netease).isSignedIn, isFalse);
    });

    test('json 往返', () {
      final account = Account(
        provider: MusicProvider.qq,
        uid: '123',
        nickname: 'QQ 用户',
        authenticated: true,
        vipLevel: 'vip',
        capabilities: const {'vip': true},
      );
      expect(Account.fromJson(account.toJson()), account);
      expect(account.isSignedIn, isTrue);
    });
  });

  group('LyricDocument', () {
    test('解析词级时间轴', () async {
      final raw = await loadFixture('lyric_document');
      final document = LyricDocument.fromJson(raw);
      expect(document.timing, LyricsTiming.word);
      expect(document.offset, const Duration(milliseconds: 120));
      expect(document.lines, hasLength(2));
      expect(document.lines.first.words, hasLength(2));
      expect(document.isEmpty, isFalse);
    });

    test('offset 钳制在 ±10 秒', () {
      final document = LyricDocument.empty('netease').withOffset(const Duration(seconds: 30));
      expect(document.offset, LyricDocument.maxOffset);
      final negative = LyricDocument.empty('netease').withOffset(const Duration(seconds: -30));
      expect(negative.offset, -LyricDocument.maxOffset);
    });

    test('lineIndexAt 计入 offset', () async {
      final document = LyricDocument.fromJson(await loadFixture('lyric_document'));
      expect(document.lineIndexAt(Duration.zero), isNull);
      expect(document.lineIndexAt(const Duration(milliseconds: 1000)), 0);
      expect(document.lineIndexAt(const Duration(milliseconds: 5000)), 1);
      expect(document.lineIndexAt(const Duration(seconds: 20)), 1);
    });

    test('lineIndexAt 正向偏移与 Qt 公式一致', () async {
      final document = LyricDocument.fromJson(await loadFixture('lyric_document'))
          .withOffset(const Duration(seconds: 3));
      // 3s 偏移后，0s 已落在第一行（1000ms）之后；减法公式会得到 null。
      expect(document.lineIndexAt(Duration.zero), 0);
      expect(document.lineIndexAt(const Duration(seconds: 2)), 1);
    });
  });

  group('PageResult', () {
    test('解析条目与区域', () {
      final page = PageResult.fromJson({
        'items': [
          {'id': '1', 'title': 'A'},
          {'id': '2', 'name': 'B'},
        ],
        'total': 30,
        'rawCount': 2,
        'more': true,
        'areas': [
          {'id': '5', 'name': '内地'},
        ],
      }, MediaKind.song);
      expect(page.items, hasLength(2));
      expect(page.total, 30);
      expect(page.more, isTrue);
      expect(page.areas.single.name, '内地');
      expect(
        PageResult.tracks({
          'items': [
            {'id': '1', 'title': 'A'},
          ],
        }).items,
        hasLength(1),
      );
    });
  });

  group('SessionSnapshot', () {
    test('11 个会话字段完整往返', () async {
      final raw = await loadFixture('session_snapshot');
      final snapshot = SessionSnapshot.fromJson(raw);
      expect(snapshot.provider, MusicProvider.netease);
      expect(snapshot.uid, '778899');
      expect(snapshot.current?.title, '晴天');
      expect(snapshot.queue, hasLength(2));
      expect(snapshot.index, 1);
      expect(snapshot.mode, PlaybackMode.shuffle);
      expect(snapshot.position, const Duration(milliseconds: 42000));
      expect(snapshot.requested, isTrue);
      expect(snapshot.preview, isFalse);
      expect(snapshot.browse.keyword, '周杰伦');
      expect(snapshot.browse.laneOffsets['2'], 15);
      expect(snapshot.browse.selectedLane, '2');
      expect(snapshot.browse.current?.title, '叶惠美');

      final restored = SessionSnapshot.fromJson(snapshot.toJson());
      expect(restored, snapshot);
      expect(restored.edition, 'standard');
    });

    test('旧档数字车道归一为字符串键', () {
      expect(BrowseSnapshot.fromJson(<String, Object?>{'selectedLane': 2}).selectedLane, '2');
      expect(BrowseSnapshot.fromJson(<String, Object?>{'selectedLane': 0}).selectedLane, '');
      expect(
        BrowseSnapshot.fromJson(<String, Object?>{'selectedLane': double.infinity}).selectedLane,
        '',
      );
    });

    test('非法 position 归零、index 越界由 safeIndex 钳制', () {
      final snapshot = SessionSnapshot.fromJson({
        'provider': 'qq',
        'position': -5,
        'index': 99,
        'queue': [
          {'provider': 'qq', 'id': 'a', 'title': 'A'},
        ],
      });
      expect(snapshot.position, Duration.zero);
      expect(snapshot.safeIndex, 0);
      expect(snapshot.currentTrack?.id, 'a');
    });

    test('provider 不匹配时丢弃 current 与 queue', () {
      final snapshot = SessionSnapshot.fromJson({
        'provider': 'kugou',
        'current': {'provider': 'netease', 'id': '1', 'title': 'X'},
        'queue': [
          {'provider': 'netease', 'id': '1', 'title': 'X'},
        ],
      });
      expect(snapshot.current, isNull);
      expect(snapshot.queue, isEmpty);
    });

    test('新歌地区默认与 Qt 一致为 5', () {
      expect(const BrowseSnapshot().newSongArea, '5');
      expect(BrowseSnapshot.fromJson(const <String, Object?>{}).newSongArea, '5');
    });

    test('browse 的 provider 与快照不一致时丢弃浏览定位', () {
      final snapshot = SessionSnapshot.fromJson(<String, Object?>{
        'provider': 'qq',
        'browse': <String, Object?>{
          'provider': 'netease',
          'tab': 'search',
          'keyword': 'x',
          'newSongArea': '3',
        },
      });
      expect(snapshot.browse.provider, MusicProvider.qq);
      expect(snapshot.browse.tab, 'discover');
      expect(snapshot.browse.keyword, '');
    });

    test('同 provider 的 browse 原样保留', () {
      final snapshot = SessionSnapshot.fromJson(<String, Object?>{
        'provider': 'qq',
        'browse': <String, Object?>{'provider': 'qq', 'tab': 'search', 'keyword': 'y'},
      });
      expect(snapshot.browse.tab, 'search');
      expect(snapshot.browse.keyword, 'y');
    });

    test('copyWith(current: null) 显式清空当前曲目', () {
      final snapshot = SessionSnapshot(
        provider: MusicProvider.qq,
        current: Track(provider: 'qq', id: '1', title: 'A'),
      );
      expect(snapshot.copyWith().current, isNotNull);
      expect(snapshot.copyWith(index: 2).current, isNotNull);
      expect(snapshot.copyWith(current: null).current, isNull);
    });

    test('未知 mode 回退 all', () {
      expect(PlaybackMode.parse('nope'), PlaybackMode.all);
      expect(PlaybackMode.parse('one'), PlaybackMode.one);
    });
  });
}
