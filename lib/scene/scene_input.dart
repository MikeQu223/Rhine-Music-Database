import 'dart:math' as math;

import 'scene_state.dart';

/// 封面查看页（计划 §11-05）的输入语义。
///
/// 本文件只定义事件、转发接口和与 Qt `NativeViewer.cpp` 对齐的纯数学
/// 契约；Flutter 手势识别与 Vulkan 入口消费都在设备阶段接线。静态阶段
/// 不实现 GLES/2D 回退，也不声称任何输入已在真机通过。
sealed class SceneInputEvent {
  const SceneInputEvent();
}

/// 单指旋转；[dx]/[dy] 为逻辑像素位移，向右/向下为正。
final class SceneRotateInput extends SceneInputEvent {
  const SceneRotateInput({required this.dx, required this.dy});

  final double dx;
  final double dy;
}

/// 双指缩放；[scale] 是相对上一帧的视觉缩放比例，>1 表示放大。
final class SceneZoomInput extends SceneInputEvent {
  const SceneZoomInput({required this.scale});

  final double scale;
}

/// 双指平移；[dx]/[dy] 为逻辑像素位移，向右/向下为正。
final class ScenePanInput extends SceneInputEvent {
  const ScenePanInput({required this.dx, required this.dy});

  final double dx;
  final double dy;
}

/// 复位到 fixture 相机；进入/退出封面查看页时发送。
final class SceneResetInput extends SceneInputEvent {
  const SceneResetInput();
}

/// 输入消费者；设备阶段的 `VulkanSceneEntry` 实现它。
abstract interface class SceneInputSink {
  /// [viewport] 是本帧实际布局视口，用于把逻辑像素换算为相机位移。
  void onSceneInput(SceneInputEvent event, SceneViewport viewport);
}

/// 可选窄端口：后端若能把输入转发给真实 3D 入口，则实现本接口。
///
/// 表面层只在入口确实可接收输入时转发；不可用时返回 null，让手势被安静
/// 丢弃，而不是在静态阶段伪造一个消费者。
abstract interface class SceneInputTarget {
  SceneInputSink? get inputSink;
}

/// 把 Flutter `ScaleUpdateDetails` 的语义归一化为 [SceneInputEvent]。
///
/// - 单指：只发旋转。
/// - 双指：同一帧同时发缩放和平移，保证任意斜向平移是一条直线，不拆轴。
/// - 平移对齐 Qt Overlay 的差分锚点：触点数量变化后的第一帧只重建基线。
/// - 旋转有意比 Qt 多丢首帧（Qt 在 pointerdown 即锚定），代价是每次手势
///   起步少一帧位移，换取换指/2→1 时不跳变。
/// - 三指及以上忽略，不猜测未定义的手势。
/// - 非有限 dx/dy 与非法 scale 一样只丢弃该帧，不在手势回调里抛异常。
final class SceneInputMapper {
  double _zoomBaseline = 1.0;
  int _pointerCount = 0;
  bool _needsBaseline = true;

  /// 手势开始/结束或切换触点时调用。
  ///
  /// 下一帧只重建基线，不把新手势的第一段位移当成旋转/平移。
  void reset() {
    _zoomBaseline = 1.0;
    _pointerCount = 0;
    _needsBaseline = true;
  }

  /// [scale] 是 Flutter 手势累计缩放；[dx]/[dy] 是焦点位移（逻辑像素）。
  List<SceneInputEvent> map({
    required int pointerCount,
    required double scale,
    required double dx,
    required double dy,
  }) {
    if (pointerCount < 0) {
      throw ArgumentError.value(pointerCount, 'pointerCount');
    }
    if (pointerCount == 0) {
      // 0 触点不是旋转；同时把状态归零，保证 0→1 的首帧仍被丢弃。
      _pointerCount = 0;
      _zoomBaseline = 1.0;
      _needsBaseline = true;
      return const <SceneInputEvent>[];
    }
    final validScale = scale.isFinite && scale > 0.0;
    if (pointerCount != _pointerCount) {
      _pointerCount = pointerCount;
      _zoomBaseline = pointerCount >= 2 && validScale ? scale : 1.0;
      _needsBaseline = pointerCount >= 2 && !validScale;
      // 换指/手势起始帧只建立基线，不把新手势的第一段位移当旋转/平移。
      return const <SceneInputEvent>[];
    }
    if (!dx.isFinite || !dy.isFinite) {
      // 与非法 scale 同策略：丢弃该帧并让下一合法帧重新锚定，
      // 避免在 Flutter 手势回调里抛异常。
      _needsBaseline = true;
      return const <SceneInputEvent>[];
    }
    if (pointerCount <= 1) {
      _zoomBaseline = 1.0;
      _needsBaseline = true;
      if (dx == 0.0 && dy == 0.0) {
        return const <SceneInputEvent>[];
      }
      return List<SceneInputEvent>.unmodifiable(<SceneInputEvent>[
        SceneRotateInput(dx: dx, dy: dy),
      ]);
    }
    if (pointerCount > SceneInputContract.maxPointers) {
      _needsBaseline = true;
      return const <SceneInputEvent>[];
    }
    if (!validScale) {
      // 不把非法帧的 scale 当成新基线，下一合法帧重新锚定。
      _needsBaseline = true;
      return const <SceneInputEvent>[];
    }
    if (_needsBaseline) {
      _zoomBaseline = scale;
      _needsBaseline = false;
      return const <SceneInputEvent>[];
    }
    final zoom = scale / _zoomBaseline;
    _zoomBaseline = scale;
    final events = <SceneInputEvent>[
      if (zoom != 1.0) SceneZoomInput(scale: zoom),
      if (dx != 0.0 || dy != 0.0) ScenePanInput(dx: dx, dy: dy),
    ];
    return List<SceneInputEvent>.unmodifiable(events);
  }
}

/// Qt 参考实现的输入常量与纯函数；只作为设备阶段的对照契约。
abstract final class SceneInputContract {
  /// Qt `NativeViewer::pointerMove` 的水平旋转灵敏度。
  static const double rotateSensitivity = 0.65;

  /// Qt 滚轮缩放底数：`scale = pow(0.95, 0.7 * abs(delta) * 0.01) < 1`。
  static const double wheelZoomBase = 0.95;
  static const double wheelZoomExponent = 0.7;
  static const double wheelZoomScale = 0.01;

  /// Qt 轨道半径夹紧范围。
  static const double minOrbitRadius = 5.0;
  static const double maxOrbitRadius = 28.0;

  /// Qt 平移目标夹紧范围（世界单位）。
  static const double maxPanDistance = 5.0;

  /// Qt 平移使用的垂直 FOV。
  static const double verticalFovDegrees = 34.0;

  /// Qt 俯仰角最小绝对值，避免极点奇异。
  static const double minPitch = 1e-6;

  /// 同时最多处理的触点数；三指及以上不定义。
  static const int maxPointers = 2;

  /// Qt 俯仰角上限。
  static const double maxPitch = math.pi - minPitch;

  /// Qt `theta -= 2*pi*dx*0.65/height`。
  static double rotateRadiansForPixels({
    required double dx,
    required double viewportHeight,
  }) {
    _checkPositiveFinite(viewportHeight, 'viewportHeight');
    if (!dx.isFinite) {
      throw ArgumentError.value(dx, 'dx');
    }
    return -2.0 * math.pi * dx * rotateSensitivity / viewportHeight;
  }

  /// Qt 滚轮缩放返回的是轨道半径因子：`radius *= delta < 0 ? scale : 1 / scale`，
  /// 其中 `scale = pow(0.95, 0.7 * abs(delta) * 0.01) < 1`。
  ///
  /// [delta] 必须与 Qt `NativeViewer::pointer("wheel", …)` 的入参同号；该值在
  /// Qt 侧已由 `NativeHudInput` 取负（`-delta * 8`）。若把 QML/系统滚轮 delta
  /// 直接传入，方向会相反。正 delta 放大半径（画面缩小），负 delta 缩小半径
  /// （画面放大）；`delta == 0` 返回 1.0。
  ///
  /// 首版没有滚轮/按键事件入口；本函数只作为设备阶段的对照契约向量，不声称已接线。
  static double radiusFactorForWheelDelta(double delta) {
    if (!delta.isFinite) {
      throw ArgumentError.value(delta, 'delta');
    }
    final scale = math
        .pow(
          wheelZoomBase,
          wheelZoomExponent * delta.abs() * wheelZoomScale,
        )
        .toDouble();
    return delta < 0 ? scale : 1.0 / scale;
  }

  /// [SceneZoomInput.scale] 是视觉缩放；半径因子是它的倒数。
  static double radiusFactorForVisualScale(double scale) {
    _checkPositiveFinite(scale, 'scale');
    return 1.0 / scale;
  }

  /// Qt 平移：`span = 2*radius*tan(34deg/2)`，`worldPerPixel = span/height`。
  static double panWorldPerPixel({
    required double radius,
    required double viewportHeight,
  }) {
    _checkPositiveFinite(radius, 'radius');
    _checkPositiveFinite(viewportHeight, 'viewportHeight');
    final span =
        2.0 * radius * math.tan(verticalFovDegrees * math.pi / 360.0);
    return span / viewportHeight;
  }

  static double clampOrbitRadius(double radius) {
    if (!radius.isFinite) {
      throw ArgumentError.value(radius, 'radius');
    }
    return radius.clamp(minOrbitRadius, maxOrbitRadius).toDouble();
  }

  /// Qt `m_target` 的模长夹紧；方向由设备层按 right/up 合成后保留。
  ///
  /// 输入必须是合成后的向量长度（`sqrt(x*x+y*y)`），不是逐轴分量；
  /// 逐轴夹紧会把斜向平移拉成非直线。
  static double clampPanDistance(double distance) {
    if (!distance.isFinite || distance < 0.0) {
      throw ArgumentError.value(distance, 'distance');
    }
    return distance.clamp(0.0, maxPanDistance).toDouble();
  }

  static double clampPitch(double pitch) {
    if (!pitch.isFinite) {
      throw ArgumentError.value(pitch, 'pitch');
    }
    return pitch.clamp(minPitch, maxPitch).toDouble();
  }

  static void _checkPositiveFinite(double value, String name) {
    if (!value.isFinite || value <= 0.0) {
      throw ArgumentError.value(value, name);
    }
  }
}
