import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

const SystemUiOverlayStyle _hostStyle = SystemUiOverlayStyle(
  statusBarColor: Color(0xFF102030),
  statusBarIconBrightness: Brightness.dark,
  systemNavigationBarColor: Color(0xFF203040),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
      return null;
    });
    SystemChrome.setSystemUIOverlayStyle(_hostStyle);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('scope draws transparent bars with scheme-matched icons', (tester) async {
    final RhineColors colors = RhineColors.resolve(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        home: RhineSystemUiScope(colors: colors, child: const SizedBox.expand()),
      ),
    );

    final SystemUiOverlayStyle? style = SystemChrome.latestStyle;
    expect(style, isNotNull);
    expect(style!.statusBarColor, Colors.transparent);
    expect(style.systemNavigationBarColor, Colors.transparent);
    expect(style.statusBarIconBrightness, Brightness.light);
    expect(style.systemNavigationBarIconBrightness, Brightness.light);
    expect(style.systemStatusBarContrastEnforced, isFalse);
    expect(style.systemNavigationBarContrastEnforced, isFalse);
    expect(style.systemNavigationBarDividerColor, Colors.transparent);
  });

  testWidgets('scope restores the host overlay style when it unmounts', (tester) async {
    final RhineColors colors = RhineColors.resolve(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        home: RhineSystemUiScope(colors: colors, child: const SizedBox.expand()),
      ),
    );
    expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.light);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.expand()));

    expect(SystemChrome.latestStyle?.statusBarColor, const Color(0xFF102030));
    expect(SystemChrome.latestStyle?.systemNavigationBarColor, const Color(0xFF203040));
    expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.dark);
  });

  testWidgets('light scheme keeps dark icons and never paints a scrim', (tester) async {
    final RhineColors colors = RhineColors.resolve(Brightness.light);
    await tester.pumpWidget(
      MaterialApp(
        home: RhineSystemUiScope(colors: colors, child: const SizedBox.expand()),
      ),
    );
    expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.dark);
    expect(SystemChrome.latestStyle?.statusBarBrightness, Brightness.light);
    expect(SystemChrome.latestStyle?.statusBarColor, Colors.transparent);
  });

  testWidgets('annotated region carries the same style for desktop hosts', (tester) async {
    final RhineColors colors = RhineColors.resolve(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        home: RhineSystemUiRegion(
          colors: colors,
          child: const SizedBox.expand(),
        ),
      ),
    );
    final AnnotatedRegion<SystemUiOverlayStyle> region = tester.widget(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
    );
    expect(region.value.statusBarIconBrightness, Brightness.light);
    expect(region.value.statusBarColor, Colors.transparent);
  });
}
