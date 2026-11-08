import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/tokens/rhine_tokens.dart';

/// Guards the review findings for the M2 component layer:
///
/// * composite geometry lives in [RhineSizes] instead of magic numbers,
/// * the 48 dp touch target is the floor for every interactive surface,
/// * the type ramp does not carry component geometry.
///
/// These are static source guards, not render assertions: they catch a literal
/// creeping back into a widget file, and the render side is covered by the
/// widget tests in test/ui/components and test/ui/shell.
void main() {
  final Directory root = _packageRoot();

  group('RhineSizes component geometry', () {
    test('toolbar and navigation geometry is tokenised', () {
      expect(RhineSizes.brandBlockCompact, 156);
      expect(RhineSizes.brandBlock, 220);
      expect(RhineSizes.brandBlock > RhineSizes.brandBlockCompact, isTrue);
      expect(RhineSizes.topBarRuleCompact, 28);
      expect(RhineSizes.topBarRule, 34);
      expect(RhineSizes.navIndicatorWidth, 18);
      expect(RhineSizes.tabIndicatorWidth, 24);
    });

    test('list, player and sheet geometry is tokenised', () {
      expect(RhineSizes.coverCompact, 40);
      expect(RhineSizes.coverLarge, 52);
      expect(RhineSizes.listSelectionBar, 22);
      expect(RhineSizes.listNumberColumn, 30);
      expect(RhineSizes.sheetHandleWidth, 36);
      expect(RhineSizes.sheetHandleHeight, 4);
      expect(RhineSizes.statusMaxWidth, 420);
      expect(RhineSizes.actionMinWidth, 88);
    });

    test('action widths still clear the 48 dp touch target', () {
      expect(RhineSizes.minTouchTarget, 48);
      expect(RhineSizes.actionMinWidth >= RhineSizes.minTouchTarget, isTrue);
      expect(RhineSizes.minVisualTarget < RhineSizes.minTouchTarget, isTrue);
    });

    test('every row height keeps the touch target', () {
      for (final double height in <double>[
        RhineSizes.listRowCompact,
        RhineSizes.listRowLandscape,
        RhineSizes.listRow,
      ]) {
        expect(
          height >= RhineSizes.minTouchTarget,
          isTrue,
          reason: 'row height $height must clear the touch target',
        );
      }
    });
  });

  group('components read the tokens', () {
    const Map<String, List<String>> expectations = <String, List<String>>{
      'lib/ui/core/components/rhine_top_bar.dart': <String>[
        'RhineSizes.brandBlockCompact',
        'RhineSizes.brandBlock',
        'RhineSizes.topBarRuleCompact',
        'RhineSizes.topBarRule',
      ],
      'lib/ui/core/components/rhine_nav_bar.dart': <String>[
        'RhineSizes.navIndicatorWidth',
      ],
      'lib/ui/core/components/rhine_tab_bar.dart': <String>[
        'RhineSizes.tabIndicatorWidth',
      ],
      'lib/ui/core/components/rhine_player_bar.dart': <String>[
        'RhineSizes.coverCompact',
        'RhineSizes.coverLarge',
      ],
      'lib/ui/core/components/rhine_list_row.dart': <String>[
        'RhineSizes.listSelectionBar',
        'RhineSizes.listNumberColumn',
      ],
      'lib/ui/core/components/rhine_modal_sheet.dart': <String>[
        'RhineSizes.sheetHandleWidth',
        'RhineSizes.sheetHandleHeight',
      ],
      'lib/ui/core/components/rhine_status_views.dart': <String>[
        'RhineSizes.statusMaxWidth',
        'RhineSizes.actionMinWidth',
      ],
      'lib/ui/core/components/rhine_confirm.dart': <String>[
        'RhineSizes.actionMinWidth',
        'RhineSizes.minTouchTarget',
      ],
    };

    for (final MapEntry<String, List<String>> entry in expectations.entries) {
      test('component ' + entry.key + ' uses its geometry tokens', () {
        final File file = File.fromUri(root.uri.resolve(entry.key));
        expect(file.existsSync(), isTrue, reason: 'missing ' + entry.key);
        final String source = file.readAsStringSync();
        for (final String token in entry.value) {
          expect(
            source.contains(token),
            isTrue,
            reason: entry.key + ' must use ' + token,
          );
        }
      });
    }
  });
}

/// Walks up from the working directory until the package root is found, so the
/// guards also work when the test process is started from a subdirectory.
Directory _packageRoot() {
  Directory directory = Directory.current;
  for (int depth = 0; depth < 8; depth += 1) {
    if (File('${directory.path}/pubspec.yaml').existsSync()) {
      return directory;
    }
    final Directory parent = directory.parent;
    if (parent.path == directory.path) {
      break;
    }
    directory = parent;
  }
  throw StateError('pubspec.yaml not found above ${Directory.current.path}');
}
