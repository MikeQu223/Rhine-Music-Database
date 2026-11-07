import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/components/rhine_components.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

import '../support/rhine_test_pump.dart';
import '../support/rhine_test_sizes.dart';

const List<RhineDestination> _destinations = <RhineDestination>[
  RhineDestination(label: '发现音乐', shortLabel: '发现', icon: Icons.explore_outlined),
  RhineDestination(label: '音乐检索', shortLabel: '检索', icon: Icons.search_rounded),
  RhineDestination(label: '我的音乐', shortLabel: '我的', icon: Icons.library_music_outlined),
  RhineDestination(label: '设置', shortLabel: '设置', icon: Icons.tune_rounded),
];

const List<RhineTab> _tabs = <RhineTab>[
  RhineTab(label: '全部', count: 128),
  RhineTab(label: '专辑', count: 42),
  RhineTab(label: '艺人', count: 18),
];

class _ShellStress extends StatelessWidget {
  const _ShellStress();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        const RhineTopBar(
          libraryName: 'RHINE ARCHIVE',
          totalLabel: '0128 TRACKS / 042 ALBUMS',
        ),
        RhineTabBar(tabs: _tabs, selectedIndex: 1, onSelected: (int _) {}),
        Expanded(
          child: ListView.builder(
            itemCount: 8,
            itemBuilder: (BuildContext context, int index) {
              return RhineListRow(
                number: index + 1,
                title: 'Signal Drift ' + (index + 1).toString(),
                artist: 'Lumen',
                album: 'Archive Signal',
                duration: '03:45',
                selected: index == 2,
              );
            },
          ),
        ),
        RhinePlayerBar(
          title: 'Signal Drift',
          artist: 'Lumen',
          progress: 0.42,
          isPlaying: true,
          positionLabel: '01:42',
          durationLabel: '04:06',
          onPlayPause: () {},
          onNext: () {},
          onPrevious: () {},
        ),
        RhineNavBar(destinations: _destinations, selectedIndex: 0, onSelected: (int _) {}),
      ],
    );
  }
}
void main() {
  testWidgets('top bar renders identity at 320x480 without overflow', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      child: const RhineTopBar(
        libraryName: 'RHINE ARCHIVE',
        totalLabel: '0128 TRACKS / 042 ALBUMS',
      ),
    );

    expect(find.text('RHINE LAB'), findsOneWidget);
    expect(find.text('MUSIC DATABASE'), findsOneWidget);
    expect(find.text('RHINE ARCHIVE'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(RhineTopBar)).height,
      greaterThanOrEqualTo(RhineSizes.topBarCompact),
    );
  });

  testWidgets('top bar grows instead of overflowing at 200 percent text', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.dark,
      textScaler: const TextScaler.linear(2),
      child: const RhineTopBar(
        libraryName: 'RHINE ARCHIVE',
        totalLabel: '0128 TRACKS',
      ),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(RhineTopBar)).height,
      greaterThan(RhineSizes.topBarCompact),
    );
  });

  testWidgets('nav bar reports selection and meets the touch target', (WidgetTester tester) async {
    int selected = 0;
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneCompact,
      brightness: Brightness.light,
      child: StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          return RhineNavBar(
            destinations: _destinations,
            selectedIndex: selected,
            onSelected: (int index) => setState(() => selected = index),
          );
        },
      ),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(RhineNavBar)).height,
      greaterThanOrEqualTo(RhineSizes.minTouchTarget),
    );
    await tester.tap(find.text('检索'));
    await tester.pump();
    expect(selected, 1);
  });

  testWidgets('list row shows number, metadata, duration and selected state', (WidgetTester tester) async {
    bool tapped = false;
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      child: RhineListRow(
        number: 7,
        title: '夜航',
        artist: 'Lumen',
        album: 'Signal',
        duration: '04:12',
        selected: true,
        onTap: () => tapped = true,
      ),
    );

    expect(find.text('07'), findsOneWidget);
    expect(find.text('夜航'), findsOneWidget);
    expect(find.text('04:12'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(RhineListRow)).height,
      greaterThanOrEqualTo(RhineSizes.listRowCompact),
    );
    await tester.tap(find.byType(RhineListRow));
    expect(tapped, isTrue);
  });

  testWidgets('tab bar changes tabs and keeps 48dp targets', (WidgetTester tester) async {
    int selected = 0;
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      child: StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          return RhineTabBar(
            tabs: _tabs,
            selectedIndex: selected,
            onSelected: (int index) => setState(() => selected = index),
          );
        },
      ),
    );

    expect(tester.takeException(), isNull);
    final Finder firstTab = find.ancestor(
      of: find.text('全部  128'),
      matching: find.byType(InkWell),
    );
    expect(tester.getSize(firstTab.first).height, greaterThanOrEqualTo(RhineSizes.minTouchTarget));
    await tester.tap(find.text('专辑  42'));
    await tester.pump();
    expect(selected, 1);
  });

  testWidgets('compact player bar fits 320x480 and toggles playback', (WidgetTester tester) async {
    bool playing = false;
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      child: StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          return RhinePlayerBar(
            title: 'Signal Drift',
            artist: 'Lumen',
            progress: 0.4,
            isPlaying: playing,
            onPlayPause: () => setState(() => playing = !playing),
          );
        },
      ),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(RhinePlayerBar)).height,
      greaterThanOrEqualTo(RhineSizes.playerBarCompact),
    );
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    expect(playing, isTrue);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
  });

  testWidgets('full player bar exposes previous and next on tablet', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfaceTabletSmall,
      brightness: Brightness.dark,
      child: RhinePlayerBar(
        title: 'Signal Drift',
        artist: 'Lumen',
        progress: 0.4,
        positionLabel: '01:42',
        durationLabel: '04:06',
        onPlayPause: () {},
        onNext: () {},
        onPrevious: () {},
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.skip_previous_rounded), findsOneWidget);
    expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
    expect(find.text('01:42 / 04:06'), findsOneWidget);
    expect(
      tester.getSize(find.byType(RhinePlayerBar)).height,
      greaterThanOrEqualTo(RhineSizes.playerBarFull),
    );
  });

  testWidgets('portrait confirm opens a sheet and reports cancel', (WidgetTester tester) async {
    bool? confirmed;
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      child: Builder(
        builder: (BuildContext context) {
          return Center(
            child: TextButton(
              onPressed: () async {
                confirmed = await showRhineConfirm(
                  context,
                  title: '移出资料库',
                  message: '该曲目仍在磁盘上，只从当前资料库移除。',
                  confirmLabel: '移除',
                  destructive: true,
                );
              },
              child: const Text('open confirm'),
            ),
          );
        },
      ),
    );

    await tester.tap(find.text('open confirm'));
    await tester.pumpAndSettle();
    expect(find.byType(RhineModalSheet), findsOneWidget);
    expect(tester.getSize(find.byType(RhineModalSheet)).width, lessThanOrEqualTo(RhineSizes.sheetMaxWidth));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(confirmed, isFalse);
    expect(find.byType(RhineModalSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('modal sheet scrolls instead of overflowing above the keyboard', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfaceLandscapeSmall,
      brightness: Brightness.light,
      viewInsets: const EdgeInsets.only(bottom: 240),
      wrapInScaffold: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: RhineModalSheet(
          title: '筛选资料库',
          subtitle: '输入关键字后应用筛选',
          actions: <Widget>[
            TextButton(onPressed: () {}, child: const Text('重置')),
            FilledButton(onPressed: () {}, child: const Text('应用')),
          ],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const TextField(decoration: InputDecoration(hintText: '搜索资料库')),
              for (int index = 0; index < 6; index++)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text('Filter row ' + index.toString()),
                ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('筛选资料库'), findsOneWidget);
    expect(find.text('应用'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('modal dialog caps width and confirm reports both choices', (WidgetTester tester) async {
    bool confirmed = false;
    bool cancelled = false;
    await rhinePumpSurface(
      tester,
      surface: rhineSurfaceLandscapeSmall,
      brightness: Brightness.light,
      child: Center(
        child: RhineConfirmDialog(
          title: '移出资料库',
          message: '该曲目仍在磁盘上，只从当前资料库移除。',
          confirmLabel: '移除',
          destructive: true,
          onConfirm: () => confirmed = true,
          onCancel: () => cancelled = true,
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(RhineModalSheet)).width,
      lessThanOrEqualTo(RhineSizes.dialogMaxWidth),
    );
    await tester.tap(find.text('取消'));
    expect(cancelled, isTrue);
    await tester.tap(find.text('移除'));
    expect(confirmed, isTrue);
  });

  testWidgets('toast appears above the shell and dismisses itself', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneCompact,
      brightness: Brightness.dark,
      child: Builder(
        builder: (BuildContext context) {
          return Center(
            child: TextButton(
              onPressed: () => showRhineToast(context, '已加入队列'),
              child: const Text('toast'),
            ),
          );
        },
      ),
    );

    await tester.tap(find.text('toast'));
    await tester.pump();
    expect(find.text('已加入队列'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('已加入队列'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty, error and loading states render across themes', (WidgetTester tester) async {
    for (final Brightness brightness in rhineTestBrightnesses) {
      await rhinePumpSurface(
        tester,
        surface: rhineSurfacePhoneSmall,
        brightness: brightness,
        child: const RhineEmptyState(
          title: '资料库为空',
          message: '添加一个音乐文件夹后，这里会显示曲目。',
        ),
      );
      expect(find.text('资料库为空'), findsOneWidget);
      expect(tester.takeException(), isNull);

      bool retried = false;
      await rhinePumpSurface(
        tester,
        surface: rhineSurfacePhoneSmall,
        brightness: brightness,
        child: RhineErrorState(
          title: '无法读取资料库',
          message: '检查文件夹权限后重试。',
          onRetry: () => retried = true,
        ),
      );
      await tester.tap(find.text('重试'));
      expect(retried, isTrue);
      expect(tester.takeException(), isNull);

      await rhinePumpSurface(
        tester,
        surface: rhineSurfacePhoneSmall,
        brightness: brightness,
        child: const RhineLoadingState(label: '正在载入'),
      );
      expect(find.text('正在载入'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('icon button is exactly 48dp and respects disabled state', (WidgetTester tester) async {
    int taps = 0;
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      child: Row(
        children: <Widget>[
          RhineIconButton(
            icon: Icons.shuffle_rounded,
            semanticLabel: '随机播放',
            onPressed: () => taps++,
          ),
          const RhineIconButton(
            icon: Icons.repeat_rounded,
            semanticLabel: '循环播放',
            onPressed: null,
          ),
        ],
      ),
    );

    expect(tester.takeException(), isNull);
    final Size enabled = tester.getSize(find.byType(RhineIconButton).first);
    expect(enabled, const Size(RhineSizes.minTouchTarget, RhineSizes.minTouchTarget));
    await tester.tap(find.byType(RhineIconButton).first);
    expect(taps, 1);
    await tester.tap(find.byType(RhineIconButton).last);
    expect(taps, 1);
  });

  testWidgets('progress reports determinate value and label', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      child: const RhineProgress(
        value: 0.5,
        semanticLabel: '播放进度',
        semanticValue: '50%',
      ),
    );

    final LinearProgressIndicator bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, 0.5);
    expect(bar.semanticsLabel, '播放进度');
    expect(tester.takeException(), isNull);
  });

  testWidgets('component composition survives the 7 size x 2 theme matrix', (WidgetTester tester) async {
    for (final RhineTestSurface surface in rhineTestSurfaces) {
      for (final Brightness brightness in rhineTestBrightnesses) {
        await rhinePumpSurface(
          tester,
          surface: surface,
          brightness: brightness,
          child: const _ShellStress(),
        );
        expect(
          tester.takeException(),
          isNull,
          reason: 'overflow at ' + surface.label + ' / ' + rhineBrightnessSlug(brightness),
        );
        expect(find.byType(RhinePlayerBar), findsOneWidget);
        expect(find.byType(RhineNavBar), findsOneWidget);
      }
    }
  });

  testWidgets('component composition survives 200 percent text scaling', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      textScaler: const TextScaler.linear(2),
      child: const _ShellStress(),
    );
    expect(tester.takeException(), isNull);
  });
}
