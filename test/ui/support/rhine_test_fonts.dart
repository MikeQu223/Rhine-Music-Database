import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:rhine_music_database/ui/core/tokens/rhine_typography.dart';

/// Registers the real offline MiSans pack and the symbol fallback with the test
/// engine. pubspec.yaml does not declare the fonts yet (M0 owns that file),
/// so tests load the repository files directly instead of inventing assets.
Future<void> loadRhineTestFonts() async {
  final FontLoader misans = FontLoader(RhineTypeface.family);
  for (final String asset in RhineTypeface.allAssets) {
    final Uint8List bytes = await File(asset).readAsBytes();
    misans.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
  }
  await misans.load();

  final Uint8List symbolBytes = await File(RhineTypeface.symbolAsset).readAsBytes();
  final FontLoader symbols = FontLoader(RhineTypeface.symbolFamily);
  symbols.addFont(Future<ByteData>.value(ByteData.sublistView(symbolBytes)));
  await symbols.load();
}
