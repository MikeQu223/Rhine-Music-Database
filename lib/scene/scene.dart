/// M0.5 静态 3D 接口与门禁材料。
///
/// 首版只接 Vulkan；本 barrel 本身不导入/导出 flutter_scene、three_js、
/// flutter_gl，也不提供 GLES/2D/Qt 渲染回退。仅两个隔离候选文件
/// `flutter_scene_fixture_camera.dart` 与 `flutter_scene_vulkan_entry.dart`
/// 直接导入 flutter_scene；候选实现不经本 barrel 导出。
library;

export 'scene_asset_source.dart';
export 'scene_backend.dart';
export 'scene_fixture.dart';
export 'scene_input.dart';
export 'scene_state.dart';
export 'scene_unavailable.dart';
export 'widgets/scene_surface.dart';
