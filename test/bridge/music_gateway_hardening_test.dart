import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/music_gateway.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import '../support/fake_bridge_channel.dart';

void main() {
  late FakeBridgeChannel channel;
  late MusicGateway gateway;

  setUp(() {
    channel = FakeBridgeChannel();
    gateway = MusicGateway(channel: channel);
  });

  tearDown(() async {
    await gateway.dispose();
  });

  test('响应流关闭（Worker 退出）立即失败在途请求', () async {
    final future = gateway.raw('/pending', dedupe: false);
    await channel.close();
    await expectLater(
      future,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.workerExited)),
    );
  });

  test('request 暴露 request id，cancel 真正可用', () async {
    int? issued;
    final future = gateway.raw('/cancel-me', dedupe: false, onRequestId: (id) => issued = id);
    expect(issued, isNotNull);
    gateway.cancel(issued!);
    await expectLater(
      future,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.cancelled)),
    );
  });

  test('失败响应携带的 Set-Cookie 仍被吸收', () async {
    final future = gateway.account();
    channel.respond(
      channel.lastId,
      <String, Object?>{'code': 401, 'message': '登录过期'},
      cookies: <String, String>{'MUSIC_U': 'refreshed', 'NMTID': ''},
    );
    await expectLater(
      future,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.authExpired)),
    );
    expect(gateway.cookies['MUSIC_U'], 'refreshed');
    expect(gateway.cookies.containsKey('NMTID'), isFalse);
  });

  test('畸形 200 不进入缓存，后续请求继续发网络', () async {
    final first = gateway.callOperation('songs', <Object?>[<String>['1']]);
    channel.respond(channel.lastId, <String, Object?>{'code': 200});
    await expectLater(
      first,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.upstreamFormat)),
    );
    final second = gateway.callOperation('songs', <Object?>[<String>['1']]);
    expect(channel.sent, hasLength(2));
    channel.respondValue(channel.lastId, <Object?>[<String, Object?>{'id': '1', 'title': '歌'}]);
    await second;
  });

  test('writeAttempted 502 归类为写结果未确认', () async {
    final future = gateway.raw('/like', params: <String, Object?>{'id': '1'}, dedupe: false);
    channel.respond(channel.lastId, <String, Object?>{
      'code': 502,
      'message': '写操作结果未确认，请刷新后重试',
      'writeAttempted': true,
      'retryable': false,
    });
    await expectLater(
      future,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.writeUnconfirmed)),
    );
  });

  test('mutate 不把空 value 当成功', () async {
    final future = gateway.mutate('/like', <String, Object?>{'id': '1'});
    channel.respondValue(channel.lastId, null);
    await expectLater(
      future,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.writeUnconfirmed)),
    );
  });

  test('默认超时 30 秒、缓存上限 256，edition/token 变化会隔离旧缓存', () async {
    expect(gateway.requestTimeout, const Duration(seconds: 30));
    expect(gateway.maxCacheEntries, 256);

    final first = gateway.search('edition');
    channel.respondValue(channel.lastId, <String, Object?>{'items': <Object?>[]});
    await first;
    expect(channel.sent, hasLength(1));

    gateway.setEdition('concept');
    final second = gateway.search('edition');
    expect(channel.lastRequest['params'], <String, Object?>{
      'args': <Object?>['edition', 'song', 0],
    });
    expect(channel.sent, hasLength(2));
    channel.respondValue(channel.lastId, <String, Object?>{'items': <Object?>[]});
    await second;

    gateway.updateToken('token-a');
    final third = gateway.search('edition');
    expect(channel.sent, hasLength(3));
    channel.respondValue(channel.lastId, <String, Object?>{'items': <Object?>[]});
    await third;
  });

  test('缓存超过 maxEntries 时逐出旧条目', () async {
    final small = MusicGateway(
      channel: channel,
      maxCacheEntries: 1,
      log: (String message) {},
      clock: () => DateTime(2026, 1, 1),
    );
    final first = small.search('a');
    channel.respondValue(channel.lastId, <String, Object?>{'items': <Object?>[]});
    await first;
    final second = small.search('b');
    channel.respondValue(channel.lastId, <String, Object?>{'items': <Object?>[]});
    await second;
    final third = small.search('a');
    expect(channel.sent, hasLength(3));
    channel.respondValue(channel.lastId, <String, Object?>{'items': <Object?>[]});
    await third;
    await small.dispose();
  });

  test('playback 空地址是上游格式错误，preview 才是试听不可用', () async {
    const track = Track(provider: 'netease', id: '1', title: '晴天');
    final playback = gateway.playback(track);
    channel.respondValue(channel.lastId, <String, Object?>{'url': ''});
    await expectLater(
      playback,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.upstreamFormat)),
    );

    final preview = gateway.preview(track);
    channel.respondValue(channel.lastId, <String, Object?>{'url': ''});
    await expectLater(
      preview,
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.previewUnavailable)),
    );
  });

  test('likedSongs/likedAlbums 支持 offset，discover 默认分类为全部', () async {
    final songs = gateway.likedSongs(offset: 20);
    expect(channel.lastRequest['params'], <String, Object?>{
      'args': <Object?>[20],
    });
    channel.respondValue(channel.lastId, <Object?>{'items': <Object?>[], 'total': 0});
    await songs;

    final albums = gateway.likedAlbums(offset: 10);
    expect(channel.lastRequest['params'], <String, Object?>{
      'args': <Object?>[10],
    });
    channel.respondValue(channel.lastId, <Object?>{'items': <Object?>[], 'total': 0});
    await albums;

    // 网易云分类走原始路由，分类参数缺省为「全部」。
    final discover = gateway.discover('categories');
    expect(channel.lastRoute, '/top/playlist');
    expect(channel.lastRequest['params'], <String, Object?>{
      'cat': '全部',
      'limit': 30,
      'offset': 0,
    });
    channel.respond(channel.lastId, <String, Object?>{
      'code': 200,
      'playlists': <Object?>[],
      'more': false,
    });
    await discover;
  });
}
