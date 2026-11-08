import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/key_value_store.dart';
import 'package:rhine_music_database/platform/shared_preferences_key_value_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    // setMockInitialValues 装的是内存实现：setValue/remove 恒返回 true，
    // 所以这里验证适配器契约（读写删与缓存同步），不覆盖平台失败分支；
    // 平台失败分支见文末「平台失败分支」，用注入后端覆盖。
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<SharedPreferencesKeyValueStore> openStore() async =>
      SharedPreferencesKeyValueStore(await SharedPreferences.getInstance());

  test('缺失键返回 null，空字符串是合法值', () async {
    final store = await openStore();
    expect(await store.read('theme'), isNull);
    await store.write('theme', '');
    expect(await store.read('theme'), '');
  });

  test('写穿插件缓存：reload() 后仍能从存储层读回', () async {
    final store = await openStore();
    await store.write('theme', 'dark');
    await store.write('quality', 'hires');

    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();

    final reopened = await openStore();
    expect(await reopened.read('theme'), 'dark');
    expect(await reopened.read('quality'), 'hires');
    expect(await reopened.read('missing'), isNull);
  });

  test('覆盖写入只保留最新值', () async {
    final store = await openStore();
    await store.write('theme', 'light');
    await store.write('theme', 'dark');
    expect(await store.read('theme'), 'dark');
  });

  test('删除后 reload 不再存在，删除缺失键是空操作', () async {
    final store = await openStore();
    await store.write('theme', 'dark');
    await store.write('quality', 'hires');
    await store.remove('theme');
    await store.remove('absent');

    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();

    expect(preferences.getString('theme'), isNull);
    expect(preferences.getString('quality'), 'hires');
    expect(await store.read('theme'), isNull);
  });

  test('未等待写入完成时，排队的读仍能看到新值', () async {
    final store = await openStore();
    final pendingWrite = store.write('search-history', '["a","b","c"]');
    final pendingRead = store.read('search-history');
    expect(await pendingRead, '["a","b","c"]');
    await pendingWrite;
  });

  test('非字符串值按缺失处理并记录类型', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'play-count': 3});
    final logs = <String>[];
    final store = SharedPreferencesKeyValueStore(
      await SharedPreferences.getInstance(),
      log: logs.add,
    );
    expect(await store.read('play-count'), isNull);
    expect(logs.single, 'prefs.type-mismatch play-count (int)');
  });

  test('open() 读取既有平台值', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'theme': 'dark'});
    final store = await SharedPreferencesKeyValueStore.open();
    expect(await store.read('theme'), 'dark');
  });

  test('实现 KeyValueStore 契约，可注入偏好读写', () async {
    final KeyValueStore store = await openStore();
    await store.write('account-id-netease', '42');
    expect(await store.read('account-id-netease'), '42');
    await store.remove('account-id-netease');
    expect(await store.read('account-id-netease'), isNull);
  });

  // 下列用例覆盖 InMemory 平台实现永远造不出来的失败分支：setValue/remove
  // 返回 false、平台抛异常、失败后的 reload() 也失败。
  group('平台失败分支（注入后端）', () {
    test('write 平台返回 false：抛 StateError、请求 reload、不留幻值', () async {
      final backend = _FakePreferencesBackend()..setStringResult = false;
      final logs = <String>[];
      final store = SharedPreferencesKeyValueStore.withBackend(
        backend,
        log: logs.add,
      );

      await expectLater(store.write('theme', 'dark'), throwsStateError);

      expect(backend.reloadCalls, 1);
      expect(await store.read('theme'), isNull);
      expect(logs, hasLength(1));
      expect(logs.single, contains('prefs.write-failed theme'));
      expect(logs.single, contains('rejected write: theme'));
    });

    test('write 平台抛异常：异常原样传出且仍请求 reload', () async {
      final failure = PlatformException(code: 'disk-full');
      final backend = _FakePreferencesBackend()..setStringError = failure;
      final store = SharedPreferencesKeyValueStore.withBackend(backend);

      await expectLater(store.write('theme', 'dark'), throwsA(same(failure)));

      expect(backend.reloadCalls, 1);
      expect(await store.read('theme'), isNull);
    });

    test('remove 平台返回 false：抛 StateError 且平台真值仍在', () async {
      final backend = _FakePreferencesBackend(<String, Object>{'theme': 'dark'})
        ..removeResult = false;
      final logs = <String>[];
      final store = SharedPreferencesKeyValueStore.withBackend(
        backend,
        log: logs.add,
      );

      await expectLater(store.remove('theme'), throwsStateError);

      expect(backend.reloadCalls, 1);
      expect(await store.read('theme'), 'dark');
      expect(logs.single, contains('prefs.remove-failed theme'));
      expect(logs.single, contains('rejected remove: theme'));
    });

    test('remove 平台抛异常：异常原样传出且仍请求 reload', () async {
      final failure = PlatformException(code: 'io');
      final backend = _FakePreferencesBackend(<String, Object>{'theme': 'dark'})
        ..removeError = failure;
      final store = SharedPreferencesKeyValueStore.withBackend(backend);

      await expectLater(store.remove('theme'), throwsA(same(failure)));

      expect(backend.reloadCalls, 1);
      expect(await store.read('theme'), 'dark');
    });

    test('reload 也失败：不遮蔽原始异常，两条日志都在', () async {
      final original = PlatformException(code: 'disk-full');
      final backend = _FakePreferencesBackend()
        ..setStringError = original
        ..reloadError = Exception('reload down');
      final logs = <String>[];
      final store = SharedPreferencesKeyValueStore.withBackend(
        backend,
        log: logs.add,
      );

      await expectLater(store.write('theme', 'dark'), throwsA(same(original)));

      expect(logs, hasLength(2));
      expect(logs[0], contains('prefs.write-failed theme'));
      expect(logs[0], contains('disk-full'));
      expect(logs[1], contains('prefs.reload-failed theme'));
      expect(logs[1], contains('reload down'));
    });

    test('reload 失败时原始 StateError 仍是失败原因', () async {
      final backend = _FakePreferencesBackend()
        ..setStringResult = false
        ..reloadError = StateError('reload unavailable');
      final store = SharedPreferencesKeyValueStore.withBackend(backend);

      await expectLater(
        store.write('theme', 'dark'),
        throwsA(
          isA<StateError>().having(
            (StateError error) => error.message,
            'message',
            contains('rejected write: theme'),
          ),
        ),
      );
      expect(backend.reloadCalls, 1);
    });

    test('日志回调抛错不影响结果，也不跳过 reload', () async {
      final backend = _FakePreferencesBackend()..setStringResult = false;
      final store = SharedPreferencesKeyValueStore.withBackend(
        backend,
        log: (_) => throw StateError('log sink down'),
      );

      await expectLater(store.write('theme', 'dark'), throwsStateError);

      expect(backend.reloadCalls, 1);
    });

    test('一次失败不阻塞串行队列里的后续调用', () async {
      final backend = _FakePreferencesBackend()..setStringResult = false;
      final store = SharedPreferencesKeyValueStore.withBackend(backend);

      final failed = store.write('theme', 'dark');
      final handledFailure = expectLater(failed, throwsStateError);
      final queuedRead = store.read('theme');
      await handledFailure;
      expect(await queuedRead, isNull);

      backend.setStringResult = true;
      await store.write('theme', 'light');
      expect(await store.read('theme'), 'light');
      await store.remove('theme');
      expect(await store.read('theme'), isNull);
    });
  });
}

/// 平台后端替身：只实现适配器依赖的四个操作，便于逐个注入失败。
class _FakePreferencesBackend implements PreferencesBackend {
  _FakePreferencesBackend([Map<String, Object>? values])
      : _values = <String, Object>{...?values};

  final Map<String, Object> _values;

  int reloadCalls = 0;
  bool setStringResult = true;
  Object? setStringError;
  bool removeResult = true;
  Object? removeError;
  Object? reloadError;

  @override
  Object? get(String key) => _values[key];

  @override
  Future<bool> setString(String key, String value) {
    final Object? failure = setStringError;
    if (failure != null) {
      return Future<bool>.error(failure);
    }
    if (setStringResult) {
      _values[key] = value;
    }
    return Future<bool>.value(setStringResult);
  }

  @override
  Future<bool> remove(String key) {
    final Object? failure = removeError;
    if (failure != null) {
      return Future<bool>.error(failure);
    }
    if (removeResult) {
      _values.remove(key);
    }
    return Future<bool>.value(removeResult);
  }

  @override
  Future<void> reload() {
    reloadCalls += 1;
    final Object? failure = reloadError;
    if (failure != null) {
      return Future<void>.error(failure);
    }
    // 真实插件会先用平台值重建缓存；替身的 get 就是平台真实状态，无需重建。
    return Future<void>.value();
  }
}
