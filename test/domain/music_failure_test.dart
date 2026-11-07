import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/music_failure.dart';

void main() {
  test('authExpired 与 301/401 归类为鉴权过期', () {
    expect(MusicFailure.fromBody({'code': 401}).kind, MusicFailureKind.authExpired);
    expect(MusicFailure.fromBody({'code': 200, 'authExpired': true}).kind, MusicFailureKind.authExpired);
    expect(MusicFailure.fromBody({'code': 301}).isAuthExpired, isTrue);
  });

  test('限流保留 retryAfter 并标记可重试', () {
    final failure = MusicFailure.fromBody({
      'code': 429,
      'message': '操作过于频繁',
      'retryAfterMs': 120000,
    });
    expect(failure.kind, MusicFailureKind.rateLimited);
    expect(failure.retryable, isTrue);
    expect(failure.retryAfter, const Duration(milliseconds: 120000));
  });

  test('地区、试听、格式与风控文案分类', () {
    expect(MusicFailure.fromBody({'message': '该歌曲在你所在地区不可用'}).kind,
        MusicFailureKind.regionRestricted);
    expect(MusicFailure.fromBody({'message': '当前仅提供试听片段'}).kind,
        MusicFailureKind.previewUnavailable);
    expect(MusicFailure.fromBody({'message': '返回格式无法解析'}).kind,
        MusicFailureKind.upstreamFormat);
    expect(MusicFailure.fromBody({'message': '触发风控验证'}).kind, MusicFailureKind.riskControl);
  });

  test('未确认写操作优先', () {
    final failure = MusicFailure.fromBody({
      'code': 502,
      'message': '写操作未确认',
      'writeAttempted': true,
      'verification': 'unconfirmed',
    });
    expect(failure.kind, MusicFailureKind.writeUnconfirmed);
    expect(failure.isUnconfirmedWrite, isTrue);
  });

  test('safeFailureDetails 丢弃敏感字段', () {
    final details = MusicFailure.safeFailureDetails({
      'failureStage': 'credential-exchange',
      'cookie': 'MUSIC_U=secret',
      'token': 'secret',
      'retryAfterMs': 500,
      'upstreamCode': 400,
      'retryable': true,
      'writeAttempted': false,
      'lastFailure': {'errorKey': 'upstream.timeout', 'token': 'secret'},
    });
    expect(details.keys, isNot(contains('cookie')));
    expect(details.keys, isNot(contains('token')));
    expect(details['failureStage'], 'credential-exchange');
    expect(details['retryAfterMs'], 500);
    expect(details['writeAttempted'], isFalse);
    expect(details['code'], isNull);
    expect((details['lastFailure']! as Map<String, Object?>)['errorKey'], 'upstream.timeout');
    expect((details['lastFailure']! as Map<String, Object?>)['token'], isNull);
  });

  test('内置工厂给出可展示文案', () {
    expect(MusicFailure.timeout().message, '音乐请求超时，请重试');
    expect(MusicFailure.workerExited().message, '音乐服务已退出，请重试');
    expect(MusicFailure.runtimeUnavailable().isFatal, isTrue);
    expect(MusicFailure.unsupported('当前版本不支持本地音乐').kind, MusicFailureKind.unsupported);
    expect(MusicFailure.network().retryable, isTrue);
  });
}
