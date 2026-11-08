import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/cache/scoped_response_cache.dart';
import 'package:rhine_music_database/data/cache_store.dart';

const String _scope = 'provider:netease|edition:standard|uid:42';
const String _otherScope = 'provider:netease|edition:standard|uid:43';
const Duration _ttl = Duration(minutes: 5);

Map<String, Object?> _decodeMap(Object? json) =>
    (json as Map<Object?, Object?>).cast<String, Object?>();

void main() {
  group('ScopedResponseCache', () {
    test('同一 scope 命中缓存，不重复 load', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      var loads = 0;
      Future<Map<String, Object?>> load() async {
        loads++;
        return <String, Object?>{'title': 'night'};
      }

      Future<Map<String, Object?>> read() =>
          cache.readThrough<Map<String, Object?>>(
            scopeKey: _scope,
            key: 'track:1',
            ttl: _ttl,
            decode: _decodeMap,
            encode: (value) => value,
            load: load,
          );

      expect(await read(), <String, Object?>{'title': 'night'});
      expect(await read(), <String, Object?>{'title': 'night'});
      expect(loads, 1);
      expect(store.writes, hasLength(1));
    });

    test('不同 scope 不共享缓存', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      var loads = 0;
      Future<String> load() async {
        loads++;
        return 'value-$loads';
      }

      Future<String> read(String scope) => cache.readThrough<String>(
            scopeKey: scope,
            key: 'k',
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (value) => value,
            load: load,
          );

      expect(await read(_scope), 'value-1');
      expect(await read(_otherScope), 'value-2');
      expect(await read(_scope), 'value-1');
      expect(loads, 2);
    });

    test('同一 (scope,key) 并发 load 只执行一次', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final gate = Completer<String>();
      var loads = 0;
      Future<String> load() {
        loads++;
        return gate.future;
      }

      Future<String> read() => cache.readThrough<String>(
            scopeKey: _scope,
            key: 'k',
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (value) => value,
            load: load,
          );

      final first = read();
      final second = read();
      await Future<void>.delayed(Duration.zero);
      expect(loads, 1);
      gate.complete('shared');
      expect(await first, 'shared');
      expect(await second, 'shared');
      expect(loads, 1);
    });

    test('不同 decoder 的等待者不 unsafe cast，而是解码共享 JSON', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final gate = Completer<String>();
      var loads = 0;
      final stringFuture = cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () {
          loads++;
          return gate.future;
        },
      );
      final lengthFuture = cache.readThrough<int>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => (json as String).length,
        encode: (value) => value,
        load: () async {
          loads++;
          return 99;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(loads, 1);
      gate.complete('abcd');
      expect(await stringFuture, 'abcd');
      expect(await lengthFuture, 4);
      expect(loads, 1);
    });

    test('缓存读失败按 miss 回源', () async {
      final store = _FakeStore()..readError = StateError('disk');
      final cache = ScopedResponseCache(store);
      var loads = 0;
      final value = await cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () async {
          loads++;
          return 'fresh';
        },
      );
      expect(value, 'fresh');
      expect(loads, 1);
      expect(store.writes, hasLength(1));
    });

    test('缓存反序列化失败按 miss 回源', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      var loads = 0;
      Future<String> readString() => cache.readThrough<String>(
            scopeKey: _scope,
            key: 'k',
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (value) => value,
            load: () async {
              loads++;
              return 'raw';
            },
          );
      expect(await readString(), 'raw');
      final value = await cache.readThrough<int>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as int,
        encode: (value) => value,
        load: () async {
          loads++;
          return 7;
        },
      );
      expect(value, 7);
      expect(loads, 2);
    });

    test('源失败不产生假成功，错误原样上抛', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final error = StateError('source down');
      await expectLater(
        cache.readThrough<String>(
          scopeKey: _scope,
          key: 'k',
          ttl: _ttl,
          decode: (json) => json as String,
          encode: (value) => value,
          load: () async => throw error,
        ),
        throwsA(same(error)),
      );
      expect(store.writes, isEmpty);
    });

    test('缓存读失败后源失败仍上抛源错误', () async {
      final store = _FakeStore()..readError = StateError('cache');
      final cache = ScopedResponseCache(store);
      final sourceError = StateError('source');
      await expectLater(
        cache.readThrough<String>(
          scopeKey: _scope,
          key: 'k',
          ttl: _ttl,
          decode: (json) => json as String,
          encode: (value) => value,
          load: () async => throw sourceError,
        ),
        throwsA(same(sourceError)),
      );
    });

    test('缓存写失败不毁掉成功结果', () async {
      final store = _FakeStore()..writeError = StateError('disk full');
      final cache = ScopedResponseCache(store);
      final value = await cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () async => 'ok',
      );
      expect(value, 'ok');
      expect(store.writes, isEmpty);
    });

    test('日志接收方抛错不改变请求结果', () async {
      final store = _FakeStore()..readError = StateError('cache');
      final cache = ScopedResponseCache(
        store,
        log: (message) {
          throw StateError('log sink');
        },
      );
      final value = await cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () async => 'ok',
      );
      expect(value, 'ok');
    });

    test('clear 同步推进代数：旧 load 不写回，新请求不复用旧 flight', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final oldGate = Completer<String>();
      final newGate = Completer<String>();
      var loads = 0;
      Future<String> read(Future<String> Function() load) =>
          cache.readThrough<String>(
            scopeKey: _scope,
            key: 'k',
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (value) => value,
            load: load,
          );

      final oldFuture = read(() {
        loads++;
        return oldGate.future;
      });
      await Future<void>.delayed(Duration.zero);
      expect(loads, 1);

      final clearing = cache.clear();
      final newFuture = read(() {
        loads++;
        return newGate.future;
      });
      await Future<void>.delayed(Duration.zero);
      expect(loads, 2);

      oldGate.complete('old');
      newGate.complete('new');
      expect(await oldFuture, 'old');
      expect(await newFuture, 'new');
      await clearing;
      expect(store.writes, hasLength(1));
      expect(store.values.values.single, 'new');
    });

    test('clear 失败上抛，旧 load 仍不能写回', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final gate = Completer<String>();
      var loads = 0;
      final pending = cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () {
          loads++;
          return gate.future;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(loads, 1);

      final error = StateError('clear failed');
      store.clearError = error;
      await expectLater(cache.clear(), throwsA(same(error)));
      gate.complete('old');
      expect(await pending, 'old');
      expect(store.writes, isEmpty);
    });

    test('invalidate 只让目标 key 重新回源', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      var loads = 0;
      Future<String> read(String key, String value) =>
          cache.readThrough<String>(
            scopeKey: _scope,
            key: key,
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (encoded) => encoded,
            load: () async {
              loads++;
              return value;
            },
          );

      expect(await read('a', 'a1'), 'a1');
      expect(await read('b', 'b1'), 'b1');
      await cache.invalidate(scopeKey: _scope, key: 'a');
      expect(await read('a', 'a2'), 'a2');
      expect(await read('b', 'b2'), 'b1');
      expect(loads, 3);
    });

    test('load 同步抛错转成失败 Future 并清理 singleflight', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      var loads = 0;
      Future<String> load() {
        loads++;
        if (loads == 1) {
          throw StateError('sync');
        }
        return Future<String>.value('ok');
      }

      Future<String> read() => cache.readThrough<String>(
            scopeKey: _scope,
            key: 'k',
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (value) => value,
            load: load,
          );

      await expectLater(read(), throwsA(isA<StateError>()));
      expect(await read(), 'ok');
      expect(loads, 2);
    });

    test('ttl 原样传给底层 store', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      await cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: const Duration(minutes: 2),
        decode: (json) => json as String,
        encode: (value) => value,
        load: () async => 'v',
      );
      expect(store.ttls, <Duration>[const Duration(minutes: 2)]);
    });

    test('空 scopeKey 或空 key 返回参数错误 Future', () async {
      final cache = ScopedResponseCache(_FakeStore());
      Future<String> read({required String scopeKey, required String key}) =>
          cache.readThrough<String>(
            scopeKey: scopeKey,
            key: key,
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (value) => value,
            load: () async => 'unused',
          );

      await expectLater(read(scopeKey: '', key: 'k'), throwsArgumentError);
      await expectLater(read(scopeKey: _scope, key: ''), throwsArgumentError);
    });

    test('失败日志不包含 key 或凭据', () async {
      final store = _FakeStore()..readError = StateError('cache');
      final events = <String>[];
      final cache = ScopedResponseCache(store, log: events.add);
      const secret = 'token=super-secret';
      await cache.readThrough<String>(
        scopeKey: _scope,
        key: secret,
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () async => 'ok',
      );
      expect(events, isNotEmpty);
      expect(events.join('\n'), isNot(contains('super-secret')));
      expect(events.join('\n'), isNot(contains('uid:42')));
    });

    test('stats 与 log 委托底层 store', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      await cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () async => 'v',
      );
      expect(cache.stats.entries, 1);
      expect(cache.log, store.log);
    });

    test('超长底层 key 绕过缓存直接 load', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      var loads = 0;
      final value = await cache.readThrough<String>(
        scopeKey: List<String>.filled(1100, 's').join(),
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () async {
          loads++;
          return 'bypass';
        },
      );
      expect(value, 'bypass');
      expect(loads, 1);
      expect(store.reads, isEmpty);
      expect(store.writes, isEmpty);
    });

    test('encode 失败不写缓存但保留成功结果', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      var loads = 0;
      Future<String> read() => cache.readThrough<String>(
            scopeKey: _scope,
            key: 'k',
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (value) {
              throw StateError('encode');
            },
            load: () async {
              loads++;
              return 'ok';
            },
          );
      expect(await read(), 'ok');
      expect(await read(), 'ok');
      expect(loads, 2);
      expect(store.writes, isEmpty);
    });

    test('encode 为 null 时不写缓存', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final value = await cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => null,
        load: () async => 'ok',
      );
      expect(value, 'ok');
      expect(store.writes, isEmpty);
    });

    test('encode 为 null 时不同 T 的等待者独立回源，不 decode null', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final gate = Completer<String>();
      var loads = 0;
      final stringFuture = cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => null,
        load: () {
          loads++;
          return gate.future;
        },
      );
      final intFuture = cache.readThrough<int>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json == null ? -1 : (json as int),
        encode: (value) => value,
        load: () async {
          loads++;
          return 42;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(loads, 1);
      gate.complete('abcd');
      expect(await stringFuture, 'abcd');
      expect(await intFuture, 42);
      expect(loads, 2);
      expect(store.values.values.single, 42);
    });

    test('clear 后旧调用的 decoder collision 回源不写回', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final gate = Completer<String>();
      var loads = 0;
      final stringFuture = cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => null,
        load: () {
          loads++;
          return gate.future;
        },
      );
      final intFuture = cache.readThrough<int>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as int,
        encode: (value) => value,
        load: () async {
          loads++;
          return 42;
        },
      );
      await Future<void>.delayed(Duration.zero);
      final clearing = cache.clear();
      gate.complete('abcd');
      expect(await stringFuture, 'abcd');
      expect(await intFuture, 42);
      await clearing;
      expect(loads, 2);
      expect(store.writes, isEmpty);
      expect(store.values, isEmpty);
    });

    test('invalidate 使在途 load 不能写回', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final gate = Completer<String>();
      final pending = cache.readThrough<String>(
        scopeKey: _scope,
        key: 'k',
        ttl: _ttl,
        decode: (json) => json as String,
        encode: (value) => value,
        load: () => gate.future,
      );
      await Future<void>.delayed(Duration.zero);
      await cache.invalidate(scopeKey: _scope, key: 'k');
      gate.complete('old');
      expect(await pending, 'old');
      expect(store.writes, isEmpty);
    });

    test('invalidate 删除失败上抛', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      final error = StateError('remove failed');
      store.removeError = error;
      await expectLater(
        cache.invalidate(scopeKey: _scope, key: 'k'),
        throwsA(same(error)),
      );
    });

    test('长度前缀避免 scope 与 key 的分隔符歧义', () async {
      final store = _FakeStore();
      final cache = ScopedResponseCache(store);
      var loads = 0;
      Future<String> read(String scope, String key, String value) =>
          cache.readThrough<String>(
            scopeKey: scope,
            key: key,
            ttl: _ttl,
            decode: (json) => json as String,
            encode: (encoded) => encoded,
            load: () async {
              loads++;
              return value;
            },
          );
      expect(await read('ab', 'c', 'one'), 'one');
      expect(await read('a', 'bc', 'two'), 'two');
      expect(await read('ab', 'c', 'unused'), 'one');
      expect(loads, 2);
    });
  });
}

class _FakeStore implements JsonCacheStore {
  final Map<String, Object?> values = <String, Object?>{};
  final List<String> writes = <String>[];
  final List<String> reads = <String>[];
  final List<Duration> ttls = <Duration>[];
  final List<String> _log = <String>[];

  Object? readError;
  Object? writeError;
  Object? removeError;
  Object? clearError;

  @override
  Future<Object?> get(String key) async {
    reads.add(key);
    final error = readError;
    if (error != null) {
      throw error;
    }
    return values[key];
  }

  @override
  Future<void> put(
    String key,
    Object? value, {
    Duration ttl = const Duration(minutes: 15),
  }) async {
    final error = writeError;
    if (error != null) {
      throw error;
    }
    writes.add(key);
    ttls.add(ttl);
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    final error = removeError;
    if (error != null) {
      throw error;
    }
    values.remove(key);
  }

  @override
  Future<void> clear() async {
    final error = clearError;
    if (error != null) {
      throw error;
    }
    values.clear();
    _log.add('cache.clear');
  }

  @override
  JsonCacheStats get stats => JsonCacheStats(entries: values.length);

  @override
  List<String> get log => List<String>.unmodifiable(_log);
}
