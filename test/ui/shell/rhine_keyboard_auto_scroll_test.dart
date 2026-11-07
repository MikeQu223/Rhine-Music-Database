import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/shell/rhine_keyboard_auto_scroll.dart';

const Size _window = Size(360, 800);

Widget _build({
  required ScrollController controller,
  required double inset,
  FocusNode? revealFocus,
  int leadingRows = 24,
  int trailingRows = 12,
}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(size: _window, viewInsets: EdgeInsets.only(bottom: inset)),
      child: Scaffold(
        body: SizedBox.expand(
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

  testWidgets('a new controller resets the inset bookkeeping', (WidgetTester tester) async {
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
}
