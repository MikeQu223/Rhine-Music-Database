import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

const Widget _child = SizedBox(key: Key('transition-child'), width: 10, height: 10);

Widget _buildTransitionHost({
  required bool disableAnimations,
  required void Function(Widget result) capture,
}) {
  return MaterialApp(
    home: Builder(
      builder: (BuildContext context) {
        return MediaQuery(
          data: MediaQueryData(disableAnimations: disableAnimations),
          child: Builder(
            builder: (BuildContext inner) {
              final Widget result = rhinePageTransition(
                inner,
                const AlwaysStoppedAnimation<double>(1),
                const AlwaysStoppedAnimation<double>(0),
                _child,
              );
              capture(result);
              return result;
            },
          ),
        );
      },
    ),
  );
}

void main() {
  test('builder exposes the page motion contract', () {
    const RhinePageTransitionsBuilder builder = RhinePageTransitionsBuilder();
    expect(builder.transitionDuration, const Duration(milliseconds: 280));
    expect(builder.reverseTransitionDuration, const Duration(milliseconds: 220));
    expect(RhinePageTransitionsBuilder.forwardDuration, const Duration(milliseconds: 280));
    expect(RhinePageTransitionsBuilder.reverseDuration, const Duration(milliseconds: 220));
  });

  testWidgets('reduced motion returns the child untouched', (WidgetTester tester) async {
    late Widget result;
    await tester.pumpWidget(
      _buildTransitionHost(
        disableAnimations: true,
        capture: (Widget value) {
          result = value;
        },
      ),
    );
    expect(result, same(_child));
    expect(find.byType(SlideTransition), findsNothing);
    expect(find.byKey(const Key('transition-child')), findsOneWidget);
  });

  testWidgets('default motion wraps the child in a slide and fade', (WidgetTester tester) async {
    late Widget result;
    await tester.pumpWidget(
      _buildTransitionHost(
        disableAnimations: false,
        capture: (Widget value) {
          result = value;
        },
      ),
    );
    expect(result, isA<SlideTransition>());
    expect(find.byType(FadeTransition), findsWidgets);
    expect(find.byKey(const Key('transition-child')), findsOneWidget);
  });

  testWidgets('RhinePageRoute uses the shared durations', (WidgetTester tester) async {
    final RhinePageRoute<void> route = RhinePageRoute<void>(
      builder: (BuildContext context) => const SizedBox.shrink(),
    );
    expect(route.transitionDuration, const Duration(milliseconds: 280));
    expect(route.reverseTransitionDuration, const Duration(milliseconds: 220));
    expect(route.opaque, isTrue);
    expect(route.barrierDismissible, isFalse);
  });

  testWidgets('RhineSheetRoute is a non-opaque sheet route', (WidgetTester tester) async {
    final RhineSheetRoute<void> route = RhineSheetRoute<void>(
      builder: (BuildContext context) => const SizedBox.shrink(),
    );
    expect(route.opaque, isFalse);
    expect(route.barrierDismissible, isTrue);
    expect(route.sheetColor, isNull);
    expect(route.transitionDuration, const Duration(milliseconds: 280));
  });
}
