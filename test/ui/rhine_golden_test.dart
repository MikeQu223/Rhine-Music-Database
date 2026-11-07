import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/components/rhine_components.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

import 'support/rhine_test_fonts.dart';
import 'support/rhine_test_sizes.dart';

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

/// Baseline gallery for the fixed CI renderer. Baselines are generated once in
/// the pinned environment; they are intentionally not produced on this host.
const bool _goldensEnabled = bool.fromEnvironment('RHINE_GOLDENS');

class _RhineGallery extends StatelessWidget {
  const _RhineGallery();

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.rhineColors.canvas,
      child: Column(
        children: <Widget>[
          RhineTopBar(
            libraryName: 'RHINE ARCHIVE',
            totalLabel: '0128 TRACKS / 042 ALBUMS',
            trailing: IconButton(
              onPressed: () {},
              icon: const Icon(Icons.more_horiz_rounded),
              tooltip: '更多',
            ),
          ),
          RhineTabBar(tabs: _tabs, selectedIndex: 0, onSelected: (int _) {}),
          Expanded(
            child: ListView.builder(
              itemCount: 6,
              itemBuilder: (BuildContext context, int index) {
                return RhineListRow(
                  number: index + 1,
                  title: 'Signal Drift ' + (index + 1).toString(),
                  artist: 'Lumen',
                  album: 'Archive Signal',
                  duration: '03:4' + index.toString(),
                  selected: index == 1,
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
      ),
    );
  }
}

void main() {
  setUpAll(() async {
    await loadRhineTestFonts();
  });

  for (final RhineTestSurface surface in rhineTestSurfaces) {
    for (final Brightness brightness in rhineTestBrightnesses) {
      testWidgets(
        'gallery ' + surface.slug + ' ' + rhineBrightnessSlug(brightness),
        skip: _goldensEnabled
            ? false
            : 'goldens require the pinned CI renderer; run with --dart-define=RHINE_GOLDENS=true --update-goldens',
        (WidgetTester tester) async {
        tester.view.physicalSize = surface.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final RhineLayout layout = RhineLayout.fromSize(surface.size);
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: RhineTheme.data(brightness: brightness, layout: layout),
            home: const Scaffold(body: _RhineGallery()),
          ),
        );
        await tester.pumpAndSettle();

        await expectLater(
          find.byType(_RhineGallery),
          matchesGoldenFile(rhineGoldenPath(surface, brightness, 'gallery')),
        );
        },
      );
    }
  }
}
