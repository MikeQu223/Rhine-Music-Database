/// 歌词偏移的 Qt 兼容操作：把当前单曲偏移提升为全局偏移。
library;

import 'lyrics_controller.dart';

extension LyricsOffsetPromotion on LyricsController {
  /// 对齐 Qt `LyricsController::applyGlobalOffset()`：把当前单曲偏移
  /// （已包含原全局基线）写为新的全局偏移并持久化，当前行位置不变。
  ///
  /// 复用现有 setter 完成夹取、偏好写入与通知；带参数的
  /// [LyricsController.applyGlobalOffset] 仍用于设置页直接指定全局值。
  ///
  /// 提升后清除单曲调整标记：本曲偏移已经是全局基线，设置页再改全局值时应
  /// 重新同步本曲（Qt 侧没有这个标记，Dart 侧必须显式清理）。
  Future<void> promoteOffsetToGlobal() =>
      applyGlobalOffset(offset, markTrackSynced: true);
}
