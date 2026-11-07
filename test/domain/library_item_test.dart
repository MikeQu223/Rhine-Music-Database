import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';

import '../support/fixtures.dart';

void main() {
  group('MediaItemCodec 解析', () {
    test('解析网易云歌曲并生成稳定 key', () async {
      final raw = await loadFixture('netease_song');
      final track = MediaItemCodec.track(raw);
      expect(track, isNotNull);
      expect(track!.id, '1901371647');
      expect(track.key, 'netease:song:1901371647');
      expect(track.kind, MediaKind.song);
      expect(track.duration, const Duration(milliseconds: 269000));
      expect(track.artists.single.name, '周杰伦');
      expect(track.artistsLabel, '周杰伦');
      expect(track.album, '叶惠美');
      expect(track.albumId, '1899363');
    });

    test('平台私有字段进入 extra 并在序列化后保留', () async {
      final raw = await loadFixture('qq_album');
      final album = MediaItemCodec.album(raw);
      expect(album, isNotNull);
      expect(album!.extra['chart'], false);
      final restored = MediaItemCodec.fromJson(album.toJson());
      expect(restored, album);
      expect(restored.kind, MediaKind.album);
    });

    test('酷狗歌曲保留 albumAudioID', () async {
      final raw = await loadFixture('kugou_song');
      final track = MediaItemCodec.track(raw)!;
      expect(track.albumAudioId, '987654321');
      expect(track.albumId, '123456');
      expect(track.playbackPayload()['albumAudioID'], '987654321');
    });

    test('歌单 special 标记可读取', () async {
      final raw = await loadFixture('playlist_special');
      final playlist = MediaItemCodec.playlist(raw)!;
      expect(playlist.special, isTrue);
      expect(playlist.owned, isFalse);
      expect(playlist.creatorId, '778899');
      expect(playlist.kind, MediaKind.playlist);
    });

    test('无效 id 或缺失标题返回 null', () {
      expect(MediaItemCodec.track({'id': '', 'title': '空'}), isNull);
      expect(MediaItemCodec.track({'id': '1'}), isNull);
      expect(MediaItemCodec.track('not-a-map'), isNull);
      expect(MediaItemCodec.track({'id': 1901371647, 'title': '数字 id 不接受'}), isNull);
    });

    test('过滤无名歌手', () {
      final track = MediaItemCodec.track({
        'id': '42',
        'title': '无题',
        'artists': [
          {'id': '1', 'name': ''},
          {'id': '2', 'name': '某人'},
        ],
      });
      expect(track!.artists.map((artist) => artist.name), ['某人']);
      expect(track.artistsLabel, '某人');
    });

    test('字符串时长按毫秒解析', () {
      final track = MediaItemCodec.track({'id': '7', 'title': 'A', 'duration': '90000'});
      expect(track!.duration, const Duration(milliseconds: 90000));
    });

    test('toJson 与 fromJson 往返保持相等', () {
      final track = MediaItemCodec.track({
        'id': '11',
        'title': 'B',
        'artist': 'C',
        'artists': [
          {'id': '3', 'name': 'C'},
        ],
        'albumID': '9',
        'cover': 'https://example.com/c.jpg',
        'duration': 1000,
        'albumAudioID': '88',
      })!;
      final restored = MediaItemCodec.track(track.toJson())!;
      expect(restored, track);
      expect(restored.albumAudioId, '88');
    });

    test('列表解析跳过非法条目', () {
      final items = MediaItemCodec.list([
        {'id': '1', 'title': 'ok'},
        {'id': 2, 'title': 'bad'},
        null,
      ], MediaKind.song);
      expect(items, hasLength(1));
      expect(items.single.id, '1');
    });
  });

  group('typed views', () {
    test('未标注标记默认 false', () {
      final playlist = Playlist(provider: 'netease', id: '1', title: 'P');
      expect(playlist.owned, isFalse);
      expect(playlist.chart, isFalse);
      expect(playlist.special, isFalse);
      expect(playlist.listType, 0);
    });

    test('ArtistItem 与 Track.fromItem 保留字段', () {
      final item = MediaItem(provider: 'qq', kind: MediaKind.song, id: 'x', title: 't');
      final track = Track.fromItem(item);
      expect(track.id, 'x');
      final artist = ArtistItem(provider: 'qq', id: 'y', title: 'a');
      expect(artist.kind, MediaKind.artist);
    });
  });
}
