import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/gateways/account_store.dart';
import 'package:rhine_music_database/data/key_value_store.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';

void main() {
  group('KeyValueAccountStore', () {
    late InMemoryKeyValueStore values;
    late KeyValueAccountStore store;

    setUp(() {
      values = InMemoryKeyValueStore();
      store = KeyValueAccountStore(values);
    });

    const netease = AccountScope(MusicProvider.netease);
    const qq = AccountScope(MusicProvider.qq);

    test('写入后按作用域读回完整账号', () async {
      const account = Account(
        provider: MusicProvider.netease,
        uid: '42',
        nickname: '测试用户',
        authenticated: true,
        vipLevel: 'vip',
        capabilities: <String, Object?>{'mutations': <String, Object?>{'likeSong': true}},
      );

      await store.write(netease, account);

      expect(await store.read(netease), account);
      expect(values.values[KeyValueAccountStore.keyFor(netease)], isNotNull);
    });

    test('酷狗标准版与概念版使用不同槽位', () async {
      const standard = AccountScope(MusicProvider.kugou);
      const concept = AccountScope(MusicProvider.kugou, edition: KugouEdition.concept);
      const standardAccount = Account(
        provider: MusicProvider.kugou,
        uid: 'standard-user',
        authenticated: true,
      );
      const conceptAccount = Account(
        provider: MusicProvider.kugou,
        uid: 'concept-user',
        authenticated: true,
      );

      await store.write(standard, standardAccount);
      await store.write(concept, conceptAccount);

      expect(KeyValueAccountStore.keyFor(standard), isNot(KeyValueAccountStore.keyFor(concept)));
      expect((await store.read(standard))?.uid, 'standard-user');
      expect((await store.read(concept))?.uid, 'concept-user');
    });

    test('损坏 JSON 返回 null 而不是伪造账号', () async {
      await values.write(KeyValueAccountStore.keyFor(netease), '{not-json');

      expect(await store.read(netease), isNull);
    });

    test('非对象 JSON 返回 null', () async {
      await values.write(KeyValueAccountStore.keyFor(netease), jsonEncode(<Object?>[1, 2]));

      expect(await store.read(netease), isNull);
    });

    test('平台不匹配的缓存被拒绝', () async {
      const account = Account(provider: MusicProvider.qq, uid: '1', authenticated: true);
      await values.write(
        KeyValueAccountStore.keyFor(netease),
        jsonEncode(account.toJson()),
      );

      expect(await store.read(netease), isNull);
    });

    test('写入平台不匹配的账号直接拒绝', () async {
      const account = Account(provider: MusicProvider.qq, uid: '1', authenticated: true);

      await expectLater(store.write(netease, account), throwsA(isA<MusicFailure>()));
      expect(values.values, isEmpty);
    });

    test('未登录缓存视为无效', () async {
      await values.write(KeyValueAccountStore.keyFor(netease), '{}');

      expect(await store.read(netease), isNull);
    });

    test('拒绝缓存未登录账号', () async {
      const guest = Account(provider: MusicProvider.netease, nickname: '未登录');

      await expectLater(store.write(netease, guest), throwsA(isA<MusicFailure>()));
      expect(values.values, isEmpty);
    });

    test('clear 只删除当前作用域', () async {
      const neteaseAccount = Account(
        provider: MusicProvider.netease,
        uid: '1',
        authenticated: true,
      );
      const qqAccount = Account(provider: MusicProvider.qq, uid: '2', authenticated: true);
      await store.write(netease, neteaseAccount);
      await store.write(qq, qqAccount);

      await store.clear(netease);

      expect(await store.read(netease), isNull);
      expect(await store.read(qq), qqAccount);
    });
  });

  group('KeyValueSessionPreferences', () {
    test('作用域往返，包含酷狗概念版', () async {
      final values = InMemoryKeyValueStore();
      final preferences = KeyValueSessionPreferences(values);

      expect(await preferences.readScope(), isNull);

      const concept = AccountScope(MusicProvider.kugou, edition: KugouEdition.concept);
      await preferences.writeScope(concept);

      expect(values.values[KeyValueSessionPreferences.storageKey], concept.key);
      expect(await preferences.readScope(), concept);
    });

    test('空值视为未选择', () async {
      final values = InMemoryKeyValueStore();
      final preferences = KeyValueSessionPreferences(values);
      await values.write(KeyValueSessionPreferences.storageKey, '   ');

      expect(await preferences.readScope(), isNull);
    });

    test('未知作用域不静默回退到网易云', () async {
      final values = InMemoryKeyValueStore();
      final preferences = KeyValueSessionPreferences(values);
      await values.write(KeyValueSessionPreferences.storageKey, 'unknown-scope');

      expect(await preferences.readScope(), isNull);
    });
  });
}
