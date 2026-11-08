import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/platform/storage/secure_credential_store.dart';
import 'package:rhine_music_database/platform/storage/secure_vault.dart';

class _FakeVault implements SecureVault {
  final Map<String, String> values = <String, String>{};
  int deleteAllCalls = 0;
  int deleteCalls = 0;
  int writeCalls = 0;
  Object? readError;
  Object? writeError;
  Object? deleteError;

  @override
  Future<String?> read(String key) async {
    final error = readError;
    if (error != null) {
      throw error;
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    final error = writeError;
    if (error != null) {
      throw error;
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deleteCalls++;
    final error = deleteError;
    if (error != null) {
      throw error;
    }
    values.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    deleteAllCalls++;
    values.clear();
  }
}

CredentialRecord _record({
  MusicProvider provider = MusicProvider.netease,
  String edition = 'standard',
  String uid = 'uid-1',
  Map<String, String> cookies = const <String, String>{'MUSIC_U': 'token-1'},
}) =>
    CredentialRecord(
      provider: provider,
      edition: edition,
      uid: uid,
      cookies: cookies,
      updatedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
    );

void main() {
  test('写入后按 provider/edition 读取且不泄露 cookie', () async {
    final vault = _FakeVault();
    final log = <String>[];
    final store = FlutterSecureCredentialStore(vault: vault, log: log.add);

    await store.write(_record());

    expect(vault.values.keys, contains('credential.v1.netease.standard'));
    final loaded = await store.read(MusicProvider.netease);
    expect(loaded, isNotNull);
    expect(loaded!.uid, 'uid-1');
    expect(loaded.cookies['MUSIC_U'], 'token-1');
    expect(loaded.updatedAt, DateTime.utc(2026, 1, 2, 3, 4, 5));
    expect(log, contains('credentials.write netease/standard'));
    expect(log.join('\n'), isNot(contains('token-1')));
  });

  test('provider 与酷狗 edition 相互隔离', () async {
    final vault = _FakeVault();
    final store = FlutterSecureCredentialStore(vault: vault);

    await store.write(_record(uid: 'netease-1'));
    await store.write(_record(provider: MusicProvider.qq, uid: 'qq-1'));
    await store.write(
      _record(provider: MusicProvider.kugou, edition: 'lite', uid: 'kugou-lite'),
    );

    expect((await store.read(MusicProvider.netease))!.uid, 'netease-1');
    expect((await store.read(MusicProvider.qq))!.uid, 'qq-1');
    expect(
      (await store.read(MusicProvider.kugou, edition: 'lite'))!.uid,
      'kugou-lite',
    );
    expect(await store.read(MusicProvider.kugou), isNull);
    expect(vault.values.keys, contains('credential.v1.kugou.lite'));
  });

  test('另一 provider 的 JSON 不会跨账号还原', () async {
    final vault = _FakeVault();
    final log = <String>[];
    final store = FlutterSecureCredentialStore(vault: vault, log: log.add);
    await store.write(_record());

    final neteaseKey = FlutterSecureCredentialStore.storageKeyFor(
      MusicProvider.netease,
      'standard',
    );
    final qqKey = FlutterSecureCredentialStore.storageKeyFor(
      MusicProvider.qq,
      'standard',
    );
    vault.values[qqKey] = vault.values[neteaseKey]!;

    expect(await store.read(MusicProvider.qq), isNull);
    expect(log, contains('credentials.scope-mismatch qq/standard'));
  });

  test('损坏 JSON 与非对象 JSON 安全返回 null', () async {
    final vault = _FakeVault();
    final log = <String>[];
    final store = FlutterSecureCredentialStore(vault: vault, log: log.add);
    final key = FlutterSecureCredentialStore.storageKeyFor(
      MusicProvider.netease,
      'standard',
    );

    vault.values[key] = '{not-json';
    expect(await store.read(MusicProvider.netease), isNull);

    vault.values[key] = '[]';
    expect(await store.read(MusicProvider.netease), isNull);

    vault.values[key] = '"text"';
    expect(await store.read(MusicProvider.netease), isNull);

    expect(
      log.where((line) => line.startsWith('credentials.malformed')).length,
      3,
    );
  });

  test('缺少 edition 字段的记录不会按默认版本还原', () async {
    final vault = _FakeVault();
    final store = FlutterSecureCredentialStore(vault: vault);
    final key = FlutterSecureCredentialStore.storageKeyFor(
      MusicProvider.netease,
      'standard',
    );
    vault.values[key] =
        '{"provider":"netease","uid":"uid-1","cookies":{}}';

    expect(await store.read(MusicProvider.netease), isNull);
  });

  test('未知 provider 的 JSON 不会还原', () async {
    final vault = _FakeVault();
    final store = FlutterSecureCredentialStore(vault: vault);
    final key = FlutterSecureCredentialStore.storageKeyFor(
      MusicProvider.qq,
      'standard',
    );
    vault.values[key] =
        '{"provider":"tidal","edition":"standard","uid":"uid-1"}';

    expect(await store.read(MusicProvider.qq), isNull);
  });

  test('解密失败按未登录处理且不抛出', () async {
    final vault = _FakeVault();
    final log = <String>[];
    final store = FlutterSecureCredentialStore(vault: vault, log: log.add);
    vault.readError = PlatformException(code: 'bad_decrypt', message: 'boom');

    expect(await store.read(MusicProvider.netease), isNull);
    expect(log, contains('credentials.unreadable netease/standard bad_decrypt'));
    expect(log.join('\n'), isNot(contains('boom')));
  });

  test('写入、删除、清空的平台异常映射为 unsupported', () async {
    final vault = _FakeVault();
    final store = FlutterSecureCredentialStore(vault: vault);
    final failure = isA<MusicFailure>().having(
      (value) => value.kind,
      'kind',
      MusicFailureKind.unsupported,
    );

    vault.writeError = PlatformException(code: 'write_failed');
    await expectLater(store.write(_record()), throwsA(failure));

    vault.writeError = null;
    vault.deleteError = PlatformException(code: 'delete_failed');
    await expectLater(
      store.delete(MusicProvider.netease),
      throwsA(failure),
    );

    vault.deleteError = null;
    final clearStore = FlutterSecureCredentialStore(vault: _ThrowingDeleteAllVault());
    await expectLater(clearStore.clear(), throwsA(failure));
  });

  test('删除只影响目标作用域，清空移除整个 vault', () async {
    final vault = _FakeVault();
    final store = FlutterSecureCredentialStore(vault: vault);
    await store.write(_record(uid: 'netease-1'));
    await store.write(_record(provider: MusicProvider.qq, uid: 'qq-1'));

    await store.delete(MusicProvider.netease);
    expect(await store.read(MusicProvider.netease), isNull);
    expect((await store.read(MusicProvider.qq))!.uid, 'qq-1');

    await store.clear();
    expect(await store.read(MusicProvider.qq), isNull);
    expect(vault.values, isEmpty);
    expect(vault.deleteAllCalls, 1);
  });

  test('非法 edition 不触碰 vault', () async {
    final vault = _FakeVault();
    final store = FlutterSecureCredentialStore(vault: vault);

    expect(await store.read(MusicProvider.qq, edition: '../escape'), isNull);
    await expectLater(
      store.write(_record(edition: '..')),
      throwsArgumentError,
    );
    await expectLater(
      store.delete(MusicProvider.qq, edition: '../escape'),
      throwsArgumentError,
    );
    expect(vault.values, isEmpty);
    expect(vault.deleteCalls, 0);
  });

  test('日志 sink 抛错不影响凭据读写删清', () async {
    final vault = _FakeVault();
    final store = FlutterSecureCredentialStore(
      vault: vault,
      log: (message) => throw StateError('sink failed'),
    );

    await store.write(_record());
    expect((await store.read(MusicProvider.netease))!.uid, 'uid-1');
    await store.delete(MusicProvider.netease);
    expect(await store.read(MusicProvider.netease), isNull);

    await store.write(_record(provider: MusicProvider.qq));
    await store.clear();
    expect(vault.values, isEmpty);
    expect(vault.deleteAllCalls, 1);
  });

  test('storageKeyFor 稳定且包含 provider/edition', () {
    expect(
      FlutterSecureCredentialStore.storageKeyFor(MusicProvider.kugou, 'lite'),
      'credential.v1.kugou.lite',
    );
  });

  test('不可序列化的记录不写入并映射为 unsupported', () async {
    final vault = _FakeVault();
    final messages = <String>[];
    final store = FlutterSecureCredentialStore(vault: vault, log: messages.add);
    final bad = CredentialRecord(
      provider: MusicProvider.qq,
      edition: 'standard',
      uid: 'uid-1',
      qqSessions: <Object?>[Object()],
    );

    await expectLater(
      store.write(bad),
      throwsA(
        isA<MusicFailure>()
            .having(
              (value) => value.kind,
              'kind',
              MusicFailureKind.unsupported,
            )
            .having(
              (value) => value.message,
              'message',
              '凭据数据无法序列化，未保存登录凭据',
            ),
      ),
    );
    expect(vault.values, isEmpty);
    expect(vault.writeCalls, 0);
    expect(messages, contains('credentials.encode-failed qq/standard'));
    expect(messages.join('\n'), isNot(contains('uid-1')));
  });

  test('vault 命名空间稳定', () {
    expect(FlutterSecureVault.vaultNamespace, 'rhine_credentials_v1');
  });

  test('默认构造器提供 FlutterSecureVault', () {
    expect(FlutterSecureVault(), isA<SecureVault>());
    final store = FlutterSecureCredentialStore();
    expect(store, isA<CredentialStore>());
  });
}

class _ThrowingDeleteAllVault implements SecureVault {
  @override
  Future<void> delete(String key) async {}

  @override
  Future<void> deleteAll() async {
    throw PlatformException(code: 'clear_failed');
  }

  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}
}
