import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/gateways/discover_gateway.dart';
import 'package:rhine_music_database/app/gateways/gateway_runtime.dart';
import 'package:rhine_music_database/app/gateways/library_gateway.dart';
import 'package:rhine_music_database/app/gateways/login_gateway.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/accounts/domain/login_method.dart';
import 'package:rhine_music_database/features/discover/discover_route.dart';
import 'package:rhine_music_database/features/discover/discover_tab.dart';

import '../../support/fake_bridge_channel.dart';
import '../../support/fake_credential_store.dart';

void main() {
  late FakeBridgeChannel channel;
  late FakeCredentialStore credentials;
  late GatewayRuntime runtime;
  late BridgeLoginGateway login;

  setUp(() {
    channel = FakeBridgeChannel();
    credentials = FakeCredentialStore();
    runtime = GatewayRuntime(
      channel: channel,
      credentials: credentials,
      clock: () => DateTime.utc(2026, 11, 8, 10),
    );
    login = BridgeLoginGateway(
      runtime,
      clock: () => DateTime.utc(2026, 11, 8, 10),
    );
  });

  tearDown(() => runtime.dispose());

  Map<String, Object?> paramsAt(int index) =>
      channel.sent[index]['params']! as Map<String, Object?>;

  test('网易云二维码只取 key，图片由本地 QR 渲染', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      expect(route, '/login/qr/key');
      reply.respond(id, <String, Object?>{
        'code': 200,
        'data': <String, Object?>{'unikey': 'k1'},
      });
    };

    final ticket = await login.createQr(
      method: LoginMethod.neteaseQr,
      timestamp: '1700000000000',
    );

    expect(ticket.key, 'k1');
    expect(ticket.image, isEmpty);
    expect(channel.sent.map((request) => request['route']), <String>[
      '/login/qr/key',
    ]);
  });

  test('QQ 微信扫码只在 key 请求带 channel=wechat，create 不带', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      if (route == '/qq/login/qr/key') {
        reply.respond(id, <String, Object?>{
          'code': 200,
          'data': <String, Object?>{'unikey': 'k-qq'},
        });
      } else {
        reply.respond(id, <String, Object?>{
          'code': 200,
          'data': <String, Object?>{'qrimg': 'data:image/jpeg;base64,BBB'},
        });
      }
    };

    final ticket = await login.createQr(
      method: LoginMethod.qqWechat,
      timestamp: '1700000000000',
    );

    expect(ticket.key, 'k-qq');
    expect(channel.sent.map((request) => request['route']), <String>[
      '/qq/login/qr/key',
      '/qq/login/qr/create',
    ]);
    expect(paramsAt(0)['channel'], 'wechat');
    expect(paramsAt(1).containsKey('channel'), isFalse);
    expect(paramsAt(1)['key'], 'k-qq');
  });

  test('QQ 扫码成功写回 QQ 会话，不写占位账号', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      if (route == '/qq/login/qr/check') {
        reply.respond(id, <String, Object?>{
          'code': 803,
          'message': '授权成功',
        });
      } else if (route == '/native/qq/account') {
        reply.respond(
          id,
          <String, Object?>{
            'code': 200,
            'value': <Object?>['q9', 'QQ 用户'],
          },
          cookies: <String, String>{'qqmusic_session': 's'},
        );
      } else {
        reply.respond(id, <String, Object?>{'code': 200});
      }
    };

    final result = await login.checkQr(
      method: LoginMethod.qqQr,
      key: 'k-qq',
      timestamp: '1700000000000',
    );

    expect(result.isSuccess, isTrue);
    expect(credentials.writes, 1);
    final saved = credentials.record!;
    expect(saved.provider, MusicProvider.qq);
    expect(saved.uid, 'q9');
    expect(saved.cookies['qqmusic_session'], 's');
  });

  test('酷狗概念版二维码登录保存到 lite 存储键', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      if (route == '/kugou/login/qr/key') {
        reply.respond(id, <String, Object?>{
          'code': 200,
          'data': <String, Object?>{'unikey': 'kk'},
        });
      } else if (route == '/kugou/login/qr/check') {
        reply.respond(id, <String, Object?>{'code': 803});
      } else if (route == '/native/kugou/account') {
        reply.respond(
          id,
          <String, Object?>{
            'code': 200,
            'value': <Object?>['k9', '酷狗用户'],
          },
          kugouCredentials: <String, Object?>{'token': 't'},
        );
      } else {
        reply.respond(id, <String, Object?>{
          'code': 200,
          'data': <String, Object?>{
            'qrimg': 'data:image/png;base64,KKK',
          },
        });
      }
    };

    final ticket = await login.createQr(
      method: LoginMethod.kugouConceptQr,
      timestamp: '1700000000000',
    );
    expect(ticket.key, 'kk');
    expect(channel.sent.map((request) => request['route']), <String>[
      '/kugou/login/qr/key',
      '/kugou/login/qr/create',
    ]);

    final result = await login.checkQr(
      method: LoginMethod.kugouConceptQr,
      key: 'kk',
      timestamp: '1700000000000',
    );
    expect(result.isSuccess, isTrue);
    expect(credentials.writes, 1);
    expect(credentials.record!.edition, 'lite');
    expect(credentials.record!.kugouCredential, isNotNull);
  });

  test('手机号验证码登录走网易云路由并保存 MUSIC_U', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      if (route == '/login/cellphone') {
        reply.respond(id, <String, Object?>{'code': 200});
      } else if (route == '/native/netease/account') {
        reply.respond(
          id,
          <String, Object?>{
            'code': 200,
            'value': <Object?>['n9', '网易云用户'],
          },
          cookies: <String, String>{'MUSIC_U': 'm'},
        );
      } else {
        reply.respond(id, <String, Object?>{'code': 200});
      }
    };

    final account = await login.loginWithSms(
      phone: '13800138000',
      captcha: '1234',
    );

    expect(account.uid, 'n9');
    expect(channel.sent.first['route'], '/login/cellphone');
    final params = paramsAt(0);
    expect(params['phone'], '13800138000');
    expect(params['captcha'], '1234');
    expect(params['countrycode'], '86');
    expect(credentials.writes, 1);
    expect(credentials.record!.cookies['MUSIC_U'], 'm');
  });

  test('网易云 likedTracks 用 likedIDs 分页，不调用不存在的 likedSongs', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      if (route == '/native/netease/likedIDs') {
        reply.respondValue(id, <Object?>['1', '2', '3']);
      } else if (route == '/native/netease/songs') {
        reply.respondValue(id, <Object?>[
          <String, Object?>{'id': '3', 'title': '第三首', 'provider': 'netease'},
        ]);
      } else {
        fail('不应调用 ' + route);
      }
    };
    const account = Account(
      provider: MusicProvider.netease,
      uid: 'u1',
      nickname: '我',
      authenticated: true,
    );
    final library = BridgeLibraryGateway(
      runtime,
      clock: () => DateTime.utc(2026, 11, 8, 10),
    );

    final page = await library.likedTracks(account, offset: 2);

    expect(
      channel.sent.map((request) => request['route']),
      <String>['/native/netease/likedIDs', '/native/netease/songs'],
    );
    final params = channel.lastRequest['params']! as Map<String, Object?>;
    expect(params['args'], <Object?>[
      <String>['3'],
    ]);
    expect(page.items.single.id, '3');
    expect(page.total, 3);
    expect(page.rawCount, 1);
    expect(page.more, isFalse);
  });

  test('网易云歌单详情按 trackIds 分页取歌，不调用不存在的 trackPage', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      if (route == '/playlist/detail') {
        reply.respond(id, <String, Object?>{
          'code': 200,
          'playlist': <String, Object?>{
            'trackIds': <Object?>[1, 2],
          },
        });
      } else if (route == '/native/netease/songs') {
        reply.respondValue(id, <Object?>[
          <String, Object?>{'id': '2', 'title': '第二首', 'provider': 'netease'},
        ]);
      } else {
        fail('不应调用 ' + route);
      }
    };
    const account = Account(
      provider: MusicProvider.netease,
      uid: 'u1',
      nickname: '我',
      authenticated: true,
    );
    final playlist = Playlist.fromItem(
      const MediaItem(
        provider: 'netease',
        kind: MediaKind.playlist,
        id: 'p2',
        title: '歌单',
      ),
    );
    final library = BridgeLibraryGateway(
      runtime,
      clock: () => DateTime.utc(2026, 11, 8, 10),
    );

    final page = await library.playlistTracks(account, playlist, offset: 1);

    expect(channel.sent.first['route'], '/playlist/detail');
    expect(channel.lastRoute, '/native/netease/songs');
    final params = channel.lastRequest['params']! as Map<String, Object?>;
    expect(params['args'], <Object?>[
      <String>['2'],
    ]);
    expect(page.items.single.id, '2');
    expect(page.total, 2);
    expect(page.more, isFalse);
  });

  test('创建/改名/删除歌单使用原始写路由，改名返回新标题', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      if (route == '/playlist/create') {
        reply.respond(id, <String, Object?>{
          'code': 200,
          'playlist': <String, Object?>{
            'id': 'p1',
            'title': '新歌单',
            'provider': 'netease',
          },
        });
      } else {
        reply.respond(id, <String, Object?>{'code': 200});
      }
    };
    const account = Account(
      provider: MusicProvider.netease,
      uid: 'u1',
      nickname: '我',
      authenticated: true,
    );
    final library = BridgeLibraryGateway(
      runtime,
      clock: () => DateTime.utc(2026, 11, 8, 10),
    );

    final created = await library.createPlaylist(account, '新歌单');
    expect(created.id, 'p1');
    expect(created.title, '新歌单');

    final renamed = await library.renamePlaylist(account, created, '改名后');
    expect(renamed.id, 'p1');
    expect(renamed.title, '改名后');

    await library.deletePlaylist(account, renamed);
    expect(channel.sent.map((request) => request['route']), <String>[
      '/playlist/create',
      '/playlist/name/update',
      '/playlist/delete',
    ]);
    final deleteParams = channel.lastRequest['params']! as Map<String, Object?>;
    expect(deleteParams['id'], 'p1');
    expect(deleteParams['pid'], 'p1');
  });

  test('短信验证码仓储实例跨调用复用，60 秒限流不会被重建重置', () async {
    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      reply.respond(id, <String, Object?>{'code': 200});
    };

    await login.sendSmsCode(phone: '13800138000');
    expect(channel.lastRoute, '/captcha/sent');

    await expectLater(
      login.sendSmsCode(phone: '13800138000'),
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.kind,
          'kind',
          MusicFailureKind.rateLimited,
        ),
      ),
    );
    expect(
      channel.sent.where((request) => request['route'] == '/captcha/sent'),
      hasLength(1),
    );
  });

  test('资料库可用入口作用域消解同 uid 的酷狗双版本歧义', () async {
    final standard = AccountScope.forProvider(MusicProvider.kugou);
    final concept = AccountScope.forProvider(
      MusicProvider.kugou,
      edition: KugouEdition.concept,
    );
    const account = Account(
      provider: MusicProvider.kugou,
      uid: 'k1',
      nickname: '酷狗',
      authenticated: true,
    );
    runtime.rememberAccountScope(standard, account);
    runtime.rememberAccountScope(concept, account);
    channel.onSend = (request, reply) {
      reply.respondValue(request['id']! as int, <String, Object?>{
        'items': <Object?>[],
        'total': 0,
      });
    };

    final ambiguous = BridgeLibraryGateway(runtime);
    expect(
      () => ambiguous.playlists(account),
      throwsA(isA<MusicFailure>()),
    );
    expect(channel.sent, isEmpty);

    final preferred = BridgeLibraryGateway(
      runtime,
      preferredScope: concept,
    );
    final page = await preferred.playlists(account);
    expect(page.items, isEmpty);
    expect(channel.lastRoute, '/native/kugou/userPlaylists');
  });

  test('QQ 新歌速递把地区作为 newSongArea 透传，不当作分类', () async {
    channel.onSend = (request, reply) {
      reply.respondValue(request['id']! as int, <Object?>[]);
    };
    final discover = BridgeDiscoverGateway(runtime);
    final page = await discover.page(
      const DiscoverRequest.api(
        tab: DiscoverTab.newSongs,
        offset: 0,
        operation: 'discover',
        args: <Object?>['new-songs', 0, '6'],
      ),
      scope: AccountScope.forProvider(MusicProvider.qq),
    );
    expect(page.items, isEmpty);
    expect(channel.lastRoute, '/native/qq/discover');
    final params = channel.lastRequest['params']! as Map<String, Object?>;
    expect(params['args'], <Object?>['new-songs', 0, '6']);
  });

  test('发现页本地历史明确不支持，api/raw 才发请求', () async {
    final discover = BridgeDiscoverGateway(runtime);
    final scope = AccountScope.forProvider(MusicProvider.netease);

    expect(
      () => discover.page(
        const DiscoverRequest.local(tab: DiscoverTab.history),
        scope: scope,
      ),
      throwsA(
        isA<MusicFailure>().having(
          (failure) => failure.message,
          'message',
          '本地播放历史由应用层直接提供',
        ),
      ),
    );
    expect(channel.sent, isEmpty);

    channel.onSend = (request, reply) {
      final id = request['id']! as int;
      final route = request['route']! as String;
      if (route == '/playlist/catlist') {
        reply.respond(id, <String, Object?>{
          'code': 200,
          'sub': <Object?>[
            <String, Object?>{'name': '流行'},
          ],
        });
      } else {
        reply.respond(id, <String, Object?>{
          'code': 200,
          'result': <Object?>[],
          'total': 0,
        });
      }
    };

    final apiPage = await discover.page(
      const DiscoverRequest.api(
        tab: DiscoverTab.playlists,
        offset: 0,
        operation: 'discover',
        args: <Object?>['playlists', 0, '全部'],
      ),
      scope: scope,
    );
    expect(apiPage.items, isEmpty);
    expect(channel.lastRoute, '/personalized');

    final rawPage = await discover.page(
      const DiscoverRequest.raw(
        tab: DiscoverTab.playlists,
        offset: 0,
        route: '/personalized',
        field: 'result',
        kind: MediaKind.playlist,
      ),
      scope: scope,
    );
    expect(rawPage.items, isEmpty);

    final categories = await discover.categories(scope);
    expect(categories.single.name, '流行');
    expect(channel.lastRoute, '/playlist/catlist');
  });
}
