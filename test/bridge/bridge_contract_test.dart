import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/bridge/bridge_types.dart';
import 'package:rhine_music_database/bridge/route_ttl.dart';
import 'package:rhine_music_database/domain/provider.dart';

void main() {
  test('BridgeEnvelope 接受 worker 的 Set-Cookie 字符串数组', () {
    final envelope = BridgeEnvelope.tryParse(<String, Object?>{
      'id': 7,
      'body': <String, Object?>{'code': 200, 'value': <Object?>['1', '甲']},
      'cookies': <Object?>[
        'MUSIC_U=abc123; Path=/; HttpOnly; Max-Age=3600',
        'NMTID=xyz=; Path=/',
        '__csrf=internal',
      ],
    });
    expect(envelope, isNotNull);
    expect(envelope!.cookies['MUSIC_U'], 'abc123');
    expect(envelope.cookies['NMTID'], 'xyz=');
    expect(envelope.cookies['__csrf'], 'internal');
  });

  test('BridgeEnvelope 兼容 name→value 映射且拒绝缺 id/body', () {
    final envelope = BridgeEnvelope.tryParse(<String, Object?>{
      'id': 1,
      'body': <String, Object?>{'code': 200},
      'cookies': <String, Object?>{'MUSIC_U': 'token'},
    });
    expect(envelope!.cookies['MUSIC_U'], 'token');
    expect(BridgeEnvelope.tryParse(<String, Object?>{'body': <String, Object?>{}}), isNull);
    expect(BridgeEnvelope.tryParse(<String, Object?>{'id': '1', 'body': <String, Object?>{}}), isNull);
  });

  test('QQ 真实写路由 TTL 为 0，读路由为 60/900', () {
    for (final route in <String>[
      '/user/song/like',
      '/user/album/subscribe',
      '/user/playlist/subscribe',
      '/user/playlist/tracks',
      '/user/playlist/create',
      '/user/playlist/rename',
      '/user/playlist/delete',
      '/user/subscription-status',
      '/qq/user/song/like',
      '/like',
      '/playlist/delete',
      '/login/qr/check',
      '/getMusicPlay',
    ]) {
      expect(RouteTtl.forRaw(MusicProvider.qq, route), 0, reason: route);
    }
    expect(RouteTtl.forRaw(MusicProvider.qq, '/user/playlist'), 60);
    expect(RouteTtl.forRaw(MusicProvider.qq, '/qq/user/detail'), 60);
    expect(RouteTtl.forRaw(MusicProvider.qq, '/search'), 900);
  });

  test('酷狗只有 /register/dev 免缓存，登录与播放地址免缓存', () {
    expect(RouteTtl.forRaw(MusicProvider.kugou, '/register/dev'), 0);
    expect(RouteTtl.forRaw(MusicProvider.kugou, '/login/qr/key'), 0);
    expect(RouteTtl.forRaw(MusicProvider.kugou, '/song/url'), 0);
    expect(RouteTtl.forRaw(MusicProvider.kugou, '/register/other'), 900);
    expect(RouteTtl.forRaw(MusicProvider.kugou, '/user/playlist'), 60);
  });
}
