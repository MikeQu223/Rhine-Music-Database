import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 预览入口（lib/basic/basic_app.dart）的启动与命中分发不变量。
///
/// 现场故障是"曲库全空 + 点击没反应"，两处根因都在这个文件的入口语义里：
/// 全 App 从没调用过 controller.boot()；HUD 命中在 default 分支被静默吞掉。
/// BasicApp 需要真实 AssetBundle + MethodChannel，widget 级构图的成本与收益都不划算，
/// 因此这里按源码锁结构不变量（谁调用 boot、有没有门禁、兜底还在不在），
/// 行为断言放在 test/basic/basic_app_test.dart 与 siren_controller 的既有测试里。
void main() {
  late String source;

  setUpAll(() {
    // flutter test 的工作目录是 package 根，相对路径即源码路径。
    source = File('lib/basic/basic_app.dart').readAsStringSync();
  });

  List<String> importLines() => source
      .split('\n')
      .where((String line) => line.trimLeft().startsWith('import '))
      .toList();

  // 去掉整行注释后的源码：注释里合法地提到 consent_gate.dart / consent_page.dart
  // （说明"本入口不再使用该门禁"），结构化断言必须只看真实代码行。
  String codeOnly() => source
      .split('\n')
      .where((String line) => !line.trimLeft().startsWith('//'))
      .join('\n');

  group('preview entry drops the consent gate (U1)', () {
    test('imports neither the gate nor the consent page', () {
      for (final String line in importLines()) {
        expect(line.contains('consent_gate.dart'), isFalse, reason: line);
        expect(line.contains('consent_page.dart'), isFalse, reason: line);
      }
    });

    test('never constructs a gate or a consent page', () {
      final String code = codeOnly();
      expect(code.contains('ConsentPage('), isFalse);
      expect(code.contains('ConsentGate('), isFalse);
      // 入口也不再持有门禁字段（_gate 只出现在说明注释里，已被 codeOnly 去掉）。
      expect(RegExp(r'\b_gate\b').hasMatch(code), isFalse);
    });

    test('goes straight to the business shell', () {
      expect(source.contains('home: _business()'), isTrue);
      expect(source.contains('_entered'), isFalse);
    });
  });

  group('library boots exactly once (U2)', () {
    test('boot is called from one place only, and that place is initState', () {
      final List<RegExpMatch> boots =
          RegExp(r'\.boot\(\)').allMatches(source).toList();
      expect(boots.length, 1);

      // initState 的函数体刚好在 _loadResources 声明前结束：boot 落在两者之间，
      // 就说明它只可能来自 initState（build/dispose 里的 boot 会越界）。
      final int initState = source.indexOf('void initState()');
      final int initStateEnd = source.indexOf('Future<void> _loadResources()');
      expect(initState, greaterThanOrEqualTo(0));
      expect(initStateEnd, greaterThan(initState));
      expect(boots.single.start, greaterThan(initState));
      expect(boots.single.start, lessThan(initStateEnd));
    });

    test('a State field guards the single boot entry', () {
      expect(source.contains('bool _bootStarted = false;'), isTrue);
      expect(source.contains('void _bootController()'), isTrue);
      expect(source.contains('if (_bootStarted)'), isTrue);
      // initState 走守卫入口，不直接 boot，rebuild/热重载都不会二次启动。
      expect(source.contains('_bootController();'), isTrue);
    });

    test('glyph resources load after boot and never gate it', () {
      final int boot = source.indexOf('_bootController();');
      final int glyphs = source.indexOf('unawaited(_loadResources());');
      expect(boot, greaterThanOrEqualTo(0));
      expect(glyphs, greaterThan(boot));
      // _business() 在字形未就绪时只显示进度，曲库状态由 controller 自己推进。
      expect(source.contains("'正在装载字形资源…'"), isTrue);
    });

    test('dispose only tears down what this State created', () {
      expect(source.contains('if (widget.controller == null)'), isTrue);
      expect(source.contains('if (widget.audio == null)'), isTrue);
      expect(source.contains('_controller.dispose();'), isTrue);
    });

    test('glyph resource failures reach a visible state, not a blank HUD', () {
      // load() 不抛异常：缺项走 failures（lib/basic/basic_hud_resources.dart:35-36
      // 要求宿主把缺项写进可见状态），旧实现只看 catch，缺字形时会静默空白。
      expect(source.contains('resources.failures.isNotEmpty'), isTrue);
      expect(source.contains('字形资源缺项'), isTrue);
      expect(source.contains('_resourceError ='), isTrue);
    });
  });

  group('every HUD hit is dispatched or answered (U3)', () {
    test('the fallback answers instead of swallowing the hit', () {
      expect(source.contains('_showNotice(basicActionNotice(action))'), isTrue);
      // 旧实现的静默 default: break 必须彻底消失（只看代码行，不看注释）。
      expect(codeOnly().contains('break;'), isFalse);
    });

    test('search is a real panel wired to controller.setQuery', () {
      expect(source.contains("case 'search':"), isTrue);
      expect(source.contains('_openSearch()'), isTrue);
      expect(source.contains('controller.setQuery(value)'), isTrue);
      expect(source.contains('_searchResults(state)'), isTrue);
    });

    test('the queue panel opens a real overlay and plays real songs', () {
      expect(source.contains("case 'player:open':"), isTrue);
      expect(source.contains('_openQueue()'), isTrue);
      expect(source.contains('_openQueueEntry('), isTrue);
      expect(source.contains('widget.controller.openSong(song)'), isTrue);
    });

    test('copy and lyric-follow reach real platform/controller code', () {
      expect(source.contains('Clipboard.setData('), isTrue);
      expect(source.contains("case 'player:lyrics-follow':"), isTrue);
      expect(source.contains('controller.seekToFraction('), isTrue);
    });

    test('the back key is never a dead key outside detail pages', () {
      // boot 阶段 canPop 必须为 true，否则返回键完全没反应（与"点了没反应"同病）。
      expect(source.contains('state.phase != BasicPhase.detail'), isTrue);
      expect(source.contains('state.phase != BasicPhase.lyrics'), isTrue);
      expect(source.contains('onPopInvokedWithResult:'), isTrue);
    });
  });
}
