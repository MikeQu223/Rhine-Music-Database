import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/accounts/domain/login_method.dart';
import 'package:rhine_music_database/features/accounts/domain/login_state.dart';

void main() {
  group('AccountScope', () {
    test('酷狗标准版与概念版使用独立存储键', () {
      const standard = AccountScope(MusicProvider.kugou);
      final concept = AccountScope.kugou(KugouEdition.concept);
      expect(standard.accountStorageKey, 'kugou-standard');
      expect(concept.accountStorageKey, 'kugou-lite');
      expect(standard.key, 'kugou:standard');
      expect(concept.key, 'kugou:lite');
      expect(standard, isNot(concept));
    });

    test('非酷狗平台忽略 edition，且 copyWith 归一化', () {
      const plain = AccountScope(MusicProvider.netease);
      final polluted = plain.copyWith(edition: KugouEdition.concept);
      expect(polluted.edition, KugouEdition.standard);
      expect(polluted, plain);
      expect(polluted.key, 'netease');
    });

    test('parse 接受持久化别名并回退网易云', () {
      expect(AccountScope.parse('kugou:lite'), AccountScope.kugou(KugouEdition.concept));
      expect(AccountScope.parse('kugou'), AccountScope.kugou(KugouEdition.standard));
      expect(AccountScope.parse('qq').provider, MusicProvider.qq);
      expect(AccountScope.parse('unknown').provider, MusicProvider.netease);
      expect(AccountScope.parse(null).provider, MusicProvider.netease);
    });

    test('parse 同时接受账号存储键与 provider 形式', () {
      expect(
        AccountScope.parse('kugou-standard'),
        AccountScope.kugou(KugouEdition.standard),
      );
      expect(
        AccountScope.parse('kugou-lite'),
        AccountScope.kugou(KugouEdition.concept),
      );
      expect(AccountScope.parse(MusicProvider.qq), const AccountScope(MusicProvider.qq));
      expect(
        AccountScope.parse(MusicProvider.kugou),
        AccountScope.kugou(KugouEdition.standard),
      );
      expect(
        AccountScope.parse(' Kugou:Concept '),
        AccountScope.kugou(KugouEdition.concept),
      );
      // 存储键往返必须落回同一个作用域，避免缓存与页面身份错位。
      for (final scope in <AccountScope>[
        AccountScope.kugou(KugouEdition.standard),
        AccountScope.kugou(KugouEdition.concept),
      ]) {
        expect(AccountScope.parse(scope.accountStorageKey), scope);
        expect(AccountScope.parse(scope.key), scope);
      }
    });
  });

  group('LoginMethod', () {
    test('六种方式覆盖三个在线平台', () {
      expect(LoginMethod.values, hasLength(6));
      expect(
        LoginMethod.forProvider(MusicProvider.netease),
        <LoginMethod>[LoginMethod.neteaseQr, LoginMethod.neteaseSms],
      );
      expect(
        LoginMethod.forProvider(MusicProvider.qq),
        <LoginMethod>[LoginMethod.qqQr, LoginMethod.qqWechat],
      );
      expect(
        LoginMethod.forProvider(MusicProvider.kugou),
        <LoginMethod>[LoginMethod.kugouStandardQr, LoginMethod.kugouConceptQr],
      );
      expect(LoginMethod.forProvider(MusicProvider.siren), isEmpty);
      expect(LoginMethod.forProvider(MusicProvider.local), isEmpty);
    });

    test('QQ 渠道与酷狗 edition 映射正确', () {
      expect(LoginMethod.qqQr.qqChannel, 'qq');
      expect(LoginMethod.qqWechat.qqChannel, 'wechat');
      expect(LoginMethod.neteaseQr.qqChannel, isEmpty);
      expect(LoginMethod.kugouConceptQr.scope.edition, KugouEdition.concept);
      expect(LoginMethod.kugouStandardQr.scope.edition, KugouEdition.standard);
    });
  });

  group('LoginState', () {
    test('二维码可见性与重新生成条件', () {
      const waiting = LoginState(
        method: LoginMethod.neteaseQr,
        phase: LoginPhase.waiting,
        qrImage: 'data:image/png;base64,a',
      );
      expect(waiting.isQrVisible, isTrue);
      expect(waiting.canRegenerate, isFalse);
      expect(waiting.isBusy, isTrue);
      const failed = LoginState(method: LoginMethod.neteaseQr, phase: LoginPhase.failed);
      expect(failed.canRegenerate, isTrue);
      expect(failed.isQrVisible, isFalse);
    });

    test('错误文案优先于状态文案，冷却标签只在实际等待时出现', () {
      const state = LoginState(
        status: '普通状态',
        error: '错误状态',
        cooldown: Duration(seconds: 7),
        smsCooldown: Duration(seconds: 9),
      );
      expect(state.effectiveStatus, '错误状态');
      expect(state.cooldownLabel, '请等待 7 秒');
      expect(state.smsCooldownLabel, '9 秒后可重发');
      expect(const LoginState().cooldownLabel, isEmpty);
    });
  });
}
