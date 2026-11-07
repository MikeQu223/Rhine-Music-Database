import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

import 'rhine_test_sizes.dart';

/// Pumps [child] at an exact logical surface size with the resolved Rhine
/// theme, bypassing the host window so goldens are deterministic.
Future<void> rhinePumpSurface(
  WidgetTester tester, {
  required RhineTestSurface surface,
  required Brightness brightness,
  required Widget child,
  TextScaler textScaler = TextScaler.noScaling,
  EdgeInsets viewInsets = EdgeInsets.zero,
  bool wrapInScaffold = true,
}) async {
  tester.view.physicalSize = surface.size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final RhineLayout layout = RhineLayout.fromSize(
    surface.size,
    viewInsets: viewInsets,
  );
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: RhineTheme.data(brightness: brightness, layout: layout),
      home: MediaQuery(
        data: MediaQueryData(
          size: surface.size,
          textScaler: textScaler,
          viewInsets: viewInsets,
        ),
        child: wrapInScaffold ? Scaffold(body: child) : child,
      ),
    ),
  );
  await tester.pump();
}

/// Pumps an arbitrary subtree inside a MediaQuery with explicit data.
Future<void> rhinePumpInMediaQuery(
  WidgetTester tester, {
  required MediaQueryData data,
  required Widget child,
}) async {
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(data: data, child: child),
    ),
  );
}
