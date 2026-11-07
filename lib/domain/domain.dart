/// M1 领域层公共入口：模型、来源抽象、错误分类与桥接类型。
library;

export 'library_source.dart';
export 'models/account.dart';
export 'models/library_item.dart';
export 'models/lyrics.dart';
export 'models/page_result.dart';
export 'models/playback_source.dart';
export 'models/session.dart';
export 'music_failure.dart';
export 'provider.dart';
// 场景契约的单一导出面在 lib/scene/scene.dart；domain 不再中转 scene_backend，
// 否则同时导入两个 barrel 的文件会撞上 SceneBackend/SceneFixture/SceneState 重名。
export 'update_service.dart';
