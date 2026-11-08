import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/components/rhine_components.dart';
import 'package:rhine_music_database/ui/core/responsive/rhine_responsive.dart';
import 'package:rhine_music_database/ui/core/tokens/rhine_tokens.dart';
import 'package:rhine_music_database/ui/shell/rhine_modal_layer.dart';
import 'package:rhine_music_database/ui/shell/rhine_shell_controller.dart';

// A phone in both orientations: 800x1200 would be a tablet (shortest side
// >= 600) and tablets always get the dialog presentation.
const Size _portrait = Size(390, 844);
const Size _landscape = Size(844, 390);

RhineModalEntry _entry(
  String id, {
  bool dismissible = true,
  bool? backDismissible,
  String? title = '播放队列',
  String? body,
}) {
  return RhineModalEntry(
    id: id,
    title: title,
    dismissible: dismissible,
    backDismissible: backDismissible,
    builder: (BuildContext context) => Text(body ?? 'body-$id'),
  );
}

Future<void> _pumpLayer(
  WidgetTester tester,
  RhineShellController controller, {
  Size size = _portrait,
  Widget? opener,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final RhineLayout layout = RhineLayout.fromSize(size);
  await tester.pumpWidget(
    MaterialApp(
      theme: RhineTheme.data(brightness: Brightness.light, layout: layout),
      home: MediaQuery(
        data: MediaQueryData(size: size),
        child: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              if (opener != null) Align(alignment: Alignment.topCenter, child: opener),
              Positioned.fill(child: RhineModalLayer(controller: controller)),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// True when the primary focus lives inside the modal sheet.
///
/// The autofocus [Focus] is an ancestor of the sheet, so walking ancestors of
/// the focused node towards the sheet is the only direction that can match.
bool _focusInsideSheet() {
  return FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<RhineModalSheet>() !=
      null;
}

void main() {
  testWidgets('escape closes the top modal only', (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpLayer(tester, controller);
    controller.openModal(_entry('first'));
    controller.openModal(_entry('second'));
    await tester.pumpAndSettle();
    expect(controller.modalDepth, 2);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(controller.modalDepth, 1);
    expect(find.text('body-first'), findsOneWidget);
  });

  testWidgets('escape is consumed but keeps a modal that opts out of back', (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpLayer(tester, controller);
    controller.openModal(_entry('blocking', backDismissible: false));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(controller.modalDepth, 1);
    expect(find.text('body-blocking'), findsOneWidget);
  });

  testWidgets('barrier taps follow the dismissible policy', (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpLayer(tester, controller);
    controller.openModal(_entry('locked', dismissible: false));
    await tester.pumpAndSettle();

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(controller.modalDepth, 1);

    controller.closeAllModals();
    await tester.pumpAndSettle();

    controller.openModal(_entry('open'));
    await tester.pumpAndSettle();

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(controller.modalDepth, 0);
  });

  testWidgets('focus enters the modal and returns to the opener', (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);
    final FocusNode fieldFocus = FocusNode();
    addTearDown(fieldFocus.dispose);

    await _pumpLayer(
      tester,
      controller,
      opener: Padding(
        padding: const EdgeInsets.all(RhineSpacing.xxl),
        child: TextField(focusNode: fieldFocus, decoration: const InputDecoration(hintText: '搜索')),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(fieldFocus.hasFocus, isTrue);

    controller.openModal(_entry('focus'));
    await tester.pumpAndSettle();

    expect(fieldFocus.hasFocus, isFalse);
    expect(_focusInsideSheet(), isTrue);

    controller.closeTopModal();
    await tester.pumpAndSettle();
    await tester.pump();

    expect(fieldFocus.hasFocus, isTrue);
  });

  testWidgets('escape closes the modal even while its text field has focus',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpLayer(tester, controller);
    controller.openModal(
      RhineModalEntry(
        id: 'with-field',
        title: '检索',
        builder: (BuildContext context) => const TextField(
          decoration: InputDecoration(hintText: '搜索资料库'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>() !=
        null, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(controller.modalDepth, 0);
  });

  testWidgets('a stacked modal does not hand focus back to the page',
      (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);
    final FocusNode fieldFocus = FocusNode();
    addTearDown(fieldFocus.dispose);

    await _pumpLayer(
      tester,
      controller,
      opener: Padding(
        padding: const EdgeInsets.all(RhineSpacing.xxl),
        child: TextField(focusNode: fieldFocus),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(fieldFocus.hasFocus, isTrue);

    controller.openModal(_entry('first'));
    await tester.pumpAndSettle();
    controller.openModal(_entry('second'));
    // Settle past the cross-fade so the outgoing first modal is disposed while
    // the second one stays open.
    await tester.pumpAndSettle();

    expect(controller.modalDepth, 2);
    expect(fieldFocus.hasFocus, isFalse);
    expect(_focusInsideSheet(), isTrue);

    controller.closeAllModals();
    await tester.pumpAndSettle();
    expect(controller.modalDepth, 0);
  });

  testWidgets('landscape uses a dialog and portrait a sheet', (WidgetTester tester) async {
    final RhineShellController controller = RhineShellController();
    addTearDown(controller.dispose);

    await _pumpLayer(tester, controller, size: _landscape);
    controller.openModal(_entry('landscape'));
    await tester.pumpAndSettle();

    final Align align = tester.widget<Align>(
      find.ancestor(of: find.byType(RhineModalSheet), matching: find.byType(Align)).first,
    );
    expect(align.alignment, Alignment.center);

    controller.closeAllModals();
    await tester.pumpAndSettle();

    await _pumpLayer(tester, controller);
    controller.openModal(_entry('portrait'));
    await tester.pumpAndSettle();

    final Align sheetAlign = tester.widget<Align>(
      find.ancestor(of: find.byType(RhineModalSheet), matching: find.byType(Align)).first,
    );
    expect(sheetAlign.alignment, Alignment.bottomCenter);
  });
}
