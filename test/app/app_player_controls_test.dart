/// 普通播放条进度 seek 的接线契约：只有当前曲目存在、引擎可 seek、未在
/// 加载/失败且时长已知时才允许把 0..1 比例交给 PlaybackController.seekFraction。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/app/app_shell.dart';

void main() {
  const Duration duration = Duration(minutes: 3);

  group('playerSeekEnabled', () {
    test('当前曲目、可 seek、就绪且时长已知时才启用', () {
      expect(
        playerSeekEnabled(
          hasCurrent: true,
          seekable: true,
          loading: false,
          failed: false,
          duration: duration,
        ),
        isTrue,
      );
    });

    test('没有当前曲目时禁用', () {
      expect(
        playerSeekEnabled(
          hasCurrent: false,
          seekable: true,
          loading: false,
          failed: false,
          duration: duration,
        ),
        isFalse,
      );
    });

    test('加载中禁用，避免把点击变成新的播放或竞态 seek', () {
      expect(
        playerSeekEnabled(
          hasCurrent: true,
          seekable: true,
          loading: true,
          failed: false,
          duration: duration,
        ),
        isFalse,
      );
    });

    test('失败态禁用', () {
      expect(
        playerSeekEnabled(
          hasCurrent: true,
          seekable: true,
          loading: false,
          failed: true,
          duration: duration,
        ),
        isFalse,
      );
    });

    test('引擎不可 seek 时禁用', () {
      expect(
        playerSeekEnabled(
          hasCurrent: true,
          seekable: false,
          loading: false,
          failed: false,
          duration: duration,
        ),
        isFalse,
      );
    });

    test('时长未知或非正时禁用', () {
      for (final Duration unknown in <Duration>[
        Duration.zero,
        const Duration(milliseconds: -1),
      ]) {
        expect(
          playerSeekEnabled(
            hasCurrent: true,
            seekable: true,
            loading: false,
            failed: false,
            duration: unknown,
          ),
          isFalse,
          reason: unknown.toString(),
        );
      }
    });
  });
}
