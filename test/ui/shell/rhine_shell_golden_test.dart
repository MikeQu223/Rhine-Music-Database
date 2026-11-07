import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/components/rhine_components.dart';
import 'package:rhine_music_database/ui/core/responsive/rhine_responsive.dart';
import 'package:rhine_music_database/ui/core/tokens/rhine_tokens.dart';
import 'package:rhine_music_database/ui/shell/rhine_shell_kit.dart';

import '../support/rhine_test_fonts.dart';
import '../support/rhine_test_sizes.dart';

const List<RhineDestination> _sections = <RhineDestination>[
  RhineDestination(label: '发现音乐', shortLabel: '发现', icon: Icons.explore_outlined),
  RhineDestination(label: '音乐检索', shortLabel: '检索', icon: Icons.search_rounded),
  RhineDestination(label: '我的音乐', shortLabel: '我的', icon: Icons.library_music_outlined),
  RhineDestination(label: '设置', shortLabel: '设置', icon: Icons.tune_rounded),
];

Widget _index(BuildContext context, int index) {
  return ListView(
    padding: EdgeInsets.zero,
    children: <Widget>[
      for (int row = 0; row < 8; row++)
        RhineListRow(
          number: row + 1,
          title: 'Archive Signal ' + (row + 1).toString(),
          artist: 'Rhine Ensemble',
          album: 'Collected Works',
          duration: '0' + (row + 3).toString() + ':12',
          selected: row == 2,
        ),
    ],
  );
}

Widget _stage(BuildContext context, int index) {
  final RhineColors colors = context.rhineColors;
  final RhineTypeScale type = context.rhineType;
  return Padding(
    padding: EdgeInsets.all(context.rhineMetrics.pageInset),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('STAGE / ' + index.toString(), style: type.brandMeta.copyWith(color: colors.inkTertiary)),
        SizedBox(height: RhineSpacing.md),
        Text('Signal Drift', style: type.display.copyWith(color: colors.ink)),
        SizedBox(height: RhineSpacing.sm),
        Text('Lumen / Collected Works / 2026', style: type.subtitle.copyWith(color: colors.inkSecondary)),
      ],
    ),
  );
}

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

const bool _goldensEnabled = bool.fromEnvironment('RHINE_GOLDENS');

void main() {
  setUpAll(loadRhineTestFonts);

  for (final RhineTestSurface surface in rhineTestSurfaces) {
    for (final Brightness brightness in rhineTestBrightnesses) {
      testWidgets(
        'shell golden ' + surface.slug + ' ' + rhineBrightnessSlug(brightness),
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
            home: MediaQuery(
              data: MediaQueryData(size: surface.size),
              child: RhineShell(
                sections: _sections,
                libraryName: 'RHINE ARCHIVE',
                totalLabel: '0128 TRACKS / 042 ALBUMS',
                indexBuilder: _index,
                stageBuilder: _stage,
                playerBar: _player(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await expectLater(
          find.byType(RhineShell),
          matchesGoldenFile(rhineGoldenPath(surface, brightness, 'shell')),
        );
        },
      );
    }
  }
}
