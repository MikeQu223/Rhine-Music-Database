import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/components/rhine_components.dart';
import 'package:rhine_music_database/ui/core/responsive/rhine_responsive.dart';
import 'package:rhine_music_database/ui/core/tokens/rhine_tokens.dart';
import 'package:rhine_music_database/ui/shell/rhine_keyboard_auto_scroll.dart';
import 'package:rhine_music_database/ui/shell/rhine_shell.dart';
import 'package:rhine_music_database/ui/shell/rhine_shell_controller.dart';

import '../support/rhine_test_sizes.dart';

const List<RhineDestination> _sections = <RhineDestination>[
  RhineDestination(label: '发现音乐', shortLabel: '发现', icon: Icons.explore_outlined),
  RhineDestination(label: '音乐检索', shortLabel: '检索', icon: Icons.search_rounded),
  RhineDestination(label: '我的音乐', shortLabel: '我的', icon: Icons.library_music_outlined),
  RhineDestination(label: '设置', shortLabel: '设置', icon: Icons.tune_rounded),
];

const RhineTestSurface _tabletPortrait =
    RhineTestSurface('800x1200 portrait', Size(800, 1200));

Widget _player() {
  return RhinePlayerBar(
    title: 'Signal Drift',
    artist: 'Lumen',
    progress: 0.4,
    isPlaying: true,
    positionLabel: '01:42',
    durationLabel: '04:06',
    onPlayPause: () {},
    onNext: () {},
    onPrevious: () {},
  );
}

Widget _index(BuildContext context, int index, {bool withDraft = false}) {
  final RhineShellController controller = RhineShellScope.of(context).controller;
  final ScrollController scroll = controller.scrollControllerFor(index);
  final Widget list = ListView.builder(
    controller: scroll,
    itemCount: 30,
    itemBuilder: (BuildContext context, int row) {
      return SizedBox(
        height: 48,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text('S$index-$row'),
        ),
      );
    },
  );
  if (!withDraft) {
    return list;
  }
  // Only the first section owns a search field: a TextEditingController must
  // not be attached to several fields at once.
  return Column(
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.all(8),
        child: TextField(
          controller: controller.draftController('search'),
          decoration: const InputDecoration(hintText: '搜索资料库'),
        ),
      ),
      Expanded(child: RhineKeyboardAutoScroll(controller: scroll, child: list)),
    ],
  );
}

Widget _stage(BuildContext context, int index) {
  return ColoredBox(
    key: Key('stage-$index'),
    color: context.rhineColors.surface,
    child: Center(child: Text('STAGE $index')),
  );
}

Future<void> _pumpShell(
  WidgetTester tester, {
  required RhineTestSurface surface,
  RhineShellController? controller,
  Brightness brightness = Brightness.light,
  double keyboardInset = 0,
  bool withDraft = false,
  bool withStage = true,
  bool withPlayer = true,
  VoidCallback? onBack,
  RhineShellPaneBuilder? indexBuilder,
}) async {
  tester.view.physicalSize = surface.size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final EdgeInsets insets = EdgeInsets.only(bottom: keyboardInset);
  final RhineLayout layout = RhineLayout.fromSize(surface.size, viewInsets: insets);
  final RhineShellPaneBuilder defaultIndexBuilder =
      (BuildContext context, int index) => _index(context, index, withDraft: withDraft);
  await tester.pumpWidget(
    MaterialApp(
      theme: RhineTheme.data(brightness: brightness, layout: layout),
      home: MediaQuery(
        data: MediaQueryData(size: surface.size, viewInsets: insets),
        child: RhineShell(
          sections: _sections,
          controller: controller,
          libraryName: 'RHINE ARCHIVE',
          totalLabel: '0128 TRACKS / 042 ALBUMS',
          indexBuilder: indexBuilder ?? defaultIndexBuilder,
          stageBuilder: withStage ? _stage : null,
          playerBar: withPlayer ? _player() : null,
          onBack: onBack,
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('compact portrait renders one column with top bar, nav and player bar',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(tester, surface: rhineSurfacePhoneSmall, controller: controller);

    expect(find.byKey(const Key('rhine-shell-index-pane')), findsNothing);
    expect(find.byKey(const Key('rhine-shell-stage-pane')), findsNothing);
    expect(find.byType(RhineTopBar), findsOneWidget);
    expect(find.byType(RhineNavBar), findsOneWidget);
    expect(find.byType(RhinePlayerBar), findsOneWidget);
    expect(find.text('S0-0'), findsOneWidget);

    await tester.tap(find.text('检索'));
    await tester.pumpAndSettle();

    expect(controller.selectedIndex, 1);
    expect(find.text('S1-0'), findsOneWidget);
  });

  testWidgets('landscape splits the frame into index and stage panes',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(tester, surface: rhineSurfaceLandscapeSmall, controller: controller);

    expect(find.byKey(const Key('rhine-shell-index-pane')), findsOneWidget);
    expect(find.byKey(const Key('rhine-shell-stage-pane')), findsOneWidget);
    expect(find.text('STAGE 0'), findsOneWidget);

    final Rect pane = tester.getRect(find.byKey(const Key('rhine-shell-index-pane')));
    expect(pane.width, closeTo(800 * RhineBreakpoints.landscapeSplit, 0.5));
    expect(pane.height, closeTo(_pumpBodyHeight(800, 360), 0.5));

    await tester.tap(find.text('音乐检索'));
    await tester.pumpAndSettle();

    expect(controller.selectedIndex, 1);
    expect(find.text('STAGE 1'), findsOneWidget);
  });

  testWidgets('tablet portrait uses the two pane split with the tablet fraction',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(tester, surface: _tabletPortrait, controller: controller);

    expect(find.byKey(const Key('rhine-shell-index-pane')), findsOneWidget);
    final Rect pane = tester.getRect(find.byKey(const Key('rhine-shell-index-pane')));
    expect(pane.width, closeTo(800 * RhineBreakpoints.tabletSplit, 0.5));
  });

  testWidgets('rotation keeps selection, drafts, scroll offset and open modals',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(
      tester,
      surface: rhineSurfacePhoneCompact,
      controller: controller,
      withDraft: true,
    );

    final ScrollController first = controller.scrollControllerFor(0);
    first.jumpTo(240);
    await tester.pump();

    await tester.enterText(find.byType(TextField), '夜航');
    expect(controller.draftText('search'), '夜航');

    controller.select(1);
    await tester.pump();
    controller.scrollControllerFor(1).jumpTo(120);
    controller.openModal(
      RhineModalEntry(
        id: 'queue',
        title: '播放队列',
        builder: (BuildContext context) => const Text('modal body'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('modal body'), findsOneWidget);

    // Re-pump the same widget position with the rotated surface while keeping
    // the controller: this is what a configuration change does to the State.
    await _pumpShell(
      tester,
      surface: rhineSurfaceLandscapeSmall,
      controller: controller,
      withDraft: true,
    );
    await tester.pumpAndSettle();

    expect(controller.selectedIndex, 1);
    expect(find.text('modal body'), findsOneWidget);
    expect(find.text('STAGE 1'), findsOneWidget);
    expect(controller.draftText('search'), '夜航');

    final ScrollController second = controller.scrollControllerFor(1);
    expect(second.hasClients, isTrue);
    expect(second.offset, greaterThan(0));
    // The pane that is not selected keeps its controller and its offset too.
    expect(identical(controller.scrollControllerFor(0), first), isTrue);
    expect(first.offset, closeTo(240, 1));
  });

  testWidgets('immersive landscape keyboard hides top bar, nav and player bar',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(
      tester,
      surface: rhineSurfaceLandscapeSmall,
      controller: controller,
      keyboardInset: 150,
    );

    expect(find.byType(RhineTopBar), findsNothing);
    expect(find.byType(RhineNavBar), findsNothing);
    expect(find.byType(RhinePlayerBar), findsNothing);
    expect(find.byKey(const Key('rhine-shell-stage-pane')), findsOneWidget);
    expect(find.text('S0-0'), findsOneWidget);
  });

  testWidgets('system back closes exactly one modal per gesture',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(tester, surface: rhineSurfacePhoneSmall, controller: controller);
    controller.openModal(
      RhineModalEntry(
        id: 'first',
        builder: (BuildContext context) => const Text('modal first'),
      ),
    );
    controller.openModal(
      RhineModalEntry(
        id: 'second',
        builder: (BuildContext context) => const Text('modal second'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('modal second'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(controller.modalDepth, 1);
    expect(find.text('modal second'), findsNothing);
    expect(find.text('modal first'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(controller.modalDepth, 0);
    expect(find.text('modal first'), findsNothing);
  });

  testWidgets('back is consumed without closing a modal that opted out',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(tester, surface: rhineSurfacePhoneSmall, controller: controller);
    controller.openModal(
      RhineModalEntry(
        id: 'blocking',
        backDismissible: false,
        builder: (BuildContext context) => const Text('blocking modal'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(controller.modalDepth, 1);
    expect(find.text('blocking modal'), findsOneWidget);
  });

  testWidgets('stage fallback explains how to pick content',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(
      tester,
      surface: rhineSurfaceLandscapeSmall,
      controller: controller,
      withStage: false,
    );

    expect(find.text('从左侧索引选择内容，详情会显示在这里。'), findsOneWidget);
  });

  testWidgets('panes can read the shell scope', (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);
    RhineShellScope? captured;

    await _pumpShell(
      tester,
      surface: rhineSurfaceLandscapeSmall,
      controller: controller,
      indexBuilder: (BuildContext context, int index) {
        captured = RhineShellScope.maybeOf(context);
        return Text('probe-$index');
      },
    );

    expect(captured, isNotNull);
    expect(identical(captured!.controller, controller), isTrue);
    expect(captured!.layout.twoPane, isTrue);
  });

  testWidgets('re-tapping the selected destination scrolls that section to the top',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpShell(tester, surface: rhineSurfacePhoneCompact, controller: controller);
    final ScrollController scroll = controller.scrollControllerFor(0);
    scroll.jumpTo(240);
    await tester.pump();

    await tester.tap(find.text('发现'));
    await tester.pumpAndSettle();

    expect(controller.selectedIndex, 0);
    expect(scroll.offset, closeTo(0, 0.5));
  });

  testWidgets('shell owns a controller when none is passed', (WidgetTester tester) async {
    RhineShellController? owned;
    await _pumpShell(
      tester,
      surface: rhineSurfacePhoneSmall,
      indexBuilder: (BuildContext context, int index) {
        owned = RhineShellScope.maybeOf(context)?.controller ?? owned;
        return Text('pane-$index');
      },
    );

    expect(find.byType(RhineTopBar), findsOneWidget);
    expect(owned, isNotNull);

    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();

    expect(owned!.selectedIndex, 2);
  });

  testWidgets('RhineKeyboardAutoScroll keeps results visible when the IME opens',
      (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    Widget build(double inset) {
      return MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 800),
          viewInsets: EdgeInsets.only(bottom: inset),
        ),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: RhineKeyboardAutoScroll(
            controller: controller,
            child: ListView.builder(
              controller: controller,
              itemCount: 50,
              itemBuilder: (BuildContext context, int index) =>
                  SizedBox(height: 50, child: Text('row $index')),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build(0));
    await tester.pumpWidget(build(300));
    await tester.pumpAndSettle();

    expect(controller.hasClients, isTrue);
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });
}

double _pumpBodyHeight(double width, double height) {
  final RhineLayout layout = RhineLayout.fromSize(Size(width, height));
  final RhineMetrics metrics = RhineMetrics.forLayout(layout);
  return metrics.resultViewportHeight;
}
