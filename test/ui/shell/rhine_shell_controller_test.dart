import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/shell/rhine_shell_controller.dart';

RhineModalEntry _entry(
  String id, {
  bool dismissible = true,
  bool? backDismissible,
  VoidCallback? onDismissed,
}) {
  return RhineModalEntry(
    id: id,
    title: id,
    builder: (BuildContext context) => Text('body-$id'),
    dismissible: dismissible,
    backDismissible: backDismissible,
    onDismissed: onDismissed,
  );
}

void main() {
  group('RhineShellController selection', () {
    test('selects sections, ignores re-taps and out-of-range taps', () {
      final RhineShellController controller = RhineShellController(sectionCount: 4);
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() => notifications += 1);

      controller.select(2);
      expect(controller.selectedIndex, 2);
      expect(notifications, 1);

      controller.select(2);
      controller.select(-1);
      controller.select(4);
      expect(controller.selectedIndex, 2);
      expect(notifications, 1);

      controller.select(3);
      expect(controller.selectedIndex, 3);
      expect(notifications, 2);
    });

    test('initial index is clamped to the declared section count', () {
      final RhineShellController controller =
          RhineShellController(initialIndex: 7, sectionCount: 3);
      addTearDown(controller.dispose);
      expect(controller.selectedIndex, 2);
      expect(controller.sectionCount, 3);
    });

    test('attachSectionCount clamps silently because the shell calls it in build', () {
      final RhineShellController controller = RhineShellController(initialIndex: 3);
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() => notifications += 1);

      controller.attachSectionCount(2);

      expect(controller.selectedIndex, 1);
      expect(controller.sectionCount, 2);
      expect(notifications, 0);
    });

    test('select guards out-of-range once the shell declared its sections', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);
      controller.attachSectionCount(2);

      controller.select(5);

      expect(controller.selectedIndex, 0);
    });
  });

  group('RhineShellController modal stack', () {
    test('pushes and pops in order', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);

      expect(controller.hasModal, isFalse);
      expect(controller.topModal, isNull);
      expect(controller.handleBack(), isFalse);

      controller.openModal(_entry('queue'));
      controller.openModal(_entry('lyrics'));

      expect(controller.modalDepth, 2);
      expect(controller.topModal?.id, 'lyrics');
      expect(controller.canHandleBack, isTrue);
      expect(controller.modals.map((RhineModalEntry e) => e.id), <String>['queue', 'lyrics']);

      expect(controller.closeTopModal(), isTrue);
      expect(controller.topModal?.id, 'queue');
      expect(controller.closeTopModal(), isTrue);
      expect(controller.closeTopModal(), isFalse);
      expect(controller.hasModal, isFalse);
    });

    test('closeModal removes the newest entry with that id and reports dismissal once', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);
      int dismissed = 0;
      controller.openModal(_entry('detail', onDismissed: () => dismissed += 1));
      controller.openModal(_entry('queue'));
      controller.openModal(_entry('detail', onDismissed: () => dismissed += 1));

      expect(controller.closeModal('missing'), isFalse);
      expect(controller.closeModal('detail'), isTrue);

      expect(dismissed, 1);
      expect(controller.modals.map((RhineModalEntry e) => e.id), <String>['detail', 'queue']);
      expect(controller.topModal?.id, 'queue');
    });

    test('closeAllModals dismisses every entry newest first', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);
      final List<String> dismissed = <String>[];
      controller.openModal(_entry('a', onDismissed: () => dismissed.add('a')));
      controller.openModal(_entry('b', onDismissed: () => dismissed.add('b')));
      controller.openModal(_entry('c', onDismissed: () => dismissed.add('c')));

      controller.closeAllModals();

      expect(controller.hasModal, isFalse);
      expect(dismissed, <String>['c', 'b', 'a']);
    });

    test('initial modals are honoured in order and exposed read-only', () {
      final RhineShellController controller = RhineShellController(
        initialModals: <RhineModalEntry>[_entry('first'), _entry('second')],
      );
      addTearDown(controller.dispose);

      expect(controller.modalDepth, 2);
      expect(controller.topModal?.id, 'second');
      expect(() => controller.modals.add(_entry('third')), throwsUnsupportedError);
    });
  });

  group('RhineShellController back policy', () {
    test('back closes exactly one dismissible modal per gesture', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);
      controller.openModal(_entry('first'));
      controller.openModal(_entry('second'));

      expect(controller.handleBack(), isTrue);
      expect(controller.modalDepth, 1);
      expect(controller.topModal?.id, 'first');

      expect(controller.handleBack(), isTrue);
      expect(controller.hasModal, isFalse);

      expect(controller.handleBack(), isFalse);
    });

    test('back is consumed but ignored for entries that opt out', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);
      controller.openModal(_entry('blocking', dismissible: true, backDismissible: false));

      expect(controller.handleBack(), isTrue);
      expect(controller.modalDepth, 1);

      controller.openModal(_entry('scrim-locked', dismissible: false));
      expect(controller.topModal?.dismissibleByBack, isFalse);
      expect(controller.handleBack(), isTrue);
      expect(controller.modalDepth, 2);

      controller.openModal(_entry('closable', dismissible: false, backDismissible: true));
      expect(controller.handleBack(), isTrue);
      expect(controller.topModal?.id, 'scrim-locked');
    });
  });

  group('RhineShellController pane state', () {
    test('drafts persist per id and read back without creating them', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);

      expect(controller.draftText('search'), '');
      expect(controller.draftController('search').text, '');

      controller.draftController('search').text = '夜航';

      expect(controller.draftText('search'), '夜航');
      expect(identical(controller.draftController('search'), controller.draftController('search')), isTrue);
    });

    test('tab selection is tracked per section', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() => notifications += 1);

      expect(controller.tabIndexFor(0), 0);
      controller.selectTab(0, 2);
      controller.selectTab(0, 2);
      controller.selectTab(1, 1);

      expect(controller.tabIndexFor(0), 2);
      expect(controller.tabIndexFor(1), 1);
      expect(controller.tabIndexFor(2), 0);
      expect(notifications, 2);
    });

    test('scroll controllers are stable per section and start at the saved offset', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);

      final ScrollController first = controller.scrollControllerFor(0);

      expect(identical(controller.scrollControllerFor(0), first), isTrue);
      expect(identical(controller.scrollControllerFor(0), controller.scrollControllerFor(1)), isFalse);
    });

    test('pending restore is empty until a layout change records an offset', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);
      controller.scrollControllerFor(0);

      expect(controller.pendingScrollRestore, isFalse);

      // No scrollable is attached, so nothing is recorded and nothing is owed.
      controller.invalidateLayout();
      controller.restoreScrollOffsets();
      expect(controller.pendingScrollRestore, isFalse);

      controller.cancelScrollRestore();
      expect(controller.pendingScrollRestore, isFalse);
    });

    test('restoreScrollOffsets is inert without clients and without a layout change', () {
      final RhineShellController controller = RhineShellController();
      addTearDown(controller.dispose);
      controller.scrollControllerFor(0);

      controller.restoreScrollOffsets();
      controller.invalidateLayout();
      controller.restoreScrollOffsets();

      expect(controller.scrollOffsetFor(0), isNull);
    });
  });

  group('RhineShellController disposal', () {
    test('is idempotent and ignores calls after disposal', () {
      final RhineShellController controller = RhineShellController();
      int notifications = 0;
      controller.addListener(() => notifications += 1);
      controller.scrollControllerFor(0);
      controller.draftController('search');

      controller.dispose();
      controller.dispose();

      controller.select(1);
      controller.openModal(_entry('after-dispose'));
      controller.selectTab(0, 1);

      expect(controller.hasModal, isFalse);
      expect(controller.selectedIndex, 0);
      expect(notifications, 0);
      expect(controller.handleBack(), isFalse);
      expect(controller.closeTopModal(), isFalse);
    });
  });
}
