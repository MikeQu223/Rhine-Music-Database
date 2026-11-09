/// 普通播放条（非歌词页）的 seek 与紧凑布局契约：进度条在提供 onSeek 时变成
/// 标准 Slider（48dp 命中区、0..1、可禁用），禁用时吞掉点击以免被外层
/// “打开歌词”手势误判；紧凑竖屏仍暴露上一首/播放暂停/下一首。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/ui/core/components/rhine_icon_button.dart';
import 'package:rhine_music_database/ui/core/components/rhine_player_bar.dart';
import 'package:rhine_music_database/ui/core/components/rhine_progress.dart';
import 'package:rhine_music_database/ui/core/rhine_core.dart';

import '../support/rhine_test_pump.dart';
import '../support/rhine_test_sizes.dart';

void main() {
  testWidgets('不带 onSeek 的进度条保持 display-only', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneCompact,
      brightness: Brightness.light,
      child: const Center(
        child: SizedBox(
          width: 240,
          child: RhineProgress(value: 0.5, semanticLabel: '播放进度'),
        ),
      ),
    );

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byType(Slider), findsNothing);
  });

  testWidgets('onSeek 提供标准 Slider：48dp 命中区、0..1 比例', (WidgetTester tester) async {
    final List<double> seeks = <double>[];
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneCompact,
      brightness: Brightness.light,
      child: Center(
        child: SizedBox(
          width: 240,
          child: RhineProgress(
            value: 0.25,
            semanticLabel: '播放进度',
            onSeek: seeks.add,
          ),
        ),
      ),
    );

    final Finder sliderFinder = find.byType(Slider);
    final Slider slider = tester.widget<Slider>(sliderFinder);
    expect(slider.value, 0.25);
    expect(slider.onChanged, isNotNull);
    // Slider.label 会被 _RenderSlider 写入 semantics label，是 Slider 唯一的
    // 无障碍名称入口，因此不依赖外层 MergeSemantics。
    expect(slider.label, '播放进度');
    expect(tester.getSize(sliderFinder).height, RhineSizes.minTouchTarget);

    await tester.tapAt(tester.getCenter(sliderFinder));
    await tester.pump();

    expect(seeks, isNotEmpty);
    expect(seeks.last, inInclusiveRange(0.0, 1.0));
    expect(seeks.last, closeTo(0.5, 0.15));
  });

  testWidgets('进度条点击 seek 时不会触发外层打开歌词', (WidgetTester tester) async {
    int lyricsTaps = 0;
    final List<double> seeks = <double>[];
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneCompact,
      brightness: Brightness.light,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => lyricsTaps += 1,
        child: Center(
          child: SizedBox(
            width: 240,
            child: RhineProgress(value: 0.2, onSeek: seeks.add),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(Slider));
    await tester.pump();

    expect(seeks, isNotEmpty);
    expect(lyricsTaps, 0);
  });

  testWidgets('时长未知时 Slider 禁用且吞掉外层点击', (WidgetTester tester) async {
    int lyricsTaps = 0;
    final List<double> seeks = <double>[];
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneCompact,
      brightness: Brightness.light,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => lyricsTaps += 1,
        child: Center(
          child: SizedBox(
            width: 240,
            child: RhineProgress(value: null, onSeek: seeks.add),
          ),
        ),
      ),
    );

    final Slider slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, 0.0);
    expect(slider.onChanged, isNull);

    await tester.tap(find.byType(Slider));
    await tester.pump();

    expect(seeks, isEmpty);
    expect(lyricsTaps, 0);
  });

  testWidgets('seekEnabled=false 时即使有进度也禁用并吞掉外层点击', (WidgetTester tester) async {
    int lyricsTaps = 0;
    final List<double> seeks = <double>[];
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneCompact,
      brightness: Brightness.light,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => lyricsTaps += 1,
        child: Center(
          child: SizedBox(
            width: 240,
            child: RhineProgress(
              value: 0.4,
              onSeek: seeks.add,
              seekEnabled: false,
            ),
          ),
        ),
      ),
    );

    expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);

    await tester.tap(find.byType(Slider));
    await tester.pump();

    expect(seeks, isEmpty);
    expect(lyricsTaps, 0);
  });

  testWidgets('紧凑竖屏 320/360/411 都暴露上一首/播放暂停/下一首与 seek', (WidgetTester tester) async {
    for (final RhineTestSurface surface in <RhineTestSurface>[
      rhineSurfacePhoneSmall,
      rhineSurfacePhoneCompact,
      rhineSurfacePhoneTall,
    ]) {
      await rhinePumpSurface(
        tester,
        surface: surface,
        brightness: Brightness.light,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            RhinePlayerBar(
              title: '夜航',
              artist: 'Aibeto',
              progress: 0.4,
              positionLabel: '01:02',
              durationLabel: '03:04',
              onPlayPause: () {},
              onNext: () {},
              onPrevious: () {},
              onSeek: (_) {},
            ),
          ],
        ),
      );

      expect(find.byIcon(Icons.skip_previous_rounded), findsOneWidget, reason: surface.label);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget, reason: surface.label);
      expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget, reason: surface.label);
      expect(find.byType(Slider), findsOneWidget, reason: surface.label);
      expect(find.byType(RhineIconButton), findsNWidgets(3), reason: surface.label);
      for (int index = 0; index < 3; index += 1) {
        final Size size = tester.getSize(find.byType(RhineIconButton).at(index));
        expect(size.width, greaterThanOrEqualTo(RhineSizes.minTouchTarget), reason: surface.label);
        expect(size.height, greaterThanOrEqualTo(RhineSizes.minTouchTarget), reason: surface.label);
      }
      expect(
        tester.getSize(find.byType(RhinePlayerBar)).height,
        greaterThanOrEqualTo(RhineSizes.playerBarCompact),
        reason: surface.label,
      );
      expect(tester.takeException(), isNull, reason: surface.label);
    }
  });

  testWidgets('紧凑竖屏 320 宽 200% 字号不横向溢出', (WidgetTester tester) async {
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.dark,
      textScaler: const TextScaler.linear(2),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: <Widget>[
          RhinePlayerBar(
            title: '很长的曲目标题用于验证省略号截断',
            artist: '很长的艺术家名称',
            progress: 0.4,
            positionLabel: '01:02',
            durationLabel: '03:04',
            onPlayPause: () {},
            onNext: () {},
            onPrevious: () {},
            onSeek: (_) {},
          ),
        ],
      ),
    );

    expect(find.byType(Slider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('紧凑竖屏标题仍可打开歌词，进度条不误触', (WidgetTester tester) async {
    int lyricsTaps = 0;
    await rhinePumpSurface(
      tester,
      surface: rhineSurfacePhoneSmall,
      brightness: Brightness.light,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: <Widget>[
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => lyricsTaps += 1,
            child: RhinePlayerBar(
              title: '夜航',
              artist: 'Aibeto',
              progress: 0.4,
              onPlayPause: () {},
              onNext: () {},
              onPrevious: () {},
              onSeek: (_) {},
            ),
          ),
        ],
      ),
    );

    await tester.tap(find.text('夜航'));
    await tester.pump();
    expect(lyricsTaps, 1);

    await tester.tap(find.byType(Slider));
    await tester.pump();
    expect(lyricsTaps, 1);
    expect(tester.takeException(), isNull);
  });
}
