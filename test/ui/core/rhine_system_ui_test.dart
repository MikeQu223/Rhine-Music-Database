import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          calls.add(call);
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  bool sawEdgeToEdge() {
    return calls.any(
      (MethodCall call) =>
          call.method == 'SystemChrome.setEnabledSystemUIMode' &&
          call.arguments == 'SystemUiMode.edgeToEdge',
    );
  }

  bool sawOverlayStyle() {
    return calls.any(
      (MethodCall call) =>
          call.method == 'SystemChrome.setSystemUIOverlayStyle',
    );
  }

  /// The innermost declared style wins, and `find.byType` walks the tree in
  /// depth-first order, so the last region is the one the engine samples.
  SystemUiOverlayStyle declaredStyle(WidgetTester tester) {
    final List<AnnotatedRegion<SystemUiOverlayStyle>> regions = tester
        .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        )
        .toList();
    expect(regions, isNotEmpty);
    return regions.last.value;
  }

  testWidgets('scope declares transparent bars with scheme-matched icons',
      (WidgetTester tester) async {
    final RhineColors colors = RhineColors.resolve(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        home: RhineSystemUiScope(colors: colors, child: const SizedBox.expand()),
      ),
    );
    await tester.pump();

    final SystemUiOverlayStyle style = declaredStyle(tester);
    expect(style.statusBarColor, Colors.transparent);
    expect(style.systemNavigationBarColor, Colors.transparent);
    expect(style.statusBarIconBrightness, Brightness.light);
    expect(style.systemNavigationBarIconBrightness, Brightness.light);
    expect(style.systemNavigationBarDividerColor, Colors.transparent);
    expect(style.systemStatusBarContrastEnforced, isFalse);
    expect(style.systemNavigationBarContrastEnforced, isFalse);
    expect(sawEdgeToEdge(), isTrue);
    expect(sawOverlayStyle(), isTrue);
  });

  testWidgets('light scheme keeps dark icons and never paints a scrim',
      (WidgetTester tester) async {
    final RhineColors colors = RhineColors.resolve(Brightness.light);
    await tester.pumpWidget(
      MaterialApp(
        home: RhineSystemUiScope(colors: colors, child: const SizedBox.expand()),
      ),
    );

    final SystemUiOverlayStyle style = declaredStyle(tester);
    expect(style.statusBarIconBrightness, Brightness.dark);
    expect(style.statusBarBrightness, Brightness.light);
    expect(style.statusBarColor, Colors.transparent);
    expect(style.systemNavigationBarContrastEnforced, isFalse);
  });

  testWidgets('nested scope declares its style and the outer region wins again',
      (WidgetTester tester) async {
    final RhineColors light = RhineColors.resolve(Brightness.light);
    final RhineColors dark = RhineColors.resolve(Brightness.dark);

    Widget build({required bool withInner}) {
      return MaterialApp(
        home: RhineSystemUiScope(
          colors: light,
          child: withInner
              ? RhineSystemUiScope(colors: dark, child: const SizedBox.expand())
              : const SizedBox.expand(),
        ),
      );
    }

    await tester.pumpWidget(build(withInner: true));
    expect(declaredStyle(tester).statusBarIconBrightness, Brightness.light);

    // Leaving the tree drops the inner annotation; the enclosing region is
    // authoritative again without any imperative restore call.
    await tester.pumpWidget(build(withInner: false));
    expect(declaredStyle(tester).statusBarIconBrightness, Brightness.dark);
  });

  testWidgets(
    'scope requests edge-to-edge again when the flag is enabled later',
    (WidgetTester tester) async {
    final RhineColors colors = RhineColors.resolve(Brightness.dark);
    Widget build({required bool edgeToEdge}) {
      return MaterialApp(
        home: RhineSystemUiScope(
          colors: colors,
          edgeToEdge: edgeToEdge,
          child: const SizedBox.expand(),
        ),
      );
    }

    await tester.pumpWidget(build(edgeToEdge: false));
    calls.clear();

    await tester.pumpWidget(build(edgeToEdge: true));
    await tester.pump();

    expect(sawEdgeToEdge(), isTrue);
  });

  testWidgets('annotated region carries the same style for desktop hosts',
      (WidgetTester tester) async {
    final RhineColors colors = RhineColors.resolve(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        home: RhineSystemUiRegion(colors: colors, child: const SizedBox.expand()),
      ),
    );

    final AnnotatedRegion<SystemUiOverlayStyle> region = tester.widget(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
    );
    expect(region.value.statusBarIconBrightness, Brightness.light);
    expect(region.value.statusBarColor, Colors.transparent);
  });
}
