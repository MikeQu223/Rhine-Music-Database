import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

void main() {
  group('RhineMedia.sanitize', () {
    test('keeps in-range text scaling untouched', () {
      final MediaQueryData data = MediaQueryData(
        textScaler: TextScaler.linear(1.3),
      );
      expect(RhineMedia.sanitize(data).textScaler.scale(1), 1.3);
    });

    test('clamps text scaling to .8 - 2.0', () {
      expect(
        RhineMedia.sanitize(MediaQueryData(textScaler: TextScaler.linear(2.4)))
            .textScaler
            .scale(1),
        2.0,
      );
      expect(
        RhineMedia.sanitize(MediaQueryData(textScaler: TextScaler.linear(0.5)))
            .textScaler
            .scale(1),
        0.8,
      );
      expect(
        RhineMedia.sanitize(
          MediaQueryData(textScaler: TextScaler.linear(0.5)),
          minTextScale: 0.9,
        ).textScaler.scale(1),
        0.9,
      );
    });

    test('removes negative system insets', () {
      final MediaQueryData data = MediaQueryData(
        padding: const EdgeInsets.only(left: -6, top: -2),
        viewPadding: const EdgeInsets.only(right: -3),
        viewInsets: const EdgeInsets.only(bottom: -4),
        systemGestureInsets: const EdgeInsets.only(bottom: -8),
      );
      final MediaQueryData sanitized = RhineMedia.sanitize(data);
      expect(sanitized.padding, EdgeInsets.zero);
      expect(sanitized.viewPadding, EdgeInsets.zero);
      expect(sanitized.viewInsets, EdgeInsets.zero);
      expect(sanitized.systemGestureInsets, EdgeInsets.zero);
    });

    test('keeps positive insets unchanged', () {
      final MediaQueryData data = MediaQueryData(
        padding: const EdgeInsets.only(top: 24, bottom: 16),
        viewInsets: const EdgeInsets.only(bottom: 240),
      );
      final MediaQueryData sanitized = RhineMedia.sanitize(data);
      expect(sanitized.padding, const EdgeInsets.only(top: 24, bottom: 16));
      expect(sanitized.viewInsets, const EdgeInsets.only(bottom: 240));
    });
  });

  group('RhineMediaQuery', () {
    testWidgets('sanitizes the nearest MediaQuery for descendants', (WidgetTester tester) async {
      late double captured;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(3.0)),
            child: RhineMediaQuery(
              child: Builder(
                builder: (BuildContext context) {
                  captured = MediaQuery.textScalerOf(context).scale(1);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      expect(captured, 2.0);
    });

    testWidgets('honours custom bounds', (WidgetTester tester) async {
      late double captured;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: RhineMediaQuery(
              minTextScale: 1.0,
              maxTextScale: 1.2,
              child: Builder(
                builder: (BuildContext context) {
                  captured = MediaQuery.textScalerOf(context).scale(1);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      expect(captured, 1.2);
    });
  });

  group('RhineMedia context helpers', () {
    testWidgets('read scale, keyboard, motion and shortest side', (WidgetTester tester) async {
      late double scale;
      late double inset;
      late bool keyboard;
      late bool reduceMotion;
      late double shortest;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData(
              size: const Size(400, 300),
              textScaler: TextScaler.linear(1.5),
              viewInsets: const EdgeInsets.only(bottom: 120),
              disableAnimations: true,
            ),
            child: Builder(
              builder: (BuildContext context) {
                scale = RhineMedia.textScale(context);
                inset = RhineMedia.keyboardInset(context);
                keyboard = RhineMedia.hasKeyboard(context);
                reduceMotion = RhineMedia.reduceMotion(context);
                shortest = RhineMedia.shortestSide(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(scale, 1.5);
      expect(inset, 120);
      expect(keyboard, isTrue);
      expect(reduceMotion, isTrue);
      expect(shortest, 300);
    });
  });

  group('RhineSystemUi', () {
    test('light scheme uses dark icons on transparent bars', () {
      final RhineSystemUiStyle style = RhineSystemUi.styleFor(RhineColors.light);
      expect(style.statusBarColor, Colors.transparent);
      expect(style.navigationBarColor, Colors.transparent);
      expect(style.statusBarIconBrightness, Brightness.dark);
      expect(style.statusBarBrightness, Brightness.light);
      expect(style.navigationBarIconBrightness, Brightness.dark);
      expect(style.navigationBarDividerColor, Colors.transparent);
      expect(style.systemStatusBarContrastEnforced, isFalse);
      expect(style.systemNavigationBarContrastEnforced, isFalse);

      final SystemUiOverlayStyle overlay = style.toOverlayStyle();
      expect(overlay.statusBarColor, Colors.transparent);
      expect(overlay.systemNavigationBarColor, Colors.transparent);
      expect(overlay.systemStatusBarContrastEnforced, isFalse);
      expect(overlay.statusBarIconBrightness, Brightness.dark);
    });

    test('dark scheme flips icon brightness', () {
      final RhineSystemUiStyle style = RhineSystemUi.styleFor(RhineColors.dark);
      expect(style.statusBarIconBrightness, Brightness.light);
      expect(style.statusBarBrightness, Brightness.dark);
      expect(style.navigationBarIconBrightness, Brightness.light);
    });

    testWidgets('scope publishes the overlay style for its subtree', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: RhineSystemUiScope(
            colors: RhineColors.dark,
            edgeToEdge: false,
            child: const Scaffold(body: Text('shell')),
          ),
        ),
      );
      final Finder finder = find.descendant(
        of: find.byType(RhineSystemUiScope),
        matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
      );
      expect(finder, findsOneWidget);
      final AnnotatedRegion<SystemUiOverlayStyle> region = tester.widget(finder);
      expect(region.value.statusBarIconBrightness, Brightness.light);
      expect(region.value.systemNavigationBarColor, Colors.transparent);
    });
  });
}
