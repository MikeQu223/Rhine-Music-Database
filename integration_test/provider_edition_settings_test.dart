/// 平台/酷狗 edition 隔离与设置错误可见：
/// - 切换检索 provider 会清空旧结果，后续请求只走 fixture 网关；
/// - 酷狗标准版/概念版使用不同账号存储键，互不覆盖；
/// - 设置页退出失败时错误条可见且登录态不被误清。
///
/// 全程不使用真实 QQ/酷狗账号，不访问网络。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/accounts/accounts.dart';
import 'package:rhine_music_database/features/settings/settings.dart';

import 'support/fixture_app.dart';
import 'support/fixtures.dart';
import 'support/test_actions.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('切换 provider 清空结果且酷狗 edition 账号隔离', (tester) async {
    await useFixtureSurface(tester, const Size(390, 844));

    final sirenTrack = fixtureTrack(id: 'siren-1', title: '月光');
    final kugouTrack = fixtureTrack(
      id: 'kugou-1',
      provider: MusicProvider.kugou,
      title: '海阔天空',
    );
    final gateway = FixtureSearchGateway((request) async {
      if (request.provider == MusicProvider.kugou) {
        return fixturePage(<MediaItem>[kugouTrack]);
      }
      return fixturePage(<MediaItem>[sirenTrack]);
    });
    final harness = FixtureHarness(
      gateway: gateway,
      tracks: <Track>[sirenTrack],
    );
    addTearDown(harness.dispose);

    await tester.pumpWidget(FixtureApp(harness: harness));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey<String>('search.field')),
      '月光',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('search.submit')),
    );
    await tester.pumpAndSettle();

    expect(gateway.requests.last.provider, MusicProvider.siren);
    expect(
      find.byKey(ValueKey<String>('search.item.' + sirenTrack.key)),
      findsOneWidget,
    );

    // 跨平台切换必须清空旧结果与草稿，不能串平台。
    harness.search.setProvider(MusicProvider.kugou);
    await tester.pump();
    expect(harness.search.state.items, isEmpty);
    expect(harness.search.state.keyword, isEmpty);

    await tester.enterText(
      find.byKey(const ValueKey<String>('search.field')),
      '海阔天空',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('search.submit')),
    );
    await tester.pumpAndSettle();

    expect(gateway.requests.last.provider, MusicProvider.kugou);
    expect(
      find.byKey(ValueKey<String>('search.item.' + kugouTrack.key)),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey<String>('search.item.' + sirenTrack.key)),
      findsNothing,
    );

    // 酷狗标准版/概念版账号写入不同的 accountStorageKey，互不覆盖。
    final store = MemoryAccountStore();
    final standardScope = AccountScope.kugou(KugouEdition.standard);
    final conceptScope = AccountScope.kugou(KugouEdition.concept);
    await store.write(
      standardScope,
      Account(
        provider: MusicProvider.kugou,
        uid: 'standard-uid',
        nickname: '标准版听者',
        authenticated: true,
      ),
    );
    await store.write(
      conceptScope,
      Account(
        provider: MusicProvider.kugou,
        uid: 'concept-uid',
        nickname: '概念版听者',
        authenticated: true,
      ),
    );

    expect(
      (await store.read(standardScope))?.nickname,
      '标准版听者',
    );
    expect(
      (await store.read(conceptScope))?.nickname,
      '概念版听者',
    );
    expect(
      standardScope.accountStorageKey,
      isNot(conceptScope.accountStorageKey),
    );
  });

  testWidgets('设置页退出失败可见且不丢登录态', (tester) async {
    await useFixtureSurface(tester, const Size(390, 844));

    final preferences = FixtureSettingsPreferences();
    final effects = FixtureSettingsEffects()..failLogout = true;
    final controller = SettingsController(
      readPreference: preferences.read,
      writePreference: preferences.write,
      effects: effects,
      provider: MusicProvider.netease,
      account: Account(
        provider: MusicProvider.netease,
        uid: 'fixture-user',
        nickname: '听者',
        authenticated: true,
      ),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('settings-account-action')),
      findsOneWidget,
    );
    expect(find.text('退出登录'), findsOneWidget);

    await tester.tap(
      find.byKey(const Key('settings-account-action')),
    );
    await tester.pumpAndSettle();

    expect(effects.logoutCalls, 1);
    expect(
      find.text(SettingsController.effectFailureStatus),
      findsOneWidget,
    );
    // 失败时账号未被清除，仍显示退出入口。
    expect(find.text('退出登录'), findsOneWidget);

    await tester.tap(
      find.byKey(const Key('settings-provider-switch')),
    );
    await tester.pumpAndSettle();
    expect(effects.switchProviderCalls, 1);
  });
}
