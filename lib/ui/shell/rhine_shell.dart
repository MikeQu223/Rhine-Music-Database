import 'package:flutter/material.dart';

import '../core/components/rhine_components.dart';
import '../core/responsive/rhine_responsive.dart';
import '../core/tokens/rhine_tokens.dart';
import 'rhine_modal_layer.dart';
import 'rhine_shell_controller.dart';

/// Builds the content of one shell section.
///
/// The shell keeps one instance per section alive inside an [IndexedStack], so
/// a pane may hold its own scroll position, text fields and animations without
/// losing them when another section is selected or the window rotates.
typedef RhineShellPaneBuilder = Widget Function(BuildContext context, int index);

/// Exposes the shell controller and the resolved layout to the panes built by
/// [RhineShell].
///
/// Panes use this to read or write rotation-preserving state (scroll position,
/// draft text, selected tab, the modal stack) without threading a controller
/// through every widget constructor. The scope rebuilds when the layout class
/// changes or when the shell switches to a different controller instance.
class RhineShellScope extends InheritedWidget {
  const RhineShellScope({
    super.key,
    required this.controller,
    required this.layout,
    required super.child,
  });

  /// Navigation, modal and editable state owned by the shell.
  final RhineShellController controller;

  /// Layout resolved from the surrounding [MediaQuery] for this frame.
  final RhineLayout layout;

  /// Scope of the nearest [RhineShell], or null when there is none.
  ///
  /// Pane builders receive a context below this scope, so they may look it up
  /// directly inside the builder function.
  static RhineShellScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<RhineShellScope>();
  }

  /// Scope of the nearest [RhineShell]. Throws in debug when used outside one.
  static RhineShellScope of(BuildContext context) {
    final RhineShellScope? scope = maybeOf(context);
    assert(scope != null, 'RhineShellScope.of() called with a context outside a RhineShell.');
    return scope!;
  }

  @override
  bool updateShouldNotify(RhineShellScope oldWidget) {
    return !identical(oldWidget.controller, controller) || oldWidget.layout != layout;
  }
}

/// Responsive M2 application shell: top bar, section navigation, the section
/// panes, an optional player bar and the modal layer.
///
/// Layout contract (matches [RhineMetrics]):
/// * compact portrait renders one column: top bar, section pane, navigation,
///   player bar. The pane height equals [RhineMetrics.resultViewportHeight]
///   because the navigation contributes height below the pane.
/// * landscape phones and tablets render two panes: the navigation and the
///   section list on the leading side at [RhineLayout.splitFraction] of the
///   width, the stage (detail) on the trailing side. The stage uses the full
///   body height, which is exactly [RhineMetrics.resultViewportHeight].
/// * while the software keyboard is open in landscape, [RhineMetrics
///   .immersiveKeyboard] hides the top bar, the navigation and the player bar so
///   the focused field and the list keep the viewport.
///
/// State contract: pass a [RhineShellController] to keep selection, scroll
/// offsets, drafts, tab selection and open modals across a rotation; without
/// one the shell creates and owns a controller for its own lifetime.
class RhineShell extends StatefulWidget {
  const RhineShell({
    super.key,
    required this.sections,
    required this.indexBuilder,
    this.stageBuilder,
    this.controller,
    this.libraryName = 'RHINE ARCHIVE',
    this.totalLabel = '',
    this.topBarTrailing,
    this.playerBar,
    this.onBack,
  }) : assert(sections.length > 0, 'RhineShell needs at least one section');

  /// Destinations rendered by [RhineNavBar], in section order.
  final List<RhineDestination> sections;

  /// Builds the index pane of a section.
  final RhineShellPaneBuilder indexBuilder;

  /// Builds the stage (detail) pane of a section. When null the shell shows a
  /// [RhineEmptyState] that explains how to pick content.
  final RhineShellPaneBuilder? stageBuilder;

  /// External state owner. When null the shell creates and disposes its own.
  final RhineShellController? controller;

  final String libraryName;
  final String totalLabel;
  final Widget? topBarTrailing;

  /// Rendered below the body on portrait phones and in the body column on
  /// tablets and landscape phones. The bar draws its own bottom safe area.
  final Widget? playerBar;

  /// Consulted when back is pressed and no modal is open. When null the shell
  /// lets the enclosing route handle the pop.
  final VoidCallback? onBack;

  @override
  State<RhineShell> createState() => _RhineShellState();
}

class _RhineShellState extends State<RhineShell> {
  late RhineShellController _controller;
  Size? _lastSize;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? RhineShellController();
    _controller.attachSectionCount(widget.sections.length);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Size size = MediaQuery.sizeOf(context);
    final Size? previous = _lastSize;
    _lastSize = size;
    if (previous == null || previous == size) {
      return;
    }
    // A rotation happened: remember where every section was and re-apply the
    // offsets once the new viewports have been laid out.
    _controller.invalidateLayout();
    _scheduleScrollRestore(attempt: 0);
  }

  /// Attempts allowed for one geometry change (rotation or split change).
  static const int _maxScrollRestoreAttempts = 3;

  /// Re-applies the remembered offsets once the new viewports exist.
  ///
  /// A single post-frame callback is not always enough: the first frame after
  /// a rotation can still report zero extents for a list that has not been
  /// measured yet, and [RhineShellController.restoreScrollOffsets] leaves such
  /// offsets pending rather than clamping them to zero. Retrying a bounded
  /// number of frames makes the restore reliable without animating anything,
  /// so the retry is invisible to the user.
  void _scheduleScrollRestore({required int attempt}) {
    final WidgetsBinding binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((Duration _) {
      if (!mounted) {
        return;
      }
      _controller.restoreScrollOffsets();
      if (!_controller.pendingScrollRestore) {
        return;
      }
      if (attempt + 1 < _maxScrollRestoreAttempts) {
        _scheduleScrollRestore(attempt: attempt + 1);
      } else {
        // Out of budget: stop pretending a restore is still coming, otherwise
        // a list that never lays out would keep a stale offset armed forever.
        _controller.cancelScrollRestore();
      }
    });
    // A post-frame callback does not schedule a frame by itself. Without this
    // the retry chain only advances while something else animates, which is
    // exactly when it is not needed.
    binding.ensureVisualUpdate();
  }

  @override
  void didUpdateWidget(covariant RhineShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      // Only dispose the controller this state created itself.
      if (oldWidget.controller == null) {
        _controller.dispose();
      }
      _controller = widget.controller ?? RhineShellController();
      _lastSize = null;
    }
    _controller.attachSectionCount(widget.sections.length);
  }

  @override
  void dispose() {
    if (widget.controller == null) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? child) => _buildFrame(context),
    );
  }

  Widget _buildFrame(BuildContext context) {
    final RhineColors colors = context.rhineColors;
    final RhineLayout layout = context.rhineLayout;
    final RhineMetrics metrics = context.rhineMetrics;
    final bool immersive = metrics.immersiveKeyboard;

    final Widget header = immersive
        ? const SizedBox.shrink()
        : Material(
            color: colors.canvas,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: colors.rule, width: RhineBorders.hairline),
                ),
              ),
              child: RhineTopBar(
                libraryName: widget.libraryName,
                totalLabel: widget.totalLabel,
                trailing: widget.topBarTrailing,
              ),
            ),
          );

    final Widget body = layout.twoPane
        ? _buildTwoPane(context, layout, colors)
        : _buildSinglePane(context, metrics);

    final Widget? playerBar = widget.playerBar;

    // The modal layer sits outside the safe area so its barrier also covers the
    // status and gesture areas; the sheet itself applies the bottom inset.
    return RhineShellScope(
      controller: _controller,
      layout: layout,
      child: RhineMediaQuery(
        child: RhineSystemUiScope(
          colors: colors,
          child: PopScope<Object?>(
            canPop: !_controller.canHandleBack && widget.onBack == null,
            onPopInvokedWithResult: _handlePopInvoked,
            child: Scaffold(
              backgroundColor: colors.canvas,
              resizeToAvoidBottomInset: true,
              body: Stack(
                children: <Widget>[
                  Positioned.fill(
                    child: SafeArea(
                      top: true,
                      bottom: false,
                      left: true,
                      right: true,
                      child: PageStorage(
                        bucket: _controller.pageBucket,
                        child: Column(
                          children: <Widget>[
                            header,
                            Expanded(child: body),
                            if (!immersive && playerBar != null) playerBar,
                          ],
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    key: const Key('rhine-shell-modal-layer'),
                    // The shell owns the IME for its overlays: this Scaffold
                    // resizes its body above the keyboard already, so the
                    // bottom inset is cleared before the modal layer sees it.
                    // Without this the sheet would lift a second time and
                    // leave a keyboard-height gap. RhineModalLayer itself stays
                    // host-agnostic.
                    child: MediaQuery.removeViewInsets(
                      context: context,
                      removeBottom: true,
                      child: RhineModalLayer(controller: _controller),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _handlePopInvoked(bool didPop, Object? result) {
    if (didPop) {
      return;
    }
    if (_controller.handleBack()) {
      return;
    }
    widget.onBack?.call();
  }

  Widget _buildSinglePane(BuildContext context, RhineMetrics metrics) {
    return Column(
      children: <Widget>[
        Expanded(child: _buildIndexStack(context)),
        if (!metrics.immersiveKeyboard) _buildNavBar(),
      ],
    );
  }

  Widget _buildTwoPane(BuildContext context, RhineLayout layout, RhineColors colors) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double available = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final double indexWidth = available * layout.splitFraction;
        return Row(
          children: <Widget>[
            SizedBox(
              key: const Key('rhine-shell-index-pane'),
              width: indexWidth,
              child: Column(
                children: <Widget>[
                  Expanded(child: _buildIndexStack(context)),
                  if (!context.rhineMetrics.immersiveKeyboard) _buildNavBar(),
                ],
              ),
            ),
            Container(width: RhineBorders.hairline, color: colors.rule),
            Expanded(
              key: const Key('rhine-shell-stage-pane'),
              child: ColoredBox(
                color: colors.surface,
                child: _buildStageStack(context),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildNavBar() {
    return RhineNavBar(
      destinations: widget.sections,
      selectedIndex: _controller.selectedIndex,
      onSelected: _handleSectionSelected,
    );
  }

  void _handleSectionSelected(int index) {
    if (index == _controller.selectedIndex) {
      // Re-tapping the active destination is the usual "back to the top"
      // affordance of a tab bar.
      _controller.scrollToTop(index, animate: !context.rhineReduceMotion);
      return;
    }
    _controller.select(index);
  }

  Widget _buildIndexStack(BuildContext context) {
    return IndexedStack(
      index: _controller.selectedIndex,
      sizing: StackFit.expand,
      children: <Widget>[
        for (int index = 0; index < widget.sections.length; index += 1)
          KeyedSubtree(
            key: PageStorageKey<String>('rhine-index-$index'),
            child: Builder(
              // Hand the pane a context below [RhineShellScope] instead of the
              // shell's own context, so panes can look the scope up directly.
              builder: (BuildContext paneContext) => widget.indexBuilder(paneContext, index),
            ),
          ),
      ],
    );
  }

  Widget _buildStageStack(BuildContext context) {
    final RhineShellPaneBuilder? stageBuilder = widget.stageBuilder;
    if (stageBuilder == null) {
      final RhineDestination section = widget.sections[_controller.selectedIndex];
      return RhineEmptyState(
        title: section.label,
        message: '从左侧索引选择内容，详情会显示在这里。',
        icon: section.icon,
      );
    }
    return IndexedStack(
      index: _controller.selectedIndex,
      sizing: StackFit.expand,
      children: <Widget>[
        for (int index = 0; index < widget.sections.length; index += 1)
          KeyedSubtree(
            key: PageStorageKey<String>('rhine-stage-$index'),
            child: Builder(
              builder: (BuildContext paneContext) => stageBuilder(paneContext, index),
            ),
          ),
      ],
    );
  }
}
