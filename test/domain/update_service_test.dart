import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/scene_backend.dart';
import 'package:rhine_music_database/domain/update_service.dart';

void main() {
  test('GLES 后端首版不可用且不实现加载', () async {
    const backend = GlesSceneBackend();
    expect(backend.kind, SceneBackendKind.gles);
    expect(backend.isSupportedKind, isFalse);
    expect(await backend.isAvailable(), isFalse);
    await expectLater(
      backend.load(const SceneFixture(id: 'x')),
      throwsA(isA<UnimplementedError>()),
    );
    await backend.dispose();
  });

  test('SceneState/SceneFixture json 往返', () {
    final fixture = SceneFixture.fromJson({
      'id': 'boot',
      'assets': ['a.png', 3],
      'data': {'cover': 'c.jpg'},
    });
    expect(fixture.assets, ['a.png']);
    expect(fixture.toJson()['data'], {'cover': 'c.jpg'});

    final state = SceneState.fromJson({'scene': 'playing', 'revision': 4});
    expect(state.scene, 'playing');
    expect(state.revision, 4);
  });

  test('DisabledUpdateService 永远关闭且不触网', () async {
    const service = DisabledUpdateService();
    expect(service.enabled, isFalse);
    expect(await service.check(), isNull);
    await service.openReleasePage();
  });
}
