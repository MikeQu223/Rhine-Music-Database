import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Loads a packaged license text asset.
typedef RhineLicenseTextLoader = Future<String> Function(String assetPath);

/// Display name used by the in-app license page.
const String rhineApplicationName = 'Rhine Music Database';

/// Copyright line for the application itself.
const String rhineApplicationLegalese = 'Copyright (c) 2026 LBEILC';

/// A license document that ships with the application.
@immutable
class RhineLicenseDocument {
  const RhineLicenseDocument({
    required this.packageName,
    required this.assetPath,
  });

  /// Name shown as the package heading in [LicensePage].
  final String packageName;

  /// Flutter asset key for the complete license text.
  final String assetPath;
}

/// Complete text license and attribution set bundled under `assets/legal/`.
///
/// Keep this text list in sync with the text assets in `assets/legal/` and the
/// source audit at
/// `docs/superpowers/reports/2026-11-08-flutter-plugin-source-audit.md`.
///
/// `assets/legal/LICENSE-misans.pdf` is bundled separately as an original
/// binary PDF; it is not a text asset and must not be added to this list,
/// because [loadRhineLicenseAsset] loads text with `rootBundle.loadString`.
const List<RhineLicenseDocument> rhineLicenseDocuments =
    <RhineLicenseDocument>[
  RhineLicenseDocument(
    packageName: rhineApplicationName,
    assetPath: 'assets/legal/LICENSE-rhine-music-database.txt',
  ),
  RhineLicenseDocument(
    packageName: 'Node.js for Mobile Apps 18.20.4',
    assetPath: 'assets/legal/LICENSE-nodejs-mobile.txt',
  ),
  RhineLicenseDocument(
    packageName: 'YesPlayMusic (auth.js/user.js)',
    assetPath: 'assets/legal/LICENSE-yes-play-music.txt',
  ),
  RhineLicenseDocument(
    packageName: '@neteasecloudmusicapienhanced/api 4.41.1',
    assetPath: 'assets/legal/LICENSE-netease-cloud-music-api-enhanced.txt',
  ),
  RhineLicenseDocument(
    packageName: '@yakult-green-tea/qq-music-api 3.3.1',
    assetPath: 'assets/legal/LICENSE-qq-music-api.txt',
  ),
  RhineLicenseDocument(
    packageName: 'QQ Music API attribution',
    assetPath: 'assets/legal/ATTRIBUTION-qq-music-api.md',
  ),
  RhineLicenseDocument(
    packageName: 'KuGouMusicApi 1.6.2',
    assetPath: 'assets/legal/LICENSE-kugou-music-api.txt',
  ),
  RhineLicenseDocument(
    packageName: 'LyricsKit (MPL-2.0)',
    assetPath: 'assets/legal/LICENSE-lyrics-kit.txt',
  ),
  RhineLicenseDocument(
    packageName: 'Noto Sans Symbols 2',
    assetPath: 'assets/legal/LICENSE-noto-sans-symbols-2.txt',
  ),
  RhineLicenseDocument(
    packageName: '3D 引擎（未选型）',
    assetPath: 'assets/legal/STATUS-3d-engine.txt',
  ),
];

/// Loads a license text from the Flutter asset bundle.
Future<String> loadRhineLicenseAsset(String assetPath) {
  return rootBundle.loadString(assetPath);
}

bool _rhineLicensesRegistered = false;

Stream<LicenseEntry> _rhineLicenseEntries(
  RhineLicenseTextLoader loadText,
) async* {
  for (final document in rhineLicenseDocuments) {
    String text;
    try {
      text = await loadText(document.assetPath);
    } on Object catch (error) {
      text = '无法读取许可证文本 ${document.assetPath}：$error';
    }
    yield LicenseEntryWithLineBreaks(
      <String>[document.packageName],
      text,
    );
  }
}

/// Registers every [rhineLicenseDocuments] entry with [LicenseRegistry].
///
/// Idempotent per process. Call once before `runApp`; [RhineLicensePage]
/// also calls it defensively from `initState`. The loader from the first
/// successful call is retained; later calls do not replace it.
void registerRhineLicenses({
  RhineLicenseTextLoader loadText = loadRhineLicenseAsset,
}) {
  if (_rhineLicensesRegistered) {
    return;
  }
  LicenseRegistry.addLicense(() => _rhineLicenseEntries(loadText));
  _rhineLicensesRegistered = true;
}

/// Resets this library's registration flag for an isolated test.
///
/// This helper intentionally does not call [LicenseRegistry.reset]: that API
/// is marked `@visibleForTesting` and library code must not invoke it. Tests
/// should call `LicenseRegistry.reset()` separately to clear Flutter's global
/// collectors.
@visibleForTesting
void resetRhineLicenseRegistrationForTest() {
  _rhineLicensesRegistered = false;
}

/// Scrollable, package-grouped license page for [rhineLicenseDocuments].
///
/// This is a thin wrapper around Material's [LicensePage]. It registers the
/// bundled documents from [initState], so it also works when the host app did
/// not call [registerRhineLicenses] during startup.
class RhineLicensePage extends StatefulWidget {
  const RhineLicensePage({super.key, this.loadText});

  /// Optional loader override for the first registration in this process.
  ///
  /// If [registerRhineLicenses] already ran, its loader wins and this value is
  /// ignored because registration is process-idempotent.
  final RhineLicenseTextLoader? loadText;

  @override
  State<RhineLicensePage> createState() => _RhineLicensePageState();
}

class _RhineLicensePageState extends State<RhineLicensePage> {
  @override
  void initState() {
    super.initState();
    registerRhineLicenses(
      loadText: widget.loadText ?? loadRhineLicenseAsset,
    );
  }

  @override
  Widget build(BuildContext context) {
    return LicensePage(
      applicationName: rhineApplicationName,
      applicationLegalese: rhineApplicationLegalese,
    );
  }
}
