import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/responsive/rhine_responsive.dart';
import 'package:rhine_music_database/ui/shell/rhine_keyboard_auto_scroll.dart';
import 'package:rhine_music_database/ui/shell/rhine_shell.dart';
import 'package:rhine_music_database/ui/shell/rhine_shell_controller.dart';

const Size _window = Size(360, 800);

Widget _build({
  required ScrollController controller,
  required double inset,
  FocusNode? revealFocus,
  bool disableAnimations = false,
  int leadingRows = 24,
  int trailingRows = 12,
}) {
  // No Scaffold here on purpose: a Scaffold removes the bottom view inset
  // from the MediaQuery its body sees, which would make the widget blind to
  // the keyboard. The shell path is covered separately below.
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        size: _window,
        viewInsets: EdgeInsets.only(bottom: inset),
        disableAnimations: disableAnimations,
      ),
      child: SizedBox.expand(
        // 真实壳层里 Scaffold 会按 viewInsets 缩短滚动视口；测试必须复现
        // 这一点，否则分帧增长时每帧的 reveal 目标不变，旧实现也能通过。
        child: Padding(
          padding: EdgeInsets.only(bottom: inset),
          child: RhineKeyboardAutoScroll(
            controller: controller,
            child: SingleChildScrollView(
              controller: controller,
              child: Column(
                children: <Widget>[
                  for (int i = 0; i < leadingRows; i += 1)
                    SizedBox(height: 60, child: Text('row $i')),
                  if (revealFocus != null)
                    SizedBox(
                      height: 60,
                      child: Focus(
                        focusNode: revealFocus,
                        child: const Text('focused field', key: ValueKey<String>('focused-field')),
                      ),
                    ),
                  for (int i = 0; i < trailingRows; i += 1)
                    SizedBox(height: 60, child: Text('tail $i')),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void _useWindow(WidgetTester tester) {
  tester.view.physicalSize = _window;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('reveals the focused field when the keyboard grows', (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    final FocusNode revealFocus = FocusNode();
    addTearDown(revealFocus.dispose);

    await tester.pumpWidget(_build(controller: controller, inset: 0, revealFocus: revealFocus));
    // The target sits at 24 * 60 = 1440 dp, far below the 800 dp window.
    expect(tester.getRect(find.byKey(const ValueKey<String>('focused-field'))).top, greaterThan(_window.height));

    revealFocus.requestFocus();
    await tester.pump();
    expect(revealFocus.hasFocus, isTrue);

    await tester.pumpWidget(_build(controller: controller, inset: 300, revealFocus: revealFocus));
    await tester.pumpAndSettle();

    final Rect field = tester.getRect(find.byKey(const ValueKey<String>('focused-field')));
    final Rect viewport = tester.getRect(find.byType(SingleChildScrollView));
    expect(field.top, greaterThanOrEqualTo(viewport.top - 0.5));
    expect(field.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
    expect(controller.offset, greaterThan(0.0));
  });

  testWidgets('falls back to the end of the list when nothing is focused', (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(_build(controller: controller, inset: 0));
    await tester.pumpWidget(_build(controller: controller, inset: 300));
    await tester.pumpAndSettle();

    expect(controller.hasClients, isTrue);
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1.0));
  });

  testWidgets('closing the keyboard keeps the current offset', (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    final FocusNode revealFocus = FocusNode();
    addTearDown(revealFocus.dispose);

    await tester.pumpWidget(_build(controller: controller, inset: 0, revealFocus: revealFocus));
    revealFocus.requestFocus();
    await tester.pump();
    await tester.pumpWidget(_build(controller: controller, inset: 300, revealFocus: revealFocus));
    await tester.pumpAndSettle();

    final double revealed = controller.offset;
    expect(revealed, greaterThan(0.0));

    await tester.pumpWidget(_build(controller: controller, inset: 0, revealFocus: revealFocus));
    await tester.pumpAndSettle();

    expect(controller.offset, closeTo(revealed, 1.0));
  });

  testWidgets('inside a shell the inset comes from the scope, not the Scaffold body',
      (WidgetTester tester) async {
    _useWindow(tester);
    final RhineShellController shell = RhineShellController();
    addTearDown(shell.dispose);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    Widget build({required double shellInset}) {
      return MaterialApp(
        home: MediaQuery(
          // This is what the body of a Scaffold sees: no bottom inset left.
          data: const MediaQueryData(size: _window),
          child: RhineShellScope(
            controller: shell,
            layout: RhineLayout.fromSize(
              _window,
              viewInsets: EdgeInsets.only(bottom: shellInset),
            ),
            child: Scaffold(
              body: RhineKeyboardAutoScroll(
                controller: controller,
                child: ListView.builder(
                  controller: controller,
                  itemCount: 40,
                  itemBuilder: (BuildContext context, int index) =>
                      SizedBox(height: 60, child: Text('row $index')),
                ),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build(shellInset: 0));
    expect(controller.hasClients, isTrue);

    await tester.pumpWidget(build(shellInset: 300));
    await tester.pumpAndSettle();

    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });

  testWidgets('a new controller keeps the inset bookkeeping', (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController first = ScrollController();
    addTearDown(first.dispose);
    final ScrollController second = ScrollController();
    addTearDown(second.dispose);

    await tester.pumpWidget(_build(controller: first, inset: 0));
    await tester.pumpWidget(_build(controller: second, inset: 0));
    await tester.pumpWidget(_build(controller: second, inset: 300));
    await tester.pumpAndSettle();

    expect(first.hasClients, isFalse);
    expect(second.offset, closeTo(second.position.maxScrollExtent, 1.0));
  });

  testWidgets('swapping the controller while the keyboard is open does not scroll',
      (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController first = ScrollController();
    addTearDown(first.dispose);
    final ScrollController second = ScrollController();
    addTearDown(second.dispose);

    await tester.pumpWidget(_build(controller: first, inset: 300));
    await tester.pumpAndSettle();
    expect(first.offset, greaterThan(0.0));
    final double before = first.offset;

    // Same inset, new controller: the subtree is reused, so the same
    // ScrollPosition (and offset) is retained. Re-syncing must not treat the
    // already open keyboard as a growth and scroll again.
    await tester.pumpWidget(_build(controller: second, inset: 300));
    await tester.pumpAndSettle();
    expect(second.offset, closeTo(before, 0.5));

    await tester.pumpWidget(_build(controller: second, inset: 600));
    await tester.pumpAndSettle();
    expect(second.offset, closeTo(second.position.maxScrollExtent, 1.0));
  });

  testWidgets('frame-by-frame growth keeps the focused field visible',
      (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    final FocusNode revealFocus = FocusNode();
    addTearDown(revealFocus.dispose);

    await tester.pumpWidget(
      _build(controller: controller, inset: 0, revealFocus: revealFocus),
    );
    revealFocus.requestFocus();
    await tester.pump();

    for (final double inset in <double>[40, 120, 200, 300]) {
      await tester.pumpWidget(
        _build(
          controller: controller,
          inset: inset,
          revealFocus: revealFocus,
        ),
      );
    }
    await tester.pumpAndSettle();

    final Rect field =
        tester.getRect(find.byKey(const ValueKey<String>('focused-field')));
    final Rect viewport = tester.getRect(find.byType(SingleChildScrollView));
    expect(field.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
  });

  testWidgets('reopening the keyboard after a close reveals again',
      (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    final FocusNode revealFocus = FocusNode();
    addTearDown(revealFocus.dispose);

    await tester.pumpWidget(
      _build(controller: controller, inset: 0, revealFocus: revealFocus),
    );
    revealFocus.requestFocus();
    await tester.pump();

    await tester.pumpWidget(
      _build(controller: controller, inset: 300, revealFocus: revealFocus),
    );
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0.0));

    // Close, then simulate the reader scrolling back to the top.
    await tester.pumpWidget(
      _build(controller: controller, inset: 0, revealFocus: revealFocus),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(0.0);

    // A second opening must re-arm the reveal instead of being swallowed by
    // the baseline recorded when the keyboard closed.
    await tester.pumpWidget(
      _build(controller: controller, inset: 300, revealFocus: revealFocus),
    );
    await tester.pumpAndSettle();

    final Rect field =
        tester.getRect(find.byKey(const ValueKey<String>('focused-field')));
    final Rect viewport = tester.getRect(find.byType(SingleChildScrollView));
    expect(controller.offset, greaterThan(0.0));
    expect(field.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
  });

  testWidgets('growth of 8 dp is noise, 9 dp reveals once', (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(_build(controller: controller, inset: 0));
    await tester.pumpWidget(_build(controller: controller, inset: 8));
    await tester.pumpAndSettle();
    expect(controller.offset, 0.0);

    await tester.pumpWidget(_build(controller: controller, inset: 17));
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1.0));
  });

  testWidgets('reduce motion jumps instead of animating', (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(_build(controller: controller, inset: 0, disableAnimations: true));
    await tester.pumpWidget(_build(controller: controller, inset: 300, disableAnimations: true));
    // One pump runs the post-frame reveal; the jump must already be complete.
    await tester.pump();
    expect(controller.offset, controller.position.maxScrollExtent);
  });

  testWidgets('a focused text field is left to the framework caret reveal',
      (WidgetTester tester) async {
    _useWindow(tester);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    final FocusNode fieldFocus = FocusNode();
    addTearDown(fieldFocus.dispose);

    Widget build({required double inset}) {
      return MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: _window,
            viewInsets: EdgeInsets.only(bottom: inset),
          ),
          child: RhineKeyboardAutoScroll(
            controller: controller,
            child: ListView.builder(
              controller: controller,
              itemCount: 30,
              itemBuilder: (BuildContext context, int index) => SizedBox(
                height: 60,
                child: index == 10
                    ? TextField(
                        focusNode: fieldFocus,
                        decoration: const InputDecoration(hintText: '搜索'),
                      )
                    : Text('row $index'),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build(inset: 0));
    fieldFocus.requestFocus();
    await tester.pump();
    expect(fieldFocus.hasFocus, isTrue);

    await tester.pumpWidget(build(inset: 300));
    await tester.pumpAndSettle();

    // The framework owns the caret; the helper must not add a second scroll.
    expect(controller.offset, 0.0);
  });
}
