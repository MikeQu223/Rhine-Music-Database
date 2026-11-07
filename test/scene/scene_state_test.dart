import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/scene/scene.dart';

void main() {
  group('SceneMoment', () {
    test('六个门禁状态固定且唯一', () {
      expect(SceneMoment.values, hasLength(6));
      expect(
        SceneMoment.values.map((moment) => moment.wireName).toSet(),
        <String>{
          'library-idle',
          'track-change',
          'detail',
          'lyrics',
          'cover-front',
          'cover-back',
        },
      );
      expect(
        SceneMoment.values.map((moment) => moment.label).toList(),
        <String>['资料库静置', '切歌', '进详情', '歌词页', '封面正面', '封面背面'],
      );
      expect(SceneMoment.coverFront.isCover, isTrue);
      expect(SceneMoment.coverBack.isCover, isTrue);
      expect(SceneMoment.libraryIdle.isCover, isFalse);
    });
  });

  group('SceneViewport', () {
    test('横屏、竖屏与 1080 高度归一化 stage 宽度判定与 Qt 口径一致', () {
      const landscape = SceneViewport(width: 1920.0, height: 1080.0);
      expect(landscape, SceneViewport.landscape1920);
      expect(landscape.aspect, closeTo(1920 / 1080, 0.000001));
      expect(landscape.stageWidth, closeTo(1920.0, 0.000001));
      expect(landscape.isPortrait, isFalse);
      expect(landscape.isCompactLandscape, isFalse);
      expect(landscape.isExpandedLandscape, isTrue);

      // Qt 的 m_width 不是 Flutter 逻辑宽度 1000，而是 1080 高度归一化后的 1350。
      const narrowLogical = SceneViewport(width: 1000.0, height: 800.0);
      expect(narrowLogical.stageWidth, closeTo(1350.0, 0.000001));
      expect(narrowLogical.isPortrait, isFalse);
      expect(narrowLogical.isCompactLandscape, isFalse);
      expect(narrowLogical.isExpandedLandscape, isTrue);

      const portrait = SceneViewport(width: 1080.0, height: 1920.0);
      expect(portrait.stageWidth, closeTo(607.5, 0.000001));
      expect(portrait.isPortrait, isTrue);
      expect(portrait.isCompactLandscape, isFalse);
      expect(portrait.isExpandedLandscape, isFalse);
    });
  });

  group('SceneState', () {
    test('六个 preset 对应六个 moment', () {
      expect(SceneState.libraryIdle.moment, SceneMoment.libraryIdle);
      expect(SceneState.trackChange.moment, SceneMoment.trackChange);
      expect(SceneState.detail.moment, SceneMoment.detail);
      expect(SceneState.lyrics.moment, SceneMoment.lyrics);
      expect(SceneState.coverFront.moment, SceneMoment.coverFront);
      expect(SceneState.coverBack.moment, SceneMoment.coverBack);
    });

    test('copyWith 保留或覆盖字段', () {
      const initial = SceneState(
        moment: SceneMoment.detail,
        selectedSlotId: 'SLOT-1-1',
        discAngle: 1.5,
        transition: 0.25,
      );
      final updated = initial.copyWith(
        moment: SceneMoment.coverBack,
        selectedSlotId: 'SLOT-2-3',
        discAngle: 2.0,
        transition: 0.75,
      );
      expect(updated.moment, SceneMoment.coverBack);
      expect(updated.selectedSlotId, 'SLOT-2-3');
      expect(updated.discAngle, 2.0);
      expect(updated.transition, 0.75);

      final cleared = updated.copyWith(clearSelection: true);
      expect(cleared.selectedSlotId, isNull);
      expect(cleared.moment, SceneMoment.coverBack);

      final resized = initial.copyWith(
        viewport: const SceneViewport(width: 1080.0, height: 1920.0),
      );
      expect(resized.viewport.isPortrait, isTrue);
      expect(resized.selectedSlotId, 'SLOT-1-1');
    });
  });
}
