/// 作者测试（不执行）：响应缓存的作用域、读穿、失效与敏感字段清洗契约。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_response_cache.dart';
import 'package:rhine_music_database/cache/scoped_response_cache.dart';
import 'package:rhine_music_database/data/cache_store.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/discover/discover_route.dart';
import 'package:rhine_music_database/features/discover/discover_tab.dart';

const AccountScope _scope = AccountScope(MusicProvider.netease);

ResponseCacheClient _client(
  ScopedResponseCache cache, {
  String uid = 'uid-1',
}) =>
    ResponseCacheClient(
      cache: cache,
      scopeKeyOf: (AccountScope scope) => responseCacheScopeKey(scope, uid: uid),
    );

DetailResult _detail(String title) => DetailResult(
      value: MediaItem(
        provider: 'netease',
        kind: MediaKind.song,
        id: '1',
        title: title,
      ),
      tracks: <Track>[
        Track(provider: 'netease', id: '1', title: title),
      ],
    );

void main() {
  test('存储读穿：第二次读取不再回源', () async {
    final ScopedResponseCache cache = ScopedResponseCache(MemoryJsonCacheStore());
    final ResponseCacheClient client = _client(cache);
    var loads = 0;

    Future<DetailResult> load() async {
      loads++;
      return _detail('第一首');
    }

    final DetailResult first = await client.readThrough<DetailResult>(
      scope: _scope,
      key: ResponseCacheKeys.detail(
        const MediaItem(
          provider: 'netease',
          kind: MediaKind.song,
          id: '1',
          title: '第一首',
        ),
      ),
      ttl: const Duration(hours: 1),
      decode: decodeDetailResult,
      encode: encodeDetailResult,
      load: load,
    );
    final DetailResult second = await client.readThrough<DetailResult>(
      scope: _scope,
      key: ResponseCacheKeys.detail(
        const MediaItem(
          provider: 'netease',
          kind: MediaKind.song,
          id: '1',
          title: '第一首',
        ),
      ),
      ttl: const Duration(hours: 1),
      decode: decodeDetailResult,
      encode: encodeDetailResult,
      load: load,
    );

    expect(loads, 1);
    expect(first.value?.title, '第一首');
    expect(second.value?.title, '第一首');
  });

  test('作用域键包含 uid：不同账号不共享条目', () async {
    final ScopedResponseCache cache = ScopedResponseCache(MemoryJsonCacheStore());
    var uid = 'uid-a';
    final ResponseCacheClient client = ResponseCacheClient(
      cache: cache,
      scopeKeyOf: (AccountScope scope) => responseCacheScopeKey(scope, uid: uid),
    );
    var loads = 0;

    Future<DetailResult> load() async {
      loads++;
      return _detail('账号 ' + uid);
    }

    Future<DetailResult> read() => client.readThrough<DetailResult>(
          scope: _scope,
          key: 'detail|shared',
          ttl: const Duration(hours: 1),
          decode: decodeDetailResult,
          encode: encodeDetailResult,
          load: load,
        );

    await read();
    uid = 'uid-b';
    final DetailResult other = await read();

    expect(loads, 2);
    expect(other.value?.title, '账号 uid-b');
  });

  test('写入变更失效后重新回源', () async {
    final ScopedResponseCache cache = ScopedResponseCache(MemoryJsonCacheStore());
    final ResponseCacheClient client = _client(cache);
    var loads = 0;

    Future<DetailResult> load() async {
      loads++;
      return _detail('第 ' + loads.toString() + ' 次');
    }

    Future<DetailResult> read() => client.readThrough<DetailResult>(
          scope: _scope,
          key: 'detail|invalidate',
          ttl: const Duration(hours: 1),
          decode: decodeDetailResult,
          encode: encodeDetailResult,
          load: load,
        );

    await read();
    await read();
    expect(loads, 1);

    await client.invalidate(_scope, 'detail|invalidate');
    final DetailResult refreshed = await read();
    expect(loads, 2);
    expect(refreshed.value?.title, '第 2 次');
  });

  test('编码清洗播放直链与凭据，保留封面', () {
    final MediaItem item = MediaItem(
      provider: 'netease',
      kind: MediaKind.song,
      id: '1',
      title: '敏感字段',
      cover: 'https://example.com/cover.jpg',
      extra: <String, Object?>{
        'playUrl': 'https://example.com/secret-play.mp3',
        'play_url': 'https://example.com/secret-play-2.mp3',
        'token': 'secret-token',
        'cookie': 'secret-cookie',
        'apiKey': 'secret-api-key',
        'session': 'secret-session',
        'nested': <String, Object?>{
          'downloadUrl': 'https://example.com/secret-download.mp3',
          'album': '保留',
        },
      },
    );

    final Map<String, Object?> encoded = encodeMediaItem(item);
    final String text = jsonEncode(encoded);

    expect(encoded['title'], '敏感字段');
    expect(encoded['cover'], 'https://example.com/cover.jpg');
    expect(text.contains('secret-play'), isFalse);
    expect(text.contains('secret-token'), isFalse);
    expect(text.contains('secret-cookie'), isFalse);
    expect(text.contains('secret-api-key'), isFalse);
    expect(text.contains('secret-session'), isFalse);
    expect(text.contains('secret-download'), isFalse);
  });

  test('分页解码保留 Track 子类与总数', () {
    const Track track = Track(
      provider: 'netease',
      id: '9',
      title: '曲目',
    );
    const PageResult<MediaItem> page = PageResult<MediaItem>(
      items: <MediaItem>[track],
      total: 3,
      rawCount: 5,
      more: true,
      category: '流行',
      areas: <DiscoverArea>[DiscoverArea(id: '5', name: '全部')],
    );

    final Object? roundTripped = jsonDecode(jsonEncode(encodeMediaPage(page)));
    final PageResult<MediaItem> media = decodeMediaPage(roundTripped);
    final PageResult<Track> tracks = decodeTrackPage(roundTripped);

    expect(media.items.single, isA<Track>());
    expect(media.total, 3);
    expect(media.rawCount, 5);
    expect(media.more, isTrue);
    expect(media.category, '流行');
    expect(media.areas.single.name, '全部');
    expect(tracks.items.single.title, '曲目');
  });

  test('发现页键对参数 Map 顺序不敏感、对字段敏感', () {
    const DiscoverRequest first = DiscoverRequest.raw(
      tab: DiscoverTab.playlists,
      offset: 0,
      route: '/personalized',
      params: <String, Object?>{'limit': 30, 'area': '5'},
      field: 'result',
    );
    const DiscoverRequest reordered = DiscoverRequest.raw(
      tab: DiscoverTab.playlists,
      offset: 0,
      route: '/personalized',
      params: <String, Object?>{'area': '5', 'limit': 30},
      field: 'result',
    );
    const DiscoverRequest otherField = DiscoverRequest.raw(
      tab: DiscoverTab.playlists,
      offset: 0,
      route: '/personalized',
      params: <String, Object?>{'area': '5', 'limit': 30},
      field: 'data',
    );

    expect(
      ResponseCacheKeys.discover(first),
      ResponseCacheKeys.discover(reordered),
    );
    expect(
      ResponseCacheKeys.discover(first),
      isNot(ResponseCacheKeys.discover(otherField)),
    );
  });

  test('曲目页键区分 kind，并可按条目前缀失效', () async {
    final ScopedResponseCache cache = ScopedResponseCache(MemoryJsonCacheStore());
    final ResponseCacheClient client = _client(cache);
    const MediaItem playlist = MediaItem(
      provider: 'netease',
      kind: MediaKind.playlist,
      id: '42',
      title: '歌单',
    );
    const MediaItem album = MediaItem(
      provider: 'netease',
      kind: MediaKind.album,
      id: '42',
      title: '专辑',
    );
    expect(
      ResponseCacheKeys.trackPage(playlist, 0),
      isNot(ResponseCacheKeys.trackPage(album, 0)),
    );

    final Map<String, int> loads = <String, int>{};
    Future<PageResult<Track>> read(MediaItem item) {
      loads[item.kind.wire] = (loads[item.kind.wire] ?? 0) + 1;
      return client.readThrough<PageResult<Track>>(
        scope: _scope,
        key: ResponseCacheKeys.trackPage(item, 0),
        ttl: const Duration(hours: 1),
        decode: decodeTrackPage,
        encode: encodeMediaPage,
        load: () async => const PageResult<Track>(
          items: <Track>[
            Track(provider: 'netease', id: '1', title: '曲目'),
          ],
        ),
      );
    }

    await read(playlist);
    await read(album);
    await read(playlist);
    expect(loads['playlist'], 1);
    expect(loads['album'], 1);

    final int invalidated =
        await client.invalidatePrefix(_scope, ResponseCacheKeys.trackPagePrefix(playlist));
    expect(invalidated, 1);
    await read(playlist);
    expect(loads['playlist'], 2);
    expect(loads['album'], 1);
  });

  test('损坏的存储条目按 miss 回源', () async {
    final ScopedResponseCache cache = ScopedResponseCache(MemoryJsonCacheStore());
    final ResponseCacheClient client = _client(cache);
    var loads = 0;

    String decode(Object? json) {
      if (json is! String) {
        throw const FormatException('不是字符串');
      }
      return json;
    }

    Object? encode(String value) => <String, Object?>{'wrapped': value};

    Future<String> read() => client.readThrough<String>(
          scope: _scope,
          key: 'decode|corrupt',
          ttl: const Duration(minutes: 5),
          decode: decode,
          encode: encode,
          load: () async {
            loads++;
            return 'value-' + loads.toString();
          },
        );

    expect(await read(), 'value-1');
    expect(loads, 1);
    expect(await read(), 'value-2');
    expect(loads, 2);
  });

  test('失效失败保留键登记，恢复后仍可失效', () async {
    final _FailingInvalidateCache cache =
        _FailingInvalidateCache(MemoryJsonCacheStore());
    final ResponseCacheClient client = _client(cache);
    var loads = 0;

    Future<String> read() => client.readThrough<String>(
          scope: _scope,
          key: 'invalidate|retry',
          ttl: const Duration(minutes: 5),
          decode: (Object? json) => json! as String,
          encode: (String value) => value,
          load: () async {
            loads++;
            return 'value-' + loads.toString();
          },
        );

    await read();
    await read();
    expect(loads, 1);

    expect(await client.invalidate(_scope, 'invalidate|retry'), isFalse);
    cache.fail = false;
    expect(await client.invalidatePrefix(_scope, ''), 1);
    expect(await read(), 'value-2');
    expect(loads, 2);
  });

  test('搜索键带查询长度，竖线查询不会撞键', () {
    final String first = ResponseCacheKeys.search(
      MusicProvider.netease,
      MediaKind.song,
      'a|1',
      2,
    );
    final String second = ResponseCacheKeys.search(
      MusicProvider.netease,
      MediaKind.song,
      'a',
      12,
    );

    expect(first, isNot(second));
  });
}

class _FailingInvalidateCache extends ScopedResponseCache {
  _FailingInvalidateCache(JsonCacheStore store) : super(store);

  bool fail = true;

  @override
  Future<void> invalidate({required String scopeKey, required String key}) async {
    if (fail) {
      throw StateError('invalidate failed');
    }
    await super.invalidate(scopeKey: scopeKey, key: key);
  }
}
