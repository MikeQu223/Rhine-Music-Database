import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 封面查看页的变换状态：缩放、绕视口中心的旋转与平移。
///
/// 只做 2D 手势数学，不涉及主视觉 3D（M0.5 未通过，V-23 保持 pending）。
class CoverTransform {
  const CoverTransform({
    this.scale = 1,
    this.rotation = 0,
    this.offset = Offset.zero,
  });

  static const double minScale = 1;
  static const double maxScale = 4;

  final double scale;
  final double rotation;
  final Offset offset;

  bool get isIdentity => scale == 1 && rotation == 0 && offset == Offset.zero;

  CoverTransform copyWith({double? scale, double? rotation, Offset? offset}) {
    return CoverTransform(
      scale: scale ?? this.scale,
      rotation: rotation ?? this.rotation,
      offset: offset ?? this.offset,
    );
  }

  @override
  String toString() =>
      'CoverTransform(scale: ' +
      scale.toStringAsFixed(3) +
      ', rotation: ' +
      rotation.toStringAsFixed(3) +
      ', offset: ' +
      offset.toString() +
      ')';
}

class CoverViewerController extends ChangeNotifier {
  CoverViewerController({
    Size viewport = Size.zero,
    this.minScale = CoverTransform.minScale,
    this.maxScale = CoverTransform.maxScale,
  }) : _viewport = viewport;

  final double minScale;
  final double maxScale;

  Size _viewport;
  double _scale = 1;
  double _rotation = 0;
  Offset _offset = Offset.zero;

  double _startScale = 1;
  double _startRotation = 0;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;
  Offset _lastFocal = Offset.zero;

  CoverTransform get transform =>
      CoverTransform(scale: _scale, rotation: _rotation, offset: _offset);

  Size get viewport => _viewport;

  void updateViewport(Size size) {
    _viewport = size;
  }

  void handleScaleStart(ScaleStartDetails details) {
    _startScale = _scale;
    _startRotation = _rotation;
    _startOffset = _offset;
    _startFocal = details.localFocalPoint;
    _lastFocal = details.localFocalPoint;
  }

  void handleScaleUpdate(ScaleUpdateDetails details) {
    if (details.pointerCount == 0) {
      return;
    }
    if (details.pointerCount >= 2) {
      final nextScale =
          (_startScale * details.scale).clamp(minScale, maxScale).toDouble();
      final factor = _startScale == 0 ? 1.0 : nextScale / _startScale;
      final anchored = _startFocal - (_startFocal - _startOffset) * factor;
      final pan = details.localFocalPoint - _startFocal;
      _scale = nextScale;
      _offset = anchored + pan;
      _rotation = _startRotation + details.rotation;
      _lastFocal = details.localFocalPoint;
      notifyListeners();
      return;
    }
    final center = _viewport.center(Offset.zero);
    final previousAngle = _angle(_lastFocal, center);
    final currentAngle = _angle(details.localFocalPoint, center);
    _rotation += _normalizeAngle(currentAngle - previousAngle);
    _lastFocal = details.localFocalPoint;
    notifyListeners();
  }

  /// 手势结束时把平移夹取在可视边界内，避免封面被拖出视口。
  void handleScaleEnd(ScaleEndDetails details) {
    final limitX = math.max(0.0, _viewport.width * (_scale - 1) / 2);
    final limitY = math.max(0.0, _viewport.height * (_scale - 1) / 2);
    final clamped = Offset(
      _offset.dx.clamp(-limitX, limitX).toDouble(),
      _offset.dy.clamp(-limitY, limitY).toDouble(),
    );
    if (clamped == _offset) {
      return;
    }
    _offset = clamped;
    notifyListeners();
  }

  void toggleZoom() {
    if (_scale > 1.05) {
      _scale = 1;
      _offset = Offset.zero;
    } else {
      _scale = 2;
      _offset = Offset.zero;
    }
    notifyListeners();
  }

  void reset() {
    if (_scale == 1 && _rotation == 0 && _offset == Offset.zero) {
      return;
    }
    _scale = 1;
    _rotation = 0;
    _offset = Offset.zero;
    _startScale = 1;
    _startRotation = 0;
    _startOffset = Offset.zero;
    notifyListeners();
  }

  double _angle(Offset point, Offset center) =>
      math.atan2(point.dy - center.dy, point.dx - center.dx);

  double _normalizeAngle(double value) {
    var angle = value;
    while (angle > math.pi) {
      angle -= 2 * math.pi;
    }
    while (angle < -math.pi) {
      angle += 2 * math.pi;
    }
    return angle;
  }
}