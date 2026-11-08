import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/data/credential_store.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';

void main() {
  test('QQ 与网易云登录态判定', () {
    const qq = CredentialRecord(provider: MusicProvider.qq, edition: 'standard', uid: '1',
        cookies: <String, String>{'qqmusic_session': 'secret'});
    expect(qq.hasLogin, isTrue);
    const anonymous = CredentialRecord(provider: MusicProvider.qq, edition: 'standard', uid: '1');
    expect(anonymous.hasLogin, isFalse);
    const netease = CredentialRecord(provider: MusicProvider.netease, edition: 'standard', uid: '1',
        cookies: <String, String>{'MUSIC_U': 'secret'});
    expect(netease.hasLogin, isTrue);
    const kugou = CredentialRecord(provider: MusicProvider.kugou, edition: 'lite', uid: '7',
        kugouCredential: <String, Object?>{'token': 'secret'});
    expect(kugou.hasLogin, isTrue);
    const emptyKugou = CredentialRecord(provider: MusicProvider.kugou, edition: 'lite', uid: '7',
        kugouCredential: <String, Object?>{});
    expect(emptyKugou.hasLogin, isFalse);
  });

  test('redactedSummary 不包含凭据值', () {
    const record = CredentialRecord(
      provider: MusicProvider.netease,
      edition: 'standard',
      uid: '42',
      cookies: <String, String>{'MUSIC_U': 'very-secret-token'},
    );
    final summary = record.redactedSummary().toString();
    expect(summary, contains('netease'));
    expect(summary, isNot(contains('very-secret-token')));
  });

  test('JSON 往返保留结构但不用于明文落盘', () {
    const record = CredentialRecord(
      provider: MusicProvider.kugou,
      edition: 'lite',
      uid: '9',
      cookies: <String, String>{'a': 'b'},
      qqSessions: <Object?>[1, 'x'],
      kugouCredential: <String, Object?>{'token': 't'},
    );
    final restored = CredentialRecord.fromJson(record.toJson());
    expect(restored, isNotNull);
    expect(restored!.provider, MusicProvider.kugou);
    expect(restored.edition, 'lite');
    expect(restored.cookies, const <String, String>{'a': 'b'});
    expect(restored.kugouCredential, const <String, Object?>{'token': 't'});
  });

  test('安全存储不可用时明确拒绝写入', () async {
    const store = UnsupportedCredentialStore();
    expect(await store.read(MusicProvider.netease), isNull);
    await expectLater(
      store.write(const CredentialRecord(provider: MusicProvider.netease, edition: 'standard', uid: '1')),
      throwsA(isA<MusicFailure>().having((failure) => failure.kind, 'kind', MusicFailureKind.unsupported)),
    );
  });
}
