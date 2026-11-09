import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/models/account.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';
import 'package:rhine_music_database/features/accounts/application/session_controller.dart';
import 'package:rhine_music_database/features/accounts/domain/account_scope.dart';
import 'package:rhine_music_database/features/accounts/domain/account_store.dart';
import 'package:rhine_music_database/features/accounts/domain/login_failure_messages.dart';
import 'package:rhine_music_database/features/accounts/domain/login_method.dart';
import 'package:rhine_music_database/features/accounts/domain/login_state.dart';
import 'package:rhine_music_database/features/accounts/domain/session_preferences.dart';

import 'support/fakes.dart';

void main() {
  late FakeLoginClock clock;
  late FakeLoginGateway gateway;
  late MemoryAccountStore store;
  late MemorySessionPreferences preferences;
  late SessionController session;
  final scopeChanges = <String>[];
  final accountChanges = <String>[];
  final logouts = <String>[];

  setUp(() {
    clock = FakeLoginClock();
    gateway = FakeLoginGateway();
    store = newStore();
    preferences = newPreferences();
    scopeChanges.clear();
    accountChanges.clear();
    logouts.clear();
    session = SessionController(
      gateway: gateway,
      store: store,
      preferences: preferences,
      clock: clock,
      onScopeChanged: (previous, next) {
        scopeChanges.add('${previous.key}->${next.key}');
      },
      onAccountChanged: (scope) => accountChanges.add(scope.key),
      onLogout: (scope) => logouts.add(scope.key),
    );
  });

  tearDown(() => session.dispose());

  test('初始化默认网易云并从缓存恢复账号', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1', nickname: '网易用户'),
    );
    gateway.accounts['netease'] =
        signedIn(MusicProvider.netease, uid: 'n-1', nickname: '网易用户');
    await session.initialize();
    expect(session.provider, MusicProvider.netease);
    expect(session.account.uid, 'n-1');
    expect(session.accountLabel, '网易用户');
    expect(session.isSignedIn, isTrue);
    expect(session.isRestoring, isFalse);
    expect(session.status, contains('已登录'));
  });

  test('平台切换隔离账号，旧平台缓存不被覆盖', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1', nickname: '网易用户'),
    );
    await store.write(
      AccountScope.forProvider(MusicProvider.qq),
      signedIn(MusicProvider.qq, uid: 'q-1', nickname: 'QQ 用户'),
    );
    gateway.accounts['netease'] =
        signedIn(MusicProvider.netease, uid: 'n-1');
    gateway.accounts['qq'] = signedIn(MusicProvider.qq, uid: 'q-1');

    await session.initialize();
    expect(scopeChanges, isEmpty);

    await session.switchTo(AccountScope.forProvider(MusicProvider.qq));
    expect(session.provider, MusicProvider.qq);
    expect(session.account.uid, 'q-1');
    expect(scopeChanges, <String>['netease->qq']);

    await session.switchTo(AccountScope.forProvider(MusicProvider.netease));
    expect(session.account.uid, 'n-1');
    expect(scopeChanges, <String>['netease->qq', 'qq->netease']);
    expect(await store.read(AccountScope.forProvider(MusicProvider.qq)), isNotNull);
  });

  test('酷狗标准版与概念版凭据、账号完全独立', () async {
    await store.write(
      AccountScope.kugou(KugouEdition.standard),
      signedIn(MusicProvider.kugou, uid: 'k-standard', nickname: '标准'),
    );
    await store.write(
      AccountScope.kugou(KugouEdition.concept),
      signedIn(MusicProvider.kugou, uid: 'k-concept', nickname: '概念'),
    );
    gateway.accounts['kugou:standard'] =
        signedIn(MusicProvider.kugou, uid: 'k-standard');
    gateway.accounts['kugou:lite'] =
        signedIn(MusicProvider.kugou, uid: 'k-concept');

    await session.initialize();
    await session.switchTo(AccountScope.kugou(KugouEdition.standard));
    expect(session.account.uid, 'k-standard');
    expect(session.edition, KugouEdition.standard);

    await session.switchTo(AccountScope.kugou(KugouEdition.concept));
    expect(session.account.uid, 'k-concept');
    expect(session.edition, KugouEdition.concept);
    expect(session.platformLabel, contains('概念版'));
    expect(
      (await store.read(AccountScope.kugou(KugouEdition.standard)))?.uid,
      'k-standard',
    );
  });

  test('切换后先显示缓存身份，再后台刷新为最新账号', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.qq),
      signedIn(MusicProvider.qq, uid: 'cached', nickname: '缓存昵称'),
    );
    await session.initialize();
    gateway.fetchGate = Completer<Account>();

    final switching = session.switchTo(AccountScope.forProvider(MusicProvider.qq));
    await clock.flushMicrotasks();
    expect(session.account.uid, 'cached');
    expect(session.accountLabel, '缓存昵称');
    expect(session.isRestoring, isTrue);
    expect(session.status, contains('恢复'));

    gateway.fetchGate!.complete(
      signedIn(MusicProvider.qq, uid: 'fresh', nickname: '最新昵称'),
    );
    await switching;
    expect(session.account.uid, 'fresh');
    expect(session.accountLabel, '最新昵称');
    expect(session.isRestoring, isFalse);
    expect(accountChanges, contains('qq'));
  });

  test('恢复时 401 只标记登录失效并清账号，不清其他平台缓存', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1'),
    );
    await store.write(
      AccountScope.forProvider(MusicProvider.qq),
      signedIn(MusicProvider.qq, uid: 'q-1'),
    );
    gateway.fetchError = failure(
      MusicFailureKind.authExpired,
      message: '登录已失效，请重新登录',
    );
    await session.initialize();
    await session.switchTo(AccountScope.forProvider(MusicProvider.netease));
    expect(session.isLoginExpired, isTrue);
    expect(session.isSignedIn, isFalse);
    expect(session.account.displayName, '登录已失效');
    expect(session.status, contains('登录已失效'));
    expect(await store.read(AccountScope.forProvider(MusicProvider.netease)), isNull);
    expect(await store.read(AccountScope.forProvider(MusicProvider.qq)), isNotNull);
  });

  test('退出登录清账号缓存并触发最近播放清理回调', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1'),
    );
    gateway.accounts['netease'] =
        signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    expect(session.isSignedIn, isTrue);

    await session.logout();
    expect(session.isSignedIn, isFalse);
    expect(session.status, '已退出登录');
    expect(logouts, <String>['netease']);
    expect(gateway.logoutScopes.single.key, 'netease');
    expect(await store.read(AccountScope.forProvider(MusicProvider.netease)), isNull);
  });

  test('塞壬无需登录，不发账号请求', () async {
    preferences = newPreferences(AccountScope.forProvider(MusicProvider.siren));
    session.dispose();
    session = SessionController(
      gateway: gateway,
      store: store,
      preferences: preferences,
      clock: clock,
    );
    await session.initialize();
    expect(session.provider, MusicProvider.siren);
    expect(session.isSignedIn, isFalse);
    expect(session.status, contains('无需登录'));
    expect(gateway.fetchedScopes, isEmpty);
    expect(session.loginState.phase, LoginPhase.idle);
  });

  test('本地平台被隐藏且不能切换', () async {
    await session.initialize();
    final result = await session.switchTo(
      AccountScope.forProvider(MusicProvider.local),
    );
    expect(result, isFalse);
    expect(session.provider, MusicProvider.netease);
  });

  test('登录方法必须匹配当前平台与版本', () async {
    await session.initialize();
    await session.beginLogin(LoginMethod.qqQr);
    expect(gateway.createdMethods, isEmpty);
    expect(session.loginState.phase, LoginPhase.idle);

    await session.switchTo(AccountScope.kugou(KugouEdition.concept));
    await session.beginLogin(LoginMethod.kugouStandardQr);
    expect(gateway.createdMethods, isEmpty);
    await session.beginLogin(LoginMethod.kugouConceptQr);
    expect(gateway.createdMethods, <LoginMethod>[LoginMethod.kugouConceptQr]);
  });

  test('markLoginExpired 只失效账号并保留其他平台', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1'),
    );
    await store.write(
      AccountScope.forProvider(MusicProvider.qq),
      signedIn(MusicProvider.qq, uid: 'q-1'),
    );
    gateway.accounts['netease'] =
        signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    await session.markLoginExpired();
    expect(session.isLoginExpired, isTrue);
    expect(session.isSignedIn, isFalse);
    expect(await store.read(AccountScope.forProvider(MusicProvider.qq)), isNotNull);
  });

  test('未登录时刷新账号不发请求', () async {
    await session.initialize();
    expect(session.isSignedIn, isFalse);

    await session.refreshAccount();

    expect(gateway.fetchedScopes, isEmpty);
    expect(session.isRestoring, isFalse);
    expect(session.status, '未登录');
  });

  test('刷新遇到未知异常时展示通用文案并结束刷新态', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1'),
    );
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    gateway.fetchError = StateError('boom: token=secret');

    await session.refreshAccount();

    expect(session.account.uid, 'n-1');
    expect(session.error, LoginFailureMessages.generic);
    expect(session.error, isNot(contains('boom')));
    expect(session.error, isNot(contains('secret')));
    expect(session.status, '网络异常，保留本机账号信息');
    expect(session.isRestoring, isFalse);
  });

  test('并发刷新只发起一次请求', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1'),
    );
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    expect(gateway.fetchedScopes, hasLength(1));

    final gate = Completer<Account>();
    gateway.fetchGate = gate;
    final first = session.refreshAccount();
    await clock.flushMicrotasks();
    expect(session.isRestoring, isTrue);

    final second = session.refreshAccount();
    await clock.flushMicrotasks();
    // 初始化 1 次 + 首次刷新 1 次，第二次刷新被 _restoring 拦下。
    expect(gateway.fetchedScopes, hasLength(2));

    gate.complete(
      signedIn(MusicProvider.netease, uid: 'n-1', nickname: '刷新后'),
    );
    await first;
    await second;

    expect(session.isRestoring, isFalse);
    expect(session.accountLabel, '刷新后');
  });

  test('刷新途中退出登录不残留刷新态', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1'),
    );
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();

    final gate = Completer<Account>();
    gateway.fetchGate = gate;
    final refreshing = session.refreshAccount();
    await clock.flushMicrotasks();
    expect(session.isRestoring, isTrue);

    await session.logout();
    gate.complete(signedIn(MusicProvider.netease, uid: 'n-1'));
    await refreshing;

    expect(session.isRestoring, isFalse);
    expect(session.status, '已退出登录');
    expect(session.isSignedIn, isFalse);
    expect(await store.read(AccountScope.forProvider(MusicProvider.netease)), isNull);
  });

  test('迟到的账号写入排在退出清理之前', () async {
    final gated = GatedAccountStore();
    final gatedSession = SessionController(
      gateway: gateway,
      store: gated,
      preferences: newPreferences(),
      clock: clock,
    );
    addTearDown(gatedSession.dispose);
    final scope = AccountScope.forProvider(MusicProvider.netease);
    await gated.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await gatedSession.initialize();
    expect(gatedSession.isSignedIn, isTrue);

    gated.blockWrites = true;
    final refreshing = gatedSession.refreshAccount();
    await clock.flushMicrotasks();
    expect(gated.writeGates, hasLength(1));

    final loggingOut = gatedSession.logout();
    await clock.flushMicrotasks();
    // 清理必须排在在途写入之后，否则迟到的写入会把账号写回缓存。
    gated.writeGates.single.complete();
    await refreshing;
    await loggingOut;

    expect(gatedSession.isSignedIn, isFalse);
    expect(gatedSession.status, '已退出登录');
    expect(await gated.read(scope), isNull);
  });

  test('恢复时上游返回游客账号按登录失效处理', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1'),
    );
    gateway.fetchedAccount = Account.guest(MusicProvider.netease);

    await session.initialize();

    expect(session.isLoginExpired, isTrue);
    expect(session.isSignedIn, isFalse);
    expect(
      await store.read(AccountScope.forProvider(MusicProvider.netease)),
      isNull,
    );
  });

  test('markLoginExpired 使在途恢复结果失效', () async {
    await store.write(
      AccountScope.forProvider(MusicProvider.netease),
      signedIn(MusicProvider.netease, uid: 'n-1'),
    );
    await session.initialize();
    expect(session.isSignedIn, isTrue);

    gateway.fetchGate = Completer<Account>();
    final refreshing = session.refreshAccount();
    await clock.flushMicrotasks();
    expect(session.isRestoring, isTrue);

    await session.markLoginExpired();
    expect(session.isLoginExpired, isTrue);

    gateway.fetchGate!.complete(signedIn(MusicProvider.netease, uid: 'stale'));
    await refreshing;
    await clock.flushMicrotasks();

    expect(session.isLoginExpired, isTrue);
    expect(session.account.displayName, '登录已失效');
  });

  test('并发切换平台时最后一次偏好写入胜出', () async {
    final gated = GatedSessionPreferences();
    session.dispose();
    session = SessionController(
      gateway: gateway,
      store: store,
      preferences: gated,
      clock: clock,
    );
    await session.initialize();

    gated.blockWrites = true;
    final first = session.switchTo(AccountScope.forProvider(MusicProvider.qq));
    await clock.flushMicrotasks();
    final second = session.switchTo(AccountScope.kugou(KugouEdition.concept));
    await clock.flushMicrotasks();

    expect(gated.writes, <AccountScope>[
      AccountScope.forProvider(MusicProvider.qq),
    ]);
    expect(gated.gates, hasLength(1));
    gated.gates.first.complete();
    await clock.flushMicrotasks();
    expect(gated.writes, hasLength(2));
    expect(gated.gates, hasLength(2));
    gated.gates.last.complete();
    await first;
    await second;

    expect(gated.writes.last, AccountScope.kugou(KugouEdition.concept));
    expect(await gated.readScope(), AccountScope.kugou(KugouEdition.concept));
    expect(session.scope, AccountScope.kugou(KugouEdition.concept));
  });

  test('反序恢复的并发切换仍以最后一次点击为准', () async {
    await session.initialize();
    await session.beginLogin(LoginMethod.neteaseQr);
    expect(session.login.state.qrKey, 'qr-key');

    gateway.blockCancels = true;
    final first = session.switchTo(AccountScope.forProvider(MusicProvider.qq));
    await clock.flushMicrotasks();
    final second = session.switchTo(AccountScope.kugou(KugouEdition.concept));
    await clock.flushMicrotasks();
    expect(gateway.cancelGates, hasLength(2));

    // 后发起的切换先恢复，再放行先发起的那次：旧实现会让 QQ 最终胜出。
    gateway.cancelGates[1].complete();
    await clock.flushMicrotasks();
    gateway.cancelGates[0].complete();
    await first;
    await second;

    expect(session.scope, AccountScope.kugou(KugouEdition.concept));
    expect(await preferences.readScope(), AccountScope.kugou(KugouEdition.concept));
  });

  test('退出时缓存清理失败仍完成本地登出并通知调用方', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    session.dispose();
    session = SessionController(
      gateway: gateway,
      store: ThrowingAccountStore(backing: store),
      preferences: preferences,
      clock: clock,
      onLogout: (scope) => logouts.add(scope.key),
    );
    await session.initialize();
    expect(session.isSignedIn, isTrue);

    await session.logout();

    expect(session.isSignedIn, isFalse);
    expect(session.status, '已退出登录');
    expect(session.error, contains('本机账号缓存未清理'));
    expect(logouts, <String>['netease']);
    expect(gateway.logoutScopes, <AccountScope>[scope]);
  });

  test('权威凭据删除失败时保留账号并允许重试', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(
      scope,
      signedIn(MusicProvider.netease, uid: 'n-1', nickname: '网易用户'),
    );
    gateway.accounts['netease'] =
        signedIn(MusicProvider.netease, uid: 'n-1', nickname: '网易用户');
    await session.initialize();
    gateway.logoutError = failure(
      MusicFailureKind.network,
      message: 'keystore delete failed',
    );

    await session.logout();

    expect(session.isSignedIn, isTrue);
    expect(session.account.uid, 'n-1');
    expect(session.status, contains('退出登录失败'));
    expect(session.status, contains('请重试'));
    expect(session.error, contains('keystore delete failed'));
    expect(logouts, isEmpty);
    expect(await store.read(scope), isNotNull);
    expect(gateway.logoutScopes, <AccountScope>[scope]);

    gateway.logoutError = null;
    await session.logout();

    expect(session.isSignedIn, isFalse);
    expect(session.status, '已退出登录');
    expect(session.error, isNull);
    expect(logouts, <String>['netease']);
    expect(gateway.logoutScopes, <AccountScope>[scope, scope]);
    expect(await store.read(scope), isNull);
  });

  test('并发重复退出登录只删除一次凭据并只通知一次', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    final gate = Completer<void>();
    gateway.logoutGate = gate;

    final first = session.logout();
    final second = session.logout();
    await clock.flushMicrotasks();
    expect(identical(first, second), isTrue);
    expect(gateway.logoutScopes, hasLength(1));

    gate.complete();
    await first;
    await second;

    expect(session.isSignedIn, isFalse);
    expect(session.status, '已退出登录');
    expect(logouts, <String>['netease']);
    expect(gateway.logoutScopes, hasLength(1));
    expect(await store.read(scope), isNull);
  });

  test('退出进行中不启动账号刷新', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    gateway.fetchedScopes.clear();
    final gate = Completer<void>();
    gateway.logoutGate = gate;

    final loggingOut = session.logout();
    await clock.flushMicrotasks();
    await session.refreshAccount();

    expect(gateway.fetchedScopes, isEmpty);
    gate.complete();
    await loggingOut;

    expect(session.isSignedIn, isFalse);
    expect(session.status, '已退出登录');
  });

  test('退出进行中拒绝开始新的登录', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    final gate = Completer<void>();
    gateway.logoutGate = gate;

    final loggingOut = session.logout();
    await clock.flushMicrotasks();
    final started = await session.beginLogin(LoginMethod.neteaseQr);

    expect(started, isFalse);
    expect(gateway.createdMethods, isEmpty);
    gate.complete();
    await loggingOut;
  });

  test('切源后迟到的退出完成不改写新作用域', () async {
    const netease = AccountScope(MusicProvider.netease);
    await store.write(netease, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await store.write(
      AccountScope.forProvider(MusicProvider.qq),
      signedIn(MusicProvider.qq, uid: 'q-1'),
    );
    gateway.accounts['qq'] = signedIn(MusicProvider.qq, uid: 'q-1');
    await session.initialize();
    final gate = Completer<void>();
    gateway.logoutGate = gate;

    final loggingOut = session.logout();
    await clock.flushMicrotasks();
    expect(gateway.logoutScopes, <AccountScope>[netease]);

    await session.switchTo(AccountScope.forProvider(MusicProvider.qq));
    expect(session.provider, MusicProvider.qq);
    final qqAccount = session.account;

    gate.complete();
    await loggingOut;

    expect(session.provider, MusicProvider.qq);
    expect(session.account, qqAccount);
    expect(session.isSignedIn, isTrue);
    expect(session.status, isNot('已退出登录'));
    expect(logouts, isEmpty);
    // 权威凭据已删除：captured scope 的元数据必须清掉，即使当前 UI 在 QQ；
    // 但 UI 状态与 onLogout 仍只属于当前代际/作用域。
    expect(await store.read(netease), isNull);
  });

  test('切源后迟到的退出失败不污染新作用域错误', () async {
    const netease = AccountScope(MusicProvider.netease);
    await store.write(netease, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await store.write(
      AccountScope.forProvider(MusicProvider.qq),
      signedIn(MusicProvider.qq, uid: 'q-1'),
    );
    gateway.accounts['qq'] = signedIn(MusicProvider.qq, uid: 'q-1');
    await session.initialize();
    final gate = Completer<void>();
    gateway.logoutGate = gate;

    final loggingOut = session.logout();
    await clock.flushMicrotasks();
    await session.switchTo(AccountScope.forProvider(MusicProvider.qq));
    final qqStatus = session.status;

    gateway.logoutError = failure(
      MusicFailureKind.network,
      message: 'late logout failure',
    );
    gate.complete();
    await loggingOut;

    expect(session.provider, MusicProvider.qq);
    expect(session.status, qqStatus);
    expect(session.error, isNull);
    expect(session.isSignedIn, isTrue);
    expect(logouts, isEmpty);
    // 权威删除失败：不能清 captured scope 的元数据，账号仍可重试退出。
    expect(await store.read(netease), isNotNull);
  });

  test('退出失败切源后切回仍保留账号并重现失败提示', () async {
    const netease = AccountScope(MusicProvider.netease);
    const qq = AccountScope.forProvider(MusicProvider.qq);
    await store.write(netease, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await store.write(qq, signedIn(MusicProvider.qq, uid: 'q-1'));
    gateway.accounts['qq'] = signedIn(MusicProvider.qq, uid: 'q-1');
    await session.initialize();

    final gate = Completer<void>();
    gateway.logoutGate = gate;
    final loggingOut = session.logout();
    await clock.flushMicrotasks();

    await session.switchTo(qq);
    final qqStatus = session.status;

    gateway.logoutError = failure(
      MusicFailureKind.network,
      message: 'keystore delete failed',
    );
    gate.complete();
    await loggingOut;
    await clock.flushMicrotasks();

    expect(session.provider, MusicProvider.qq);
    expect(session.status, qqStatus);
    expect(session.error, isNull);
    expect(session.isSignedIn, isTrue);

    final fetchedBeforeReturn = gateway.fetchedScopes.length;
    await session.switchTo(netease);

    // 失败记录按作用域保留：切回后账号不被缓存恢复覆盖，失败提示重新可见。
    expect(session.isSignedIn, isTrue);
    expect(session.account.uid, 'n-1');
    expect(session.status, '退出登录失败，退出未完成，请重试');
    expect(session.error, contains('keystore delete failed'));
    expect(gateway.fetchedScopes, hasLength(fetchedBeforeReturn));
    expect(logouts, isEmpty);

    gateway.logoutGate = null;
    gateway.logoutError = null;
    await session.logout();
    await clock.flushMicrotasks();

    // 成功重试后失败记录清除，回到未登录。
    expect(session.isSignedIn, isFalse);
    expect(session.status, '已退出登录');
    expect(session.error, isNull);
    expect(await store.read(netease), isNull);
  });

  test('退出进行中切走再切回不恢复旧账号且最终清掉旧缓存', () async {
    const netease = AccountScope(MusicProvider.netease);
    const qq = AccountScope(MusicProvider.qq);
    await store.write(netease, signedIn(MusicProvider.netease, uid: 'n-1'));
    await store.write(qq, signedIn(MusicProvider.qq, uid: 'q-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    gateway.accounts['qq'] = signedIn(MusicProvider.qq, uid: 'q-1');
    await session.initialize();
    final gate = Completer<void>();
    gateway.logoutGate = gate;

    final loggingOut = session.logout();
    await clock.flushMicrotasks();
    expect(gateway.logoutScopes, <AccountScope>[netease]);

    await session.switchTo(qq);
    expect(session.account.uid, 'q-1');

    final fetchedBeforeReturn = gateway.fetchedScopes.length;
    final returning = session.switchTo(netease);
    await clock.flushMicrotasks();

    // 退出仍 pending：不得读取旧 signed-in 缓存，也不得发起恢复请求。
    expect(session.isSignedIn, isFalse);
    expect(session.account.displayName, '未登录');
    expect(session.status, contains('正在退出'));
    expect(gateway.fetchedScopes, hasLength(fetchedBeforeReturn));

    gate.complete();
    await loggingOut;
    await returning;

    expect(session.scope, netease);
    expect(session.isSignedIn, isFalse);
    expect(session.status, '未登录');
    expect(await store.read(netease), isNull);
    // 代际已因切源推进：迟到成功不回调旧作用域。
    expect(logouts, isEmpty);
  });

  test('退出进行中 401 不抢代际，退出成功后仍完成登出', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    final gate = Completer<void>();
    gateway.logoutGate = gate;
    final loggingOut = session.logout();
    await clock.flushMicrotasks();

    await session.markLoginExpired();
    expect(session.isLoginExpired, isFalse);
    expect(session.isSignedIn, isTrue);
    expect(session.account.displayName, isNot('登录已失效'));

    gate.complete();
    await loggingOut;

    expect(session.isSignedIn, isFalse);
    expect(session.isLoginExpired, isFalse);
    expect(session.status, '已退出登录');
    expect(logouts, <String>['netease']);
    expect(await store.read(scope), isNull);
  });

  test('退出失败后登录失效仍可正常标记', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    await session.initialize();
    final gate = Completer<void>();
    gateway.logoutGate = gate;
    gateway.logoutError = failure(
      MusicFailureKind.network,
      message: 'logout down',
    );
    final loggingOut = session.logout();
    await clock.flushMicrotasks();

    await session.markLoginExpired();
    expect(session.isLoginExpired, isFalse);

    gate.complete();
    await loggingOut;

    expect(session.isSignedIn, isTrue);
    expect(session.status, contains('退出登录失败'));
    expect(session.isLoginExpired, isFalse);

    await session.markLoginExpired();

    expect(session.isLoginExpired, isTrue);
    expect(session.isSignedIn, isFalse);
    expect(session.account.displayName, '登录已失效');
    expect(await store.read(scope), isNull);
  });

  test('两个作用域并发退出各自清理且只更新当前作用域', () async {
    const netease = AccountScope(MusicProvider.netease);
    const qq = AccountScope(MusicProvider.qq);
    await store.write(netease, signedIn(MusicProvider.netease, uid: 'n-1'));
    await store.write(qq, signedIn(MusicProvider.qq, uid: 'q-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    gateway.accounts['qq'] = signedIn(MusicProvider.qq, uid: 'q-1');
    await session.initialize();

    final neteaseGate = Completer<void>();
    gateway.logoutGate = neteaseGate;
    final loggingOutNetease = session.logout();
    await clock.flushMicrotasks();
    expect(gateway.logoutScopes, <AccountScope>[netease]);

    await session.switchTo(qq);
    // 另一个作用域退出 pending 不应冻结当前作用域的刷新。
    gateway.fetchedScopes.clear();
    await session.refreshAccount();
    expect(gateway.fetchedScopes, <AccountScope>[qq]);

    final qqGate = Completer<void>();
    gateway.logoutGate = qqGate;
    final loggingOutQq = session.logout();
    await clock.flushMicrotasks();
    expect(gateway.logoutScopes, <AccountScope>[netease, qq]);

    neteaseGate.complete();
    await loggingOutNetease;
    expect(session.scope, qq);
    expect(session.isSignedIn, isTrue);
    expect(session.status, isNot('已退出登录'));
    expect(logouts, isEmpty);
    expect(await store.read(netease), isNull);

    qqGate.complete();
    await loggingOutQq;
    expect(session.scope, qq);
    expect(session.isSignedIn, isFalse);
    expect(session.status, '已退出登录');
    expect(logouts, <String>['qq']);
    expect(await store.read(qq), isNull);
  });

  test('释放后迟到的退出完成不回调也不改写状态', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    gateway.accounts['netease'] = signedIn(MusicProvider.netease, uid: 'n-1');
    final local = SessionController(
      gateway: gateway,
      store: store,
      preferences: preferences,
      clock: clock,
      onLogout: (scope) => logouts.add(scope.key),
    );
    await local.initialize();
    final gate = Completer<void>();
    gateway.logoutGate = gate;
    final loggingOut = local.logout();
    await clock.flushMicrotasks();
    expect(gateway.logoutScopes, hasLength(1));

    local.dispose();
    gate.complete();
    await loggingOut;

    expect(logouts, isEmpty);
    expect(await store.read(scope), isNotNull);
  });

  test('缓存清理失败时标记失效仍然生效', () async {
    const scope = AccountScope(MusicProvider.netease);
    await store.write(scope, signedIn(MusicProvider.netease, uid: 'n-1'));
    session.dispose();
    session = SessionController(
      gateway: gateway,
      store: ThrowingAccountStore(backing: store),
      preferences: preferences,
      clock: clock,
    );
    await session.initialize();
    expect(session.isSignedIn, isTrue);

    await session.markLoginExpired();

    expect(session.isLoginExpired, isTrue);
    expect(session.isSignedIn, isFalse);
    expect(session.account.displayName, '登录已失效');
  });

  test('beginLogin 拒绝与当前作用域不匹配的方式并回报成败', () async {
    await session.initialize();

    final rejected = await session.beginLogin(LoginMethod.qqQr);
    expect(rejected, isFalse);
    expect(session.login.state.method, isNull);
    expect(gateway.createdMethods, isEmpty);

    final started = await session.beginLogin(LoginMethod.neteaseQr);
    expect(started, isTrue);
    expect(session.login.state.method, LoginMethod.neteaseQr);
  });
}
