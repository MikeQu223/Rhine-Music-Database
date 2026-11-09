/// M1 领域层公共入口：模型、来源抽象、错误分类与桥接类型。
library;

export 'library_source.dart';
export 'models/account.dart';
export 'models/detail_result.dart';
export 'models/library_item.dart';
export 'models/lyrics.dart';
export 'models/page_result.dart';
export 'models/playback_source.dart';
export 'models/session.dart';
export 'music_failure.dart';
export 'provider.dart';
// 场景契约只存在于 lib/scene/scene.dart；domain 不再保留副本，
// 否则任何同时引用两侧的文件都会撞上 SceneBackend/SceneFixture/SceneState 等重名类型。
export 'update_service.dart';
