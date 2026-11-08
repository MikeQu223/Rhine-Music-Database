import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'scene_fixture.dart';
import 'scene_input.dart';
import 'scene_state.dart';

/// Qt/OpenGL fixture 投影到 flutter_scene 标准 P01 的精确投影。
///
/// flutter_scene 的自定义 [CameraProjection] 先按 [0, 1] 深度解释矩阵，
/// 再由 Scene.reversedDepth 在 raster 路径反转深度。因此这里必须保留
/// 标准 P01，而不是把 Qt 的 [-1, 1] 矩阵直接交给 Scene。
final class FixtureProjection extends CameraProjection {
  FixtureProjection._(this.matrix, this.baseAspect);

  /// 从 scene-fixture.json 的列主序 OpenGL 投影构造标准 P01。
  factory FixtureProjection.fromOpenGl(List<double> raw) {
    if (raw.length != 16) {
      throw const SceneFixtureException('fixture projection 必须包含 16 个数字');
    }
    final matrix = Matrix4.identity();
    // 引擎是前向 +z 的左手观察系；原始 Qt/OpenGL 视图需要同时翻转
    // 行 0 与行 2。为了保持同一屏幕 NDC，投影的 x 缩放也必须取反。
    matrix.setEntry(0, 0, -raw[0]);
    matrix.setEntry(1, 1, raw[5]);
    // 原始矩阵 w = -z；engine 使用 w = +z，因此 x/y 的第三列取反。
    matrix.setEntry(0, 2, -raw[8]);
    matrix.setEntry(1, 2, -raw[9]);
    // z_gl = a*z_raw + b, w_gl = -z_raw；目标 z01 = (1-a)/2 + b/(2*z_engine)。
    matrix.setEntry(2, 2, (1.0 - raw[10]) / 2.0);
    matrix.setEntry(2, 3, raw[14] / 2.0);
    matrix.setEntry(3, 2, 1.0);
    matrix.setEntry(3, 3, 0.0);
    final baseAspect = raw[0].abs() <= 1e-9
        ? 16.0 / 9.0
        : (raw[5].abs() / raw[0].abs()).clamp(0.1, 10.0).toDouble();
    return FixtureProjection._(matrix, baseAspect);
  }

  /// 标准 [0, 1] 深度下的列主序投影；对应 fixture 的 baseAspect。
  final Matrix4 matrix;

  /// fixture 原始 projection 的宽高比；由 m11/m00 反推，只用于非基准视口。
  final double baseAspect;

  @override
  Matrix4 getProjectionMatrix(double aspectRatio, {Vector2? jitter}) {
    if (!aspectRatio.isFinite || aspectRatio <= 0.0) {
      return Matrix4.copy(matrix);
    }
    final projection = Matrix4.copy(matrix);
    // 保持 fixture 的垂直 FOV；水平缩放随目标宽高比调整，避免非 16:9
    // 视口把固定投影横向拉伸。jitter 由引擎 TAA 使用，当前不启用。
    projection.storage[0] = projection.storage[0] * baseAspect / aspectRatio;
    return projection;
  }
}

/// 由 fixture 相机驱动的候选相机。
///
/// 初始 view/eye 与 fixture 精确一致；orbit/zoom/pan 只改同一实例，
/// 不创建新的 GPU engine。六态只改变确定性 pose 预设，无法静态确认的
/// 构图仍由 entry 记录为 pending。
final class FixtureCamera extends Camera {
  FixtureCamera(SceneFrameData frame)
      : _projection = FixtureProjection.fromOpenGl(frame.projection),
        _rawProjection = List<double>.unmodifiable(frame.projection),
        _rawView = List<double>.unmodifiable(frame.view),
        _rawEye = List<double>.unmodifiable(frame.eye),
        _near = frame.near,
        _far = frame.far,
        _focus = frame.focus,
        _baseView = _engineView(frame.view),
        _baseEye = Vector3(frame.eye[0], frame.eye[1], frame.eye[2]) {
    _baseForward = _baseView.getRow(2).xyz.normalized();
    _baseUp = _baseView.getRow(1).xyz.normalized();
    _baseTarget = _baseEye + _baseForward * _focus;
    final offset = _baseEye - _baseTarget;
    _baseRadius = offset.length;
    _baseYaw = math.atan2(offset.x, offset.z);
    _basePitch = math.asin((offset.y / _baseRadius).clamp(-1.0, 1.0));
    _view = Matrix4.copy(_baseView);
    _eye = _baseEye.clone();
    _target = _baseTarget.clone();
    _maxRadius = math.max(
      SceneInputContract.maxOrbitRadius,
      _baseRadius * 2.0,
    );
  }

  final FixtureProjection _projection;
  final List<double> _rawProjection;
  final List<double> _rawView;
  final List<double> _rawEye;
  final double _near;
  final double _far;
  final double _focus;

  final Matrix4 _baseView;
  final Vector3 _baseEye;
  late final Vector3 _baseForward;
  late final Vector3 _baseUp;
  late final Vector3 _baseTarget;
  late final double _baseRadius;
  late final double _baseYaw;
  late final double _basePitch;

  late final double _maxRadius;
  late Matrix4 _view;
  late Vector3 _eye;
  late Vector3 _target;

  Vector3 _pan = Vector3.zero();
  double _orbitYaw = 0.0;
  double _orbitPitch = 0.0;
  double _zoom = 1.0;
  bool _userDirty = false;

  SceneMoment _moment = SceneMoment.libraryIdle;
  double _momentZoom = 1.0;
  double _momentYaw = 0.0;
  double _momentPitch = 0.0;
  double _transition = 0.0;
  bool _momentDirty = false;

  /// fixture 原始列主序数据，供测试/审计；不参与 engine 渲染。
  List<double> get rawProjection => _rawProjection;
  List<double> get rawView => _rawView;
  List<double> get rawEye => _rawEye;
  double get near => _near;
  double get far => _far;

  /// 当前与 fixture 的静态差异标志；entry 用它报告 pending。
  bool get hasNonFixturePose => _userDirty || _momentDirty;

  @override
  Vector3 get position => _eye.clone();

  @override
  Vector3 get forward => _view.getRow(2).xyz.normalized();

  @override
  Vector3 get up => _view.getRow(1).xyz.normalized();

  @override
  CameraProjection get projection => _projection;

  @override
  Matrix4 getViewMatrix() => Matrix4.copy(_view);

  /// 绕目标点旋转；dx/dy 为与 viewport 高度相关的像素量。
  void rotate(double dx, double dy, double viewportHeight) {
    _orbitYaw += SceneInputContract.rotateRadiansForPixels(
      dx: dx,
      viewportHeight: viewportHeight,
    );
    _orbitPitch += SceneInputContract.rotateRadiansForPixels(
      dy: dy,
      viewportHeight: viewportHeight,
    );
    _orbitPitch = _orbitPitch.clamp(-1.45, 1.45).toDouble();
    _userDirty = true;
    _applyPose();
  }

  /// [factor] > 1 表示轨道半径变大（视觉缩小）。
  void zoom(double factor) {
    if (!factor.isFinite || factor <= 0) {
      return;
    }
    _zoom = (_zoom * factor).clamp(0.1, 8.0).toDouble();
    _userDirty = true;
    _applyPose();
  }

  /// 平移目标点；world 单位由 fixture focus 尺度决定。
  void pan(double dx, double dy, double viewportHeight) {
    final radius = _currentRadius;
    final scale = SceneInputContract.panWorldPerPixel(
      radius: radius,
      viewportHeight: viewportHeight,
    );
    final right = _view.getRow(0).xyz.normalized();
    final up = _view.getRow(1).xyz.normalized();
    final next = _pan + right * (dx * scale) + up * (-dy * scale);
    final maxPan = SceneInputContract.maxPanDistance;
    _pan = next.length > maxPan ? next.normalized() * maxPan : next;
    _userDirty = true;
    _applyPose();
  }

  /// 清除用户输入和六态 pose，回到 fixture 初始 view/eye。
  void reset() {
    _pan = Vector3.zero();
    _orbitYaw = 0.0;
    _orbitPitch = 0.0;
    _zoom = 1.0;
    _userDirty = false;
    _moment = SceneMoment.libraryIdle;
    _momentZoom = 1.0;
    _momentYaw = 0.0;
    _momentPitch = 0.0;
    _transition = 0.0;
    _momentDirty = false;
    _view = Matrix4.copy(_baseView);
    _eye = _baseEye.clone();
    _target = _baseTarget.clone();
  }

  /// 六态只提供可审计的确定性 pose 预设，不声称等于 Qt 的最终构图。
  void applyMoment(SceneMoment moment, double transition) {
    _moment = moment;
    _transition = transition.clamp(0.0, 1.0).toDouble();
    _momentZoom = switch (moment) {
      SceneMoment.libraryIdle => 1.0,
      SceneMoment.trackChange => 1.0 + 0.04 * _transition,
      SceneMoment.detail => 0.88,
      SceneMoment.lyrics => 1.12,
      SceneMoment.coverFront => 0.92,
      SceneMoment.coverBack => 0.92,
    };
    _momentYaw = switch (moment) {
      SceneMoment.libraryIdle => 0.0,
      SceneMoment.trackChange => 0.06 * _transition,
      SceneMoment.detail => 0.0,
      SceneMoment.lyrics => 0.10,
      SceneMoment.coverFront => 0.0,
      SceneMoment.coverBack => math.pi,
    };
    _momentPitch = switch (moment) {
      SceneMoment.libraryIdle => 0.0,
      SceneMoment.trackChange => 0.0,
      SceneMoment.detail => -0.04,
      SceneMoment.lyrics => 0.02,
      SceneMoment.coverFront => 0.0,
      SceneMoment.coverBack => 0.0,
    };
    _momentDirty = moment != SceneMoment.libraryIdle || _transition > 0.0;
    _applyPose();
  }

  double get _currentRadius => (_baseRadius * _zoom * _momentZoom)
      .clamp(SceneInputContract.minOrbitRadius, _maxRadius)
      .toDouble();

  void _applyPose() {
    if (!_userDirty && !_momentDirty) {
      _view = Matrix4.copy(_baseView);
      _eye = _baseEye.clone();
      _target = _baseTarget.clone();
      return;
    }
    final radius = _currentRadius;
    final yaw = _baseYaw + _orbitYaw + _momentYaw;
    final pitch =
        (_basePitch + _orbitPitch + _momentPitch).clamp(-1.45, 1.45);
    final target = _baseTarget + _pan;
    final offset = Vector3(
      radius * math.cos(pitch) * math.sin(yaw),
      radius * math.sin(pitch),
      radius * math.cos(pitch) * math.cos(yaw),
    );
    final eye = target + offset;
    _target = target;
    _eye = eye;
    // 用 fixture 相机自身的 up 重建，避免首次输入从精确 base view
    // 跳到世界 up 导致的滚转/基点跳变；baseUp 与 baseForward 正交。
    _view = _lookAt(eye, target, _baseUp);
  }

  static Matrix4 _engineView(List<double> raw) {
    if (raw.length != 16) {
      throw const SceneFixtureException('fixture view 必须包含 16 个数字');
    }
    final view = Matrix4.fromList(raw);
    // Qt/OpenGL 相机看向 -z；engine 的 Camera 约定前方为 +z，且
    // right = up × forward。只翻 row2 会留下反射（det=-1）并让
    // Camera.right 与 view row0 相反；row0 必须一起翻转才得到
    // det=+1 的引擎左手基，投影 m00 已同步取反以保持画面。
    view.setRow(0, view.getRow(0).scaled(-1.0));
    view.setRow(2, view.getRow(2).scaled(-1.0));
    return view;
  }

  static Matrix4 _lookAt(Vector3 eye, Vector3 target, Vector3 up) {
    final forward = (target - eye).normalized();
    final right = up.cross(forward).normalized();
    final trueUp = forward.cross(right).normalized();
    final view = Matrix4.identity();
    view.setRow(
      0,
      Vector4(right.x, right.y, right.z, -right.dot(eye)),
    );
    view.setRow(
      1,
      Vector4(trueUp.x, trueUp.y, trueUp.z, -trueUp.dot(eye)),
    );
    view.setRow(
      2,
      Vector4(forward.x, forward.y, forward.z, -forward.dot(eye)),
    );
    return view;
  }
}
