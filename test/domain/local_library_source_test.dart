import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/domain/library_source.dart';
import 'package:rhine_music_database/domain/models/library_item.dart';
import 'package:rhine_music_database/domain/music_failure.dart';
import 'package:rhine_music_database/domain/provider.dart';

class _RecordingProbe implements LocalFileProbe {
  int scans = 0;
  int permissionRequests = 0;

  @override
  void scanLibrary() => scans++;

  @override
  void requestPermissions() => permissionRequests++;
}

void main() {
  test('LocalLibrarySource 初始化与失败路径都不触发文件扫描或权限申请', () async {
    final probe = _RecordingProbe();
    final source = LocalLibrarySource(probe: probe);
    await source.initialize();
    expect(source.provider, MusicProvider.local);
    expect(source.requiresLogin, isFalse);
    expect(source.supportsSearch, isFalse);
    expect(source.supportsPlayback, isFalse);

    await expectLater(source.search('q'), throwsA(isA<MusicFailure>()));
    await expectLater(source.track('1'), throwsA(isA<MusicFailure>()));
    await expectLater(
      source.playback(Track(provider: 'local', id: '1', title: 't')),
      throwsA(isA<MusicFailure>()),
    );
    await source.dispose();

    expect(probe.scans, 0);
    expect(probe.permissionRequests, 0);
  });

  test('本地错误分类为 unsupported', () async {
    final source = LocalLibrarySource();
    try {
      await source.search('x');
      fail('应抛出 MusicFailure');
    } on MusicFailure catch (failure) {
      expect(failure.kind, MusicFailureKind.unsupported);
      expect(failure.message, '当前版本不支持本地音乐');
    }
  });

  test('DisabledLocalFileProbe 直接拒绝', () {
    const probe = DisabledLocalFileProbe();
    expect(() => probe.scanLibrary(), throwsStateError);
    expect(() => probe.requestPermissions(), throwsStateError);
  });
}
