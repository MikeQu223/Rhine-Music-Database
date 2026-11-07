/// M0.5 门禁必须覆盖的六个 3D 状态。
///
/// 名称与计划 §3.6 / M0.5 的验收状态一一对应；[wireName] 用于截图、
/// 报告和 fixture 对照，禁止在设备验证前改名。
enum SceneMoment {
  libraryIdle('library-idle', '资料库静置'),
  trackChange('track-change', '切歌'),
  detail('detail', '进详情'),
  lyrics('lyrics', '歌词页'),
  coverFront('cover-front', '封面正面'),
  coverBack('cover-back', '封面背面');

  const SceneMoment(this.wireName, this.label);

  final String wireName;
  final String label;

  bool get isCover => this == coverFront || this == coverBack;
}

/// 场景视口；相机响应式构图依赖宽高与朝向，不把 1920 当固定宽度。
///
/// [width]/[height] 使用 Flutter 逻辑像素（logical pixels），不是设备物理像素。
/// Qt `NativeSceneCamera.cpp` 的 `m_width` 是物理像素；设备阶段若直接对比
/// 1100 阈值，必须先按 `devicePixelRatio` 换算并记录，不能把两者混用。
final class SceneViewport {
  const SceneViewport({required this.width, required this.height})
      : assert(width > 0),
        assert(height > 0);

  static const SceneViewport landscape1920 =
      SceneViewport(width: 1920.0, height: 1080.0);
  static const SceneViewport portrait1080 =
      SceneViewport(width: 1080.0, height: 1920.0);

  final double width;
  final double height;

  double get aspect => width / height;

  /// 与 Qt `NativeSceneCamera.cpp` 的 portrait 判定一致。
  bool get isPortrait => aspect < 1.05;

  /// 与 Qt `NativeSceneCamera.cpp` 的 compact 分支逻辑一致；阈值单位是
  /// Flutter 逻辑像素，物理像素换算见类文档。
  bool get isCompactLandscape => !isPortrait && width < 1100.0;

  bool get isExpandedLandscape => !isPortrait && width >= 1100.0;
}

/// 后端消费的场景状态；不包含任何 2D 图像或预烘帧。
final class SceneState {
  const SceneState({
    required this.moment,
    this.viewport = SceneViewport.landscape1920,
    this.selectedSlotId,
    this.discAngle = 0.0,
    this.transition = 0.0,
  }) : assert(transition >= 0.0 && transition <= 1.0);

  final SceneMoment moment;
  final SceneViewport viewport;

  /// 选中的 slots.json 记录 id；不选时为 null。
  final String? selectedSlotId;

  /// 光盘旋转角，单位与 scene-fixture.json 的 `discAngle` 一致。
  final double discAngle;

  /// 0..1 的过场进度；具体缓动由渲染后端按 Qt 时序实现。
  final double transition;

  static const SceneState libraryIdle =
      SceneState(moment: SceneMoment.libraryIdle);
  static const SceneState trackChange =
      SceneState(moment: SceneMoment.trackChange);
  static const SceneState detail = SceneState(moment: SceneMoment.detail);
  static const SceneState lyrics = SceneState(moment: SceneMoment.lyrics);
  static const SceneState coverFront =
      SceneState(moment: SceneMoment.coverFront);
  static const SceneState coverBack =
      SceneState(moment: SceneMoment.coverBack);

  SceneState copyWith({
    SceneMoment? moment,
    SceneViewport? viewport,
    String? selectedSlotId,
    bool clearSelection = false,
    double? discAngle,
    double? transition,
  }) {
    return SceneState(
      moment: moment ?? this.moment,
      viewport: viewport ?? this.viewport,
      selectedSlotId:
          clearSelection ? null : (selectedSlotId ?? this.selectedSlotId),
      discAngle: discAngle ?? this.discAngle,
      transition: transition ?? this.transition,
    );
  }
}
