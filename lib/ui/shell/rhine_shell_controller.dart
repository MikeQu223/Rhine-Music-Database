import 'package:flutter/material.dart';

import '../core/components/rhine_modal_sheet.dart';

/// Presentation-independent description of one entry in the shell modal stack.
///
/// The entry only carries data: the shell owns the barrier, the animation, the
/// focus scope and the back-button policy, so every modal in the app behaves
/// the same no matter which screen opened it.
@immutable
class RhineModalEntry {
  const RhineModalEntry({
    required this.id,
    required this.builder,
    this.title,
    this.subtitle,
    this.actions = const <Widget>[],
    this.presentation,
    this.dismissible = true,
    this.backDismissible,
    this.onDismissed,
  });

  /// Stable identity used by [RhineShellController.closeModal] and by the
  /// modal layer's [ValueKey]. Re-opening an id that is already on the stack is
  /// allowed and produces a second, independent entry.
  final String id;

  /// Builds the modal body below the title. The builder runs inside the sheet
  /// scroll view, so it should not add its own scrolling viewport.
  final WidgetBuilder builder;

  final String? title;
  final String? subtitle;
  final List<Widget> actions;

  /// Overrides the layout-driven default (sheet on portrait phones, dialog on
  /// landscape phones and tablets).
  final RhineModalPresentation? presentation;

  /// Whether tapping the scrim dismisses this entry.
  final bool dismissible;

  /// Whether the system back gesture dismisses this entry. Defaults to
  /// [dismissible]; pass `false` for entries that must be answered explicitly.
  final bool? backDismissible;

  /// Called once after this entry leaves the stack, whatever closed it.
  final VoidCallback? onDismissed;

  /// Back-button policy for this entry.
  bool get dismissibleByBack => backDismissible ?? dismissible;

  RhineModalEntry copyWith({
    String? id,
    WidgetBuilder? builder,
    String? title,
    String? subtitle,
    List<Widget>? actions,
    RhineModalPresentation? presentation,
    bool? dismissible,
    bool? backDismissible,
    VoidCallback? onDismissed,
  }) {
    return RhineModalEntry(
      id: id ?? this.id,
      builder: builder ?? this.builder,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      actions: actions ?? this.actions,
      presentation: presentation ?? this.presentation,
      dismissible: dismissible ?? this.dismissible,
      backDismissible: backDismissible ?? this.backDismissible,
      onDismissed: onDismissed ?? this.onDismissed,
    );
  }
}

/// Shell navigation, modal stack and editable state that must survive a
/// rotation or a chrome rebuild.
///
/// The controller deliberately lives outside the widget tree: a configuration
/// change replaces constraints and layout, but the same controller instance
/// keeps the selected section, the open modal stack, scroll positions, per
/// section tab selection and in-progress text.
///
/// Notification contract: methods that change user-visible state notify their
/// listeners. [attachSectionCount] is the single exception because the shell
/// calls it from [State.initState] / [State.didUpdateWidget], i.e. while the
/// owning build is still in flight; rebuilding there would mark an ancestor
/// dirty during build. The clamped selection is picked up by the build that is
/// already running.
class RhineShellController extends ChangeNotifier {
  RhineShellController({
    int initialIndex = 0,
    Iterable<RhineModalEntry> initialModals = const <RhineModalEntry>[],
    int? sectionCount,
  })  : assert(initialIndex >= 0, 'initialIndex must not be negative'),
        assert(sectionCount == null || sectionCount >= 0, 'sectionCount must not be negative'),
        _sectionCount = sectionCount,
        _modals = List<RhineModalEntry>.of(initialModals) {
    final int? count = sectionCount;
    _selectedIndex = count != null && count > 0 && initialIndex >= count ? count - 1 : initialIndex;
  }

  int _selectedIndex = 0;
  int? _sectionCount;
  final List<RhineModalEntry> _modals;

  /// Page storage shared by every pane of the shell. Scroll offsets and other
  /// [PageStorageKey] state stay reachable across a rotation because the bucket
  /// belongs to the controller, not to the widget tree.
  final PageStorageBucket pageBucket = PageStorageBucket();

  final Map<int, ScrollController> _scrollControllers = <int, ScrollController>{};
  final Map<int, double> _scrollOffsets = <int, double>{};
  final Map<String, TextEditingController> _drafts = <String, TextEditingController>{};
  final Map<int, int> _tabIndexes = <int, int>{};

  final Set<int> _pendingRestore = <int>{};
  bool _restoring = false;
  bool _disposed = false;

  /// Currently selected section index.
  int get selectedIndex => _selectedIndex;

  /// Number of sections the shell last rendered, when it is known.
  int? get sectionCount => _sectionCount;

  int get modalDepth => _modals.length;

  bool get hasModal => _modals.isNotEmpty;

  RhineModalEntry? get topModal => _modals.isEmpty ? null : _modals.last;

  /// Snapshot of the modal stack, oldest first.
  List<RhineModalEntry> get modals => List<RhineModalEntry>.unmodifiable(_modals);

  /// Back presses the shell can still consume: one per open modal.
  bool get canHandleBack => _modals.isNotEmpty;

  /// True while [restoreScrollOffsets] still has sections it could not apply.
  ///
  /// The shell retries the restore for a bounded number of frames after a
  /// rotation: the first frame can still report a zero
  /// [ScrollPosition.maxScrollExtent] for a list that has not been laid out
  /// yet, and dropping that frame would silently lose the user's position.
  ///
  /// Pending state is tracked per section, so one list that is not laid out
  /// (or is temporarily shorter than its saved offset) cannot starve the
  /// others, and any user scroll or [scrollToTop] for a section abandons its
  /// pending restore immediately.
  bool get pendingScrollRestore => _pendingRestore.isNotEmpty;

  /// Drops every pending restore, e.g. when the shell gives up after its
  /// bounded retry budget. Restored offsets already applied stay applied.
  void cancelScrollRestore() {
    _pendingRestore.clear();
  }

  /// Scroll controller scoped to one section, created on first use.
  ///
  /// The instance is stable for the whole lifetime of the controller: an
  /// orientation change reattaches the same [ScrollController] to the new
  /// viewport and [restoreScrollOffsets] re-applies the position, so no
  /// attached position is ever disposed early and nothing leaks.
  ScrollController scrollControllerFor(int index) {
    return _scrollControllers.putIfAbsent(index, () {
      final ScrollController controller = ScrollController(
        initialScrollOffset: _scrollOffsets[index] ?? 0.0,
      );
      controller.addListener(() {
        if (_disposed || _restoring) {
          return;
        }
        if (controller.positions.length != 1) {
          return;
        }
        final ScrollPosition position = controller.position;
        if (!position.hasPixels) {
          return;
        }
        _scrollOffsets[index] = position.pixels;
        // The user owns this list again: a late restore must not yank it back.
        _pendingRestore.remove(index);
      });
      return controller;
    });
  }

  /// Last known offset of a section, or `null` when it was never scrolled.
  double? scrollOffsetFor(int index) => _scrollOffsets[index];

  /// Remembers every live scroll offset and arms [restoreScrollOffsets] for the
  /// frame that follows a geometry change. Call from
  /// [State.didChangeDependencies] when the window size changed.
  void invalidateLayout() {
    if (_disposed) {
      return;
    }
    for (final MapEntry<int, ScrollController> entry in _scrollControllers.entries) {
      final ScrollController controller = entry.value;
      if (controller.positions.length != 1) {
        continue;
      }
      final ScrollPosition position = controller.position;
      if (!position.hasPixels) {
        continue;
      }
      // While a restore is still pending the live pixels may already be
      // clamped to a shorter list, so the saved offset stays authoritative.
      if (!_pendingRestore.contains(entry.key)) {
        _scrollOffsets[entry.key] = position.pixels;
      }
    }
    _pendingRestore
      ..clear()
      ..addAll(
        _scrollOffsets.entries
            .where((MapEntry<int, double> entry) => entry.value > 0.0)
            .map((MapEntry<int, double> entry) => entry.key),
      );
  }

  /// Re-applies the remembered offsets to the reattached scroll positions.
  ///
  /// Call from a post-frame callback after [invalidateLayout] so the new
  /// viewports have been laid out and their [ScrollPosition.maxScrollExtent] is
  /// final. Offsets that no longer fit (shorter content) stay pending instead
  /// of being clamped away; a later call can still restore them.
  void restoreScrollOffsets() {
    if (_disposed || _pendingRestore.isEmpty) {
      return;
    }
    _restoring = true;
    try {
      for (final int index in List<int>.of(_pendingRestore)) {
        final double? saved = _scrollOffsets[index];
        final ScrollController? controller = _scrollControllers[index];
        if (saved == null || saved <= 0.0 || controller == null) {
          _pendingRestore.remove(index);
          continue;
        }
        if (controller.positions.length != 1) {
          continue;
        }
        final ScrollPosition position = controller.position;
        if (!position.hasPixels || !position.hasContentDimensions) {
          continue;
        }
        if (position.maxScrollExtent + 0.5 < saved) {
          continue;
        }
        _pendingRestore.remove(index);
        if ((position.pixels - saved).abs() <= 0.5) {
          continue;
        }
        controller.jumpTo(saved);
      }
    } finally {
      _restoring = false;
    }
  }

  /// Animates (or jumps) the section list back to its start.
  ///
  /// The shell calls this when the already selected destination is tapped
  /// again, which is the usual "scroll to top" affordance of a tab bar.
  Future<void> scrollToTop(int index, {bool animate = true}) async {
    // An explicit scroll-to-top wins over a restore that is still in flight.
    _pendingRestore.remove(index);
    final ScrollController? controller = _scrollControllers[index];
    if (controller == null || controller.positions.length != 1) {
      return;
    }
    final ScrollPosition position = controller.position;
    if (!position.hasPixels || position.pixels <= 0.0) {
      return;
    }
    if (!animate) {
      controller.jumpTo(0.0);
      return;
    }
    await controller.animateTo(
      0.0,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  /// Draft controller scoped to a field id, created on first use. The text
  /// survives rotation because the controller itself is never recreated.
  ///
  /// Drafts are released by [dispose]. Use [draftText] to read a draft without
  /// forcing a field to exist.
  TextEditingController draftController(String id, {String initialText = ''}) {
    return _drafts.putIfAbsent(id, () => TextEditingController(text: initialText));
  }

  /// Current text of a draft, or an empty string when no such draft exists.
  String draftText(String id) => _drafts[id]?.text ?? '';

  /// Selected tab of a section, so a tab strip keeps its selection when the
  /// shell rebuilds or rotates.
  int tabIndexFor(int section) => _tabIndexes[section] ?? 0;

  /// Records the selected tab of a section.
  void selectTab(int section, int index) {
    if (_disposed || index < 0) {
      return;
    }
    if (tabIndexFor(section) == index) {
      return;
    }
    _tabIndexes[section] = index;
    _notify();
  }

  /// Informs the controller how many sections the shell currently renders.
  ///
  /// Called while the shell mounts or updates, therefore it never notifies.
  void attachSectionCount(int count) {
    final int next = count < 0 ? 0 : count;
    _sectionCount = next;
    if (next > 0 && _selectedIndex >= next) {
      _selectedIndex = next - 1;
    }
  }

  /// Selects a section. Ignores negative or out-of-range indexes and re-taps.
  void select(int index) {
    if (_disposed || index < 0) {
      return;
    }
    final int? count = _sectionCount;
    if (count != null && count > 0 && index >= count) {
      return;
    }
    if (index == _selectedIndex) {
      return;
    }
    _selectedIndex = index;
    _notify();
  }

  /// Pushes a modal on top of the stack.
  void openModal(RhineModalEntry entry) {
    if (_disposed) {
      return;
    }
    _modals.add(entry);
    _notify();
  }

  /// Closes the most recent modal. Returns false when the stack is empty.
  bool closeTopModal() {
    if (_disposed || _modals.isEmpty) {
      return false;
    }
    final RhineModalEntry entry = _modals.removeLast();
    _notify();
    entry.onDismissed?.call();
    return true;
  }

  /// Closes the newest modal with the given [id]. Returns false when the id is
  /// not on the stack.
  bool closeModal(String id) {
    if (_disposed) {
      return false;
    }
    final int index = _modals.lastIndexWhere((RhineModalEntry entry) => entry.id == id);
    if (index < 0) {
      return false;
    }
    final RhineModalEntry entry = _modals.removeAt(index);
    _notify();
    entry.onDismissed?.call();
    return true;
  }

  /// Removes every modal, newest first, calling each `onDismissed`.
  void closeAllModals() {
    if (_disposed || _modals.isEmpty) {
      return;
    }
    final List<RhineModalEntry> removed = List<RhineModalEntry>.of(_modals.reversed);
    _modals.clear();
    _notify();
    for (final RhineModalEntry entry in removed) {
      entry.onDismissed?.call();
    }
  }

  /// Back-button policy: close one modal, honouring [RhineModalEntry.dismissibleByBack].
  ///
  /// Returns true when the gesture was consumed. A modal that must not be
  /// dismissed by back still consumes the press, so the app never exits from
  /// under an open sheet.
  bool handleBack() {
    if (_disposed) {
      return false;
    }
    final RhineModalEntry? entry = topModal;
    if (entry == null) {
      return false;
    }
    if (!entry.dismissibleByBack) {
      return true;
    }
    closeTopModal();
    return true;
  }

  void _notify() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final ScrollController controller in _scrollControllers.values) {
      controller.dispose();
    }
    _scrollControllers.clear();
    for (final TextEditingController controller in _drafts.values) {
      controller.dispose();
    }
    _drafts.clear();
    _modals.clear();
    _tabIndexes.clear();
    super.dispose();
  }
}
