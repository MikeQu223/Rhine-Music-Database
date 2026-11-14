// RUNTIME-97 atom F1 — cross-file contract for the live setScene transport.
//
// The three files below must agree on one payload; each of them can be correct
// in isolation while the pair is broken, which is exactly the failure this test
// exists to catch. Written only: this worktree forbids dart/flutter/gradle and
// no device is attached, so RED/GREEN are both unexecuted here.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/scene_preview.dart';

const String _dartPath = 'lib/basic/scene_preview.dart';
const String _kotlinPath =
    'android/app/src/main/kotlin/rhine/music/database/basic/BasicSceneView.kt';
const String _rendererPath = 'web/basic_preview/renderer.js';

String _read(String path) => File(path).readAsStringSync();

String _stripKotlinComments(String text) {
  final String noBlocks = text.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  return noBlocks.replaceAll(RegExp(r'//[^\n]*'), '');
}

String _stripJsComments(String text) {
  final String noBlocks = text.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  return noBlocks.replaceAll(RegExp(r'(^|[^:])//[^\n]*'), r'$1');
}

String _jsBlock(String source, String marker) {
  final int at = source.indexOf(marker);
  expect(at, greaterThanOrEqualTo(0), reason: 'missing renderer marker: $marker');
  final int start = source.indexOf('{', at);
  expect(start, greaterThanOrEqualTo(0), reason: 'no block after: $marker');
  int depth = 0;
  for (int index = start; index < source.length; index++) {
    final String ch = source[index];
    if (ch == '{') depth++;
    if (ch == '}') {
      depth--;
      if (depth == 0) return source.substring(start, index + 1);
    }
  }
  return source.substring(start);
}

void main() {
  final String dart = _read(_dartPath);
  final String kotlin = _stripKotlinComments(_read(_kotlinPath));
  final String js = _stripJsComments(_read(_rendererPath));

  group('channel and method names agree across the three files', () {
    test('one channel name, one view type', () {
      expect(basicSceneChannel, 'rhine.music.database/basic_scene');
      expect(
        kotlin.contains('const val CHANNEL = "rhine.music.database/basic_scene"'),
        isTrue,
      );
      expect(dart.contains("const String basicSceneChannel ="),
          isTrue);
      expect(basicSceneViewType, 'rhine/basic_scene');
    });

    test('Dart sends setScene and Kotlin answers it', () {
      expect(dart.contains("invokeMethod<void>('setScene'"), isTrue);
      expect(kotlin.contains('"setScene" -> {'), isTrue);
      // An unhandled method would fall through Kotlin's else branch and come
      // back as a MissingPluginException instead of a silent success.
      expect(kotlin.contains('result.notImplemented()'), isTrue);
    });

    test('the payload keys are the ones the renderer consumes', () {
      for (final String key in <String>['viewId', 'theme', 'mode']) {
        expect(dart.contains("'$key'"), isTrue, reason: 'Dart never sends $key');
        expect(kotlin.contains('"$key"'), isTrue, reason: 'Kotlin never reads $key');
      }
      final String bridge = _jsBlock(js, 'setScene: function (next) {');
      expect(bridge.contains('next.theme'), isTrue);
      expect(bridge.contains('next.mode'), isTrue);
      // viewId is transport-only: the page has one scene and must not trust it.
      expect(bridge.contains('next.viewId'), isFalse);
    });
  });

  group('mode vocabulary is identical everywhere', () {
    test('all three spellings exist in Dart, Kotlin and the renderer', () {
      expect(basicSceneArchiveMode, 'archive');
      expect(basicSceneDetailMode, 'detail');
      // Boot is a real Qt mode (Qt/src/NativeScene.cpp:165-198) and the phase
      // the HUD actually mounts at (lib/basic/basic_models.dart:348), so it
      // has to be spellable on all three sides of the bridge.
      expect(basicSceneBootMode, 'boot');
      expect(kotlin.contains('const val MODE_ARCHIVE = "archive"'), isTrue);
      expect(kotlin.contains('const val MODE_DETAIL = "detail"'), isTrue);
      expect(kotlin.contains('const val MODE_BOOT = "boot"'), isTrue);
      final String setMode = _jsBlock(js, 'setMode: function (mode) {');
      expect(setMode.contains('resolveSceneMode(mode)'), isTrue);
      final String setScene = _jsBlock(js, 'setScene: function (next) {');
      expect(setScene.contains('resolveSceneMode(next.mode)'), isTrue);
      // One resolver owns the page-side vocabulary, so a fourth spelling
      // cannot enter through a single entry point and be ignored elsewhere.
      final String resolver = _jsBlock(js, 'function resolveSceneMode(value) {');
      expect(resolver.contains("value === 'boot'"), isTrue);
      expect(resolver.contains("value === 'archive'"), isTrue);
      expect(resolver.contains("value === 'detail'"), isTrue);
      expect(resolver.contains('return null;'), isTrue);
    });

    test('an unknown mode degrades to the archive framing, never to boot', () {
      final String normalize =
          _blockOf(kotlin, 'fun normalizeMode(value: Any?): String =');
      expect(normalize.contains('MODE_BOOT -> MODE_BOOT'), isTrue);
      expect(normalize.contains('MODE_DETAIL -> MODE_DETAIL'), isTrue);
      expect(normalize.contains('else -> MODE_ARCHIVE'), isTrue);
      // The fallback is the archive page (Qt/src/NativeApplication.cpp:56 ->
      // NativeScene.cpp:188), never the boot framing: a malformed string must
      // not silently enable boot, which is what this atom exists to fix.
      expect(normalize.contains('else -> MODE_BOOT'), isFalse);
      expect(
        BasicSceneCreationParams.fromMap(<Object?, Object?>{'mode': 'loading'}).mode,
        basicSceneArchiveMode,
      );
      expect(
        BasicSceneCreationParams.fromMap(<Object?, Object?>{'mode': 'boot'}).mode,
        basicSceneBootMode,
      );
    });
  });

  group('the initial URL carries what creationParams carry', () {
    test('startUrl emits model, yaw, theme, the detail flag and the mode', () {
      final String startUrl = _blockOf(kotlin, 'fun startUrl(');
      expect(startUrl.contains(r'?model=$model&yaw='), isTrue);
      expect(startUrl.contains('&theme='), isTrue);
      expect(startUrl.contains(r'&detail=$detail'), isTrue);
      expect(startUrl.contains('if (resolved == MODE_DETAIL) 1 else 0'), isTrue);
      // boot and archive both ride at detail 0 (Qt/src/NativeSceneCamera.cpp:101
      // separates them by mode, not by the blend), so the URL has to carry the
      // resolved mode as well or the page cannot tell the two apart.
      expect(startUrl.contains('val resolved = normalizeMode(mode)'), isTrue);
      expect(startUrl.contains(r'&mode=$resolved'), isTrue);
      expect(startUrl.contains('&mode=boot'), isFalse,
          reason: 'the URL must not hard-code the boot framing');
      // The same fields must be the ones the Dart side hands over once.
      final Map<String, Object?> created = const BasicSceneCreationParams(
        songId: 's',
        albumId: 'a',
        theme: 0.4,
        mode: basicSceneDetailMode,
      ).toMap();
      expect(created['theme'], 0.4);
      expect(created['mode'], basicSceneDetailMode);
    });

    test('the page reads detail and mode from the query with archive defaults', () {
      expect(js.contains("query.get('detail')"), isTrue);
      expect(js.contains("finiteNumber(query.get('detail'), 0)"), isTrue);
      expect(js.contains("query.get('mode')"), isTrue);
      expect(js.contains("resolveSceneMode(query.get('mode')) || 'archive'"), isTrue);
      // An absent mode keeps the archive framing; boot is opt-in only.
      expect(js.contains("resolveSceneMode(query.get('mode')) || 'boot'"), isFalse);
    });

    test('the mode is decoded from the creation args before the first load', () {
      final int decodeAt = kotlin.indexOf('private var mode: String =');
      final int loadAt = kotlin.indexOf('webView.loadUrl(BasicSceneAssets.startUrl(');
      expect(decodeAt, greaterThanOrEqualTo(0));
      expect(loadAt, greaterThanOrEqualTo(0));
      expect(loadAt, greaterThan(decodeAt),
          reason: 'the view must know its mode before it builds the initial URL');
      expect(kotlin.contains('BasicSceneAssets.normalizeMode(argsMap["mode"])'), isTrue);
    });
  });

  group('numbers cross the bridge deterministically', () {
    test('Kotlin formats with Locale.US so the JS Number() parse cannot drift', () {
      expect(kotlin.contains('Locale.US'), isTrue);
      expect(kotlin.contains('"%.6f"'), isTrue);
    });

    test('the renderer clamps the theme it receives', () {
      final String setScene = _jsBlock(js, 'setScene: function (next) {');
      expect(setScene.contains('clamp01(value)'), isTrue);
      expect(setScene.contains('Number.isFinite(value)'), isTrue);
    });
  });
}

/// Returns the balanced body that follows [marker]: either the next '{...}'
/// block or, for an expression-bodied declaration, the text up to the next
/// blank line.
String _blockOf(String source, String marker) {
  final int at = source.indexOf(marker);
  expect(at, greaterThanOrEqualTo(0), reason: 'missing marker: $marker');
  final int brace = source.indexOf('{', at);
  final int newline = source.indexOf('\n\n', at);
  if (brace >= 0 && (newline < 0 || brace < newline + 2)) {
    int depth = 0;
    for (int index = brace; index < source.length; index++) {
      final String ch = source[index];
      if (ch == '{') depth++;
      if (ch == '}') {
        depth--;
        if (depth == 0) return source.substring(at, index + 1);
      }
    }
  }
  return source.substring(at, newline < 0 ? source.length : newline);
}
