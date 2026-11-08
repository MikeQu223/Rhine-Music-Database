import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/legal/rhine_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void resetLicenseState() {
    // LicenseRegistry.reset is @visibleForTesting; this test file is the
    // allowed caller. The library helper only resets its own flag.
    resetRhineLicenseRegistrationForTest();
    LicenseRegistry.reset();
  }

  setUp(resetLicenseState);
  tearDown(resetLicenseState);

  test('declared documents are unique and complete', () {
    final paths =
        rhineLicenseDocuments.map((document) => document.assetPath).toList();

    expect(paths, hasLength(10));
    expect(paths.toSet(), hasLength(paths.length));
    for (final path in paths) {
      expect(path, startsWith('assets/legal/'));
    }
    expect(
      paths,
      containsAll(<String>[
        'assets/legal/LICENSE-rhine-music-database.txt',
        'assets/legal/LICENSE-nodejs-mobile.txt',
        'assets/legal/LICENSE-yes-play-music.txt',
        'assets/legal/LICENSE-netease-cloud-music-api-enhanced.txt',
        'assets/legal/LICENSE-qq-music-api.txt',
        'assets/legal/ATTRIBUTION-qq-music-api.md',
        'assets/legal/LICENSE-kugou-music-api.txt',
        'assets/legal/LICENSE-lyrics-kit.txt',
        'assets/legal/LICENSE-noto-sans-symbols-2.txt',
        'assets/legal/STATUS-3d-engine.txt',
      ]),
    );
  });

  test('every declared license asset loads as non-empty text', () async {
    for (final document in rhineLicenseDocuments) {
      final text = await rootBundle.loadString(document.assetPath);
      expect(text.trim(), isNotEmpty, reason: document.assetPath);
    }
  });

  test('registration is idempotent and yields one entry per document',
      () async {
    var loads = 0;

    Future<String> load(String path) async {
      loads += 1;
      return 'license text for $path';
    }

    registerRhineLicenses(loadText: load);
    registerRhineLicenses(loadText: load);

    final entries = await LicenseRegistry.licenses.toList();

    expect(loads, rhineLicenseDocuments.length);
    expect(entries, hasLength(rhineLicenseDocuments.length));
    expect(
      entries.first.packages,
      contains(rhineLicenseDocuments.first.packageName),
    );
    expect(entries.first.paragraphs, isNotEmpty);
  });

  test('unreadable asset yields an explicit error entry', () async {
    registerRhineLicenses(
      loadText: (String path) async => throw StateError('missing $path'),
    );

    final entries = await LicenseRegistry.licenses.toList();

    expect(entries, hasLength(rhineLicenseDocuments.length));
    expect(entries.first.paragraphs, isNotEmpty);
    expect(
      entries.first.paragraphs.first.text,
      contains('无法读取许可证文本'),
    );
  });

  testWidgets('RhineLicensePage renders the Material license page',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RhineLicensePage(
          loadText: (String path) async => 'license text for $path',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(LicensePage), findsOneWidget);
    expect(find.text('Licenses'), findsOneWidget);
  });
}
