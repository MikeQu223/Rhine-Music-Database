/// BASIC-89 lane A · BasicController 测试（唯一 authority / 歌词跟随 / 真实进度）。
///
/// 本文件**只编写、不执行**：RED/GREEN 均未运行（禁令：禁 dart test / flutter test / analyze /
/// format / pub get / 构建 / 设备运行）。
///
/// 审查要点（协调者 seq5 裁决）：
///  - 3a：ticker 只在 boot() 启动、dispose() 必 cancel；LyricsController 尚未创建时 _pump 不做歌词调用。
///  - 3b：seekToFraction 只下发命令 + 用 native 已报时长重算歌词行，绝不本地改 position。
///  - pumpForTest 必须只是 100ms Timer 的同链路替身，不得产生 position += dt 的假进度。
///
/// 真值来源（只读）：
/// - Qt/src/MusicSiren.cpp:36-88 / :100-124 / :170-183 / :195 / :242；
/// - Qt/src/MusicLibrary.cpp:138 / :339；Qt/src/MusicPlayer.cpp:289 / :429 / :591-628；
/// - Qt/src/AudioPlayer.cpp:430-443（position/duration 为毫秒）；
/// - MusicBridge/client/siren.mjs:310-316 / :482-495 / :497-513；
/// - lib/domain/player/music_player.dart:350-439 / :467-489 / :591-628；
/// - lib/domain/lyrics/lyrics_controller.dart:197-268。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rhine_music_database/basic/basic_models.dart';
import 'package:rhine_music_database/basic/platform_playback.dart';
import 'package:rhine_music_database/basic/siren_controller.dart';
import 'package:rhine_music_database/basic/siren_repository.dart';

/// 让所有排队的微任务/零延迟 Future 走完（沿用 test/domain/siren_catalog_test.dart 的写法）。
Future<void> _settle() async {
  for (int i = 0; i < 16; i += 1) {
    await Future<void>.delayed(Duration.zero);
  }
}

SirenHttpResult _json(Object? body, {int statusCode = 200}) {
  return SirenHttpResult(statusCode: statusCode, bytes: utf8.encode(jsonEncode(body)));
}

SirenHttpResult _text(String body, {int statusCode = 200}) {
  return SirenHttpResult(statusCode: statusCode, bytes: utf8.encode(body));
}

/// 假的 BasicAudioPort（lane B 的真实实现要真机 MediaPlayer，测试只验证 Dart 侧契约）。
class _FakeAudio implements BasicAudioPort {
  BasicAudioState _state = const BasicAudioState();
  final List<String> calls = <String>[];
  final List<void Function(BasicAudioState)> _listeners = <void Function(BasicAudioState)>[];

  @override
  BasicAudioState get state => _state;

  @override
  void addListener(void Function(BasicAudioState) listener) {
    _listeners.add(listener);
  }

  @override
  void removeListener(void Function(BasicAudioState) listener) {
    _listeners.remove(listener);
  }

  void emit(BasicAudioState next) {
    _state = next;
    for (final void Function(BasicAudioState) listener
        in List<void Function(BasicAudioState)>.of(_listeners)) {
      listener(next);
    }
  }

  void clearCalls() => calls.clear();

  @override
  Future<void> prepare(String url, {required int generation}) async {
    calls.add('prepare:' + url + ':' + generation.toString());
    emit(BasicAudioState(buffering: true, generation: generation));
  }

  @override
  Future<void> play({required int generation}) async {
    calls.add('play:' + generation.toString());
  }

  @override
  Future<void> pause({required int generation}) async {
    calls.add('pause:' + generation.toString());
  }

  @override
  Future<void> seekTo(double positionMs, {required int generation}) async {
    calls.add('seek:' + positionMs.toStringAsFixed(0) + ':' + generation.toString());
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
  }
}

/// 假塞壬站点：只回真协议形状（code:0 + data），不触网。
class _Server {
  int songsStatus = 200;
  int albumsStatus = 200;
  bool emptyCatalog = false;
  int lyricStatus = 200;
  int albumDetailStatus = 200;
  String lyricText = '[00:00.00]line0\n[00:01.00]line1\n[00:05.00]line2';
  String albumName = 'Album One';
  String Function(String id) sourceFor = _defaultSource;
  String Function(String id) lyricFor = _defaultLyric;

  static String _defaultSource(String id) => 'https://file.test/' + id + '.flac';
  static String _defaultLyric(String id) => 'https://file.test/' + id + '.lrc';

  /// 覆盖整条路径（迟到响应/世代测试用）。
  Future<SirenHttpResult> Function(Uri uri)? override;

  /// 每请求前置闸门：handle 先 await 它，再走原逻辑回包。用于两类迟到响应——
  /// 换曲/next 的队列相位测试（按 .lrc 路径拦），以及播放中详情回包晚到的
  /// 「按 id 落地」测试（按 /api/song/<id> 路径拦）。
  Future<void> Function(Uri uri)? hold;

  final List<Uri> calls = <Uri>[];

  Future<SirenHttpResult> handle(Uri uri) async {
    calls.add(uri);
    final Future<void> Function(Uri uri)? gate = hold;
    if (gate != null) {
      await gate(uri);
    }
    final Future<SirenHttpResult> Function(Uri uri)? custom = override;
    if (custom != null) {
      return custom(uri);
    }
    if (uri.path == '/api/songs') {
      if (songsStatus != 200) {
        return const SirenHttpResult(statusCode: 500, bytes: <int>[]);
      }
      return _json(<String, Object?>{
        'code': 0,
        'data': emptyCatalog ? <Object?>[] : <Object?>[
          <String, Object?>{'cid': 's1', 'name': 'Song One', 'albumCid': 'a1', 'artists': <Object?>['A']},
          <String, Object?>{'cid': 's2', 'name': 'Song Two', 'albumCid': 'a1', 'artists': <Object?>['A']},
          <String, Object?>{'cid': 's3', 'name': 'Song Three', 'albumCid': 'a2', 'artists': <Object?>['B']},
        ],
      });
    }
    if (uri.path == '/api/albums') {
      if (albumsStatus != 200) {
        return const SirenHttpResult(statusCode: 500, bytes: <int>[]);
      }
      return _json(<String, Object?>{
        'code': 0,
        'data': emptyCatalog ? <Object?>[] : <Object?>[
          <String, Object?>{
            'cid': 'a1',
            'name': 'Album One',
            'artistes': <Object?>['A'],
            'coverUrl': 'https://cover.test/a1.jpg',
          },
          <String, Object?>{
            'cid': 'a2',
            'name': 'Album Two',
            'artistes': <Object?>['B'],
            'coverUrl': 'https://cover.test/a2.jpg',
          },
        ],
      });
    }
    if (uri.path.startsWith('/api/song/')) {
      final String id = uri.path.substring('/api/song/'.length);
      return _json(<String, Object?>{
        'code': 0,
        'data': <String, Object?>{
          'name': 'Song ' + id,
          'sourceUrl': sourceFor(id),
          'lyricUrl': lyricFor(id),
        },
      });
    }
    if (uri.path == '/api/album/a1/detail') {
      if (albumDetailStatus != 200) {
        return _json(<String, Object?>{'code': 500, 'msg': '服务异常'});
      }
      return _json(<String, Object?>{
        'code': 0,
        'data': <String, Object?>{
          'name': albumName,
          'coverUrl': 'https://cover.test/a1.jpg',
          'artistes': <Object?>['A'],
          'songs': <Object?>[
            <String, Object?>{'cid': 's1', 'name': 'Song One', 'artistes': <Object?>['A']},
            <String, Object?>{'cid': 's2', 'name': 'Song Two', 'artistes': <Object?>['A']},
          ],
        },
      });
    }
    if (uri.path == '/api/album/a2/detail') {
      return _json(<String, Object?>{
        'code': 0,
        'data': <String, Object?>{
          'name': 'Album Two',
          'coverUrl': 'https://cover.test/a2.jpg',
          'artistes': <Object?>['B'],
          'songs': <Object?>[
            <String, Object?>{'cid': 's3', 'name': 'Song Three', 'artistes': <Object?>['B']},
          ],
        },
      });
    }
    if (uri.path.endsWith('.lrc')) {
      if (lyricStatus != 200) {
        return const SirenHttpResult(statusCode: 500, bytes: <int>[]);
      }
      return _text(lyricText);
    }
    return const SirenHttpResult(statusCode: 404, bytes: <int>[]);
  }

  SirenRepository repository() {
    return SirenRepository(baseUri: Uri.parse('https://example.test'), get: handle);
  }
}

BasicController _controller(_Server server, _FakeAudio audio, {bool dark = true}) {
  return BasicController(audio: audio, repository: server.repository(), dark: dark);
}

void main() {
  group('boot / 曲库（Qt MusicSiren.cpp:36-88）', () {
    test('成功：状态文案逐字、phase=library、曲库可用', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      expect(controller.state.phase, BasicPhase.boot);
      await controller.boot();
      await _settle();

      expect(controller.state.phase, BasicPhase.library);
      expect(controller.state.loading, isFalse);
      expect(controller.state.catalogLoaded, isTrue);
      expect(controller.state.status, '已加载塞壬唱片曲库：3 首 / 2 张专辑');
      expect(controller.state.error, '');
      expect(controller.state.songs.length, 3);
      expect(controller.state.albums.length, 2);
      expect(controller.state.albums.first.songs.length, 2, reason: '曲库阶段按 albumCid 归组');
    });

    test('失败：读取失败文案 + error 上屏，retry 后恢复', () async {
      final _Server server = _Server()..songsStatus = 500;
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.boot();
      await _settle();

      expect(controller.state.phase, BasicPhase.library);
      expect(controller.state.loading, isFalse);
      expect(controller.state.catalogLoaded, isFalse);
      expect(controller.state.status, '塞壬唱片曲库读取失败：塞壬唱片请求失败（HTTP 500）');
      expect(controller.state.error, '塞壬唱片请求失败（HTTP 500）');
      expect(controller.state.songs, isEmpty);

      server.songsStatus = 200;
      await controller.retry();
      await _settle();

      expect(controller.state.catalogLoaded, isTrue);
      expect(controller.state.status, '已加载塞壬唱片曲库：3 首 / 2 张专辑');
      expect(controller.state.error, '');
    });

    test('空曲库：0 首 / 0 张专辑，空态不报错', () async {
      final _Server server = _Server()..emptyCatalog = true;
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.boot();
      await _settle();

      expect(controller.state.status, '已加载塞壬唱片曲库：0 首 / 0 张专辑');
      expect(controller.state.songs, isEmpty);
      expect(controller.state.albums, isEmpty);
      expect(controller.state.error, '');
    });

    test('未加载时搜索只提示"塞壬唱片曲库尚未加载"，不编造结果', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.setQuery('song');
      expect(controller.state.status, sirenLibraryUnloadedStatus);
      expect(controller.state.songs, isEmpty);
    });
  });

  group('setQuery（Qt MusicSiren.cpp:100-124 / :181-183）', () {
    test('命中数 = 可见歌曲 + 可见专辑；无命中给"没有匹配的音乐"；清空恢复曲库文案', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.setQuery('song one');
      expect(controller.state.query, 'song one');
      expect(controller.state.songs.length, 1);
      expect(controller.state.albums, isEmpty);
      expect(controller.state.status, '找到 1 条结果');

      await controller.setQuery('album');
      expect(controller.state.songs.length, 2, reason: 'album 字段命中 s1/s2 的专辑名');
      expect(controller.state.albums.length, 2, reason: '专辑名/艺人命中');
      expect(controller.state.status, '找到 4 条结果');

      await controller.setQuery('zzz');
      expect(controller.state.songs, isEmpty);
      expect(controller.state.albums, isEmpty);
      expect(controller.state.status, '没有匹配的音乐');

      await controller.setQuery('');
      expect(controller.state.status, '已加载塞壬唱片曲库：3 首 / 2 张专辑');
      expect(controller.state.songs.length, 3);
    });
  });

  group('openAlbum（siren.mjs:298-307 / :414-439）', () {
    test('成功：phase=detail、文案"已打开：…"、曲目来自 detail', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      final SirenAlbum catalogAlbum = controller.state.albums.firstWhere((SirenAlbum album) => album.id == 'a1');
      await controller.openAlbum(catalogAlbum);
      await _settle();

      expect(controller.state.phase, BasicPhase.detail);
      expect(controller.state.loading, isFalse);
      expect(controller.state.album?.id, 'a1');
      expect(controller.state.album?.name, 'Album One');
      expect(controller.state.album?.songCount, 2);
      expect(controller.state.songs.map((SirenSong song) => song.id).toList(), <String>['s1', 's2']);
      expect(controller.state.status, '已打开：Album One');
    });

    test('失败："读取失败：" + 真实错误，phase 仍是 detail 便于重试', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      server.albumDetailStatus = 500;
      final SirenAlbum catalogAlbum = controller.state.albums.firstWhere((SirenAlbum album) => album.id == 'a1');
      await controller.openAlbum(catalogAlbum);
      await _settle();

      expect(controller.state.loading, isFalse);
      expect(controller.state.error, '塞壬唱片返回 500：服务异常');
      expect(controller.state.status, '读取失败：塞壬唱片返回 500：服务异常');
      expect(controller.state.phase, BasicPhase.detail);
    });
  });

  group('openSong / 播放（siren.mjs:482-495；MusicPlayer.cpp:289/:429）', () {
    test('选曲：队列来自专辑详情、fresh 直链、prepare→play→playbackStarted', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openAlbum(controller.state.albums.firstWhere((SirenAlbum album) => album.id == 'a1'));
      await _settle();

      final SirenSong song = controller.state.songs.firstWhere((SirenSong item) => item.id == 's2');
      await controller.openSong(song);
      await _settle();

      expect(controller.state.phase, BasicPhase.detail);
      expect(controller.state.song?.id, 's2');
      expect(controller.state.queue.map((SirenSong item) => item.id).toList(), <String>['s1', 's2']);
      expect(controller.state.queueIndex, 1);
      expect(controller.state.song?.sourceUrl, 'https://file.test/s2.flac',
          reason: 'sourceUrl 由播放前的 fresh /api/song/s2 提供，不是曲库缓存');
      expect(audio.calls, contains('prepare:https://file.test/s2.flac:1'));
      expect(audio.calls, contains('play:1'));
      expect(controller.state.playerStatus, '正在播放：Song Two');
      expect(controller.state.playing, isFalse, reason: 'playing 只来自 native 回报');

      audio.emit(const BasicAudioState(playing: true, positionMs: 0, durationMs: 10000, generation: 1));
      controller.pumpForTest(0.2);
      expect(controller.state.playing, isTrue);
    });

    test('上游无直链：播放失败文案就是 sirenNoSourceMessage，且不调 prepare', () async {
      final _Server server = _Server()..sourceFor = ((String id) => '');
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.openSong(controller.state.songs.first);
      await _settle();

      expect(controller.state.playbackError, sirenNoSourceMessage);
      expect(controller.state.playerStatus, sirenNoSourceMessage);
      expect(audio.calls.where((String call) => call.startsWith('prepare:')), isEmpty);
    });

    test('进度只认 native：连拍多次 pump 不产生 position；native 回报后原样上屏', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openSong(controller.state.songs.first);
      await _settle();

      for (int i = 1; i <= 5; i += 1) {
        controller.pumpForTest(0.1 * i);
      }
      expect(controller.state.positionMs, 0, reason: '没有 native 回报就没有进度');
      expect(controller.state.progressFraction, 0);

      audio.emit(const BasicAudioState(
        playing: true,
        positionMs: 1200,
        durationMs: 10000,
        generation: 1,
      ));
      controller.pumpForTest(0.6);
      expect(controller.state.positionMs, 1200);
      expect(controller.state.durationMs, 10000);
      expect(controller.state.progressFraction, closeTo(0.12, 0.0001));
    });
  });

  group('selectSong / playSong（choose≠play：Qt MusicLibrary.cpp:282-394 / :943-957）', () {
    test('selectSong：只选中（详情+目录高亮），不取直链、不 prepare、不换队列、不改文案', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openAllSirenSongs();
      await _settle();

      final String statusBefore = controller.state.status;
      final int serverCallsBefore = server.calls.length;
      audio.clearCalls();

      final SirenSong song = controller.state.songs[1];
      await controller.selectSong(song);
      await _settle();

      expect(controller.state.phase, BasicPhase.detail);
      expect(controller.state.song?.id, song.id);
      expect(controller.state.directory?.index, 1, reason: '目录内选择同步位置（Qt MusicDirectory.cpp:302-319）');
      expect(controller.state.status, statusBefore, reason: 'choose 不改写状态栏文案');
      expect(audio.calls, isEmpty, reason: '不 prepare / 不 play');
      expect(controller.state.queue, isEmpty, reason: '不替换播放队列');
      expect(controller.state.playing, isFalse);
      expect(
        server.calls.skip(serverCallsBefore).where((Uri uri) => uri.path.startsWith('/api/song/')),
        isEmpty,
        reason: '选中不读取播放直链（Qt choose 只读详情/封面）',
      );
    });

    test('播放中选中另一首：选择保留，播放器不被中断/不重新 prepare', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.playSong(controller.state.songs[0]);
      await _settle();
      expect(controller.state.song?.id, 's1');
      expect(controller.state.queue.map((SirenSong item) => item.id).toList(), <String>['s1', 's2', 's3']);
      audio.clearCalls();
      final int serverCallsBefore = server.calls.length;

      await controller.selectSong(controller.state.songs[1]);
      await _settle();

      expect(controller.state.song?.id, 's2', reason: '选择身份归选择独占');
      expect(controller.state.queueIndex, 0, reason: '播放队列与播放位置原样保留');
      expect(audio.calls, isEmpty, reason: '选中不碰音频端口');
      expect(
        server.calls.skip(serverCallsBefore).where((Uri uri) => uri.path.startsWith('/api/song/')),
        isEmpty,
      );

      // tick / 暂停 / seek 之类的播放器状态刷新不得把选择抢回正在播放的 s1：
      // audio 状态变化 → controller.pumpForTest → MusicPlayer.tick 会 _emit（mediaState
      // 变了）→ _onPlayerChanged → _syncSongFromPlayer；旧实现这里会把 _song 改回 s1。
      await controller.selectSong(controller.state.songs[2]);
      expect(controller.state.song?.id, 's3');
      audio.emit(const BasicAudioState(
        playing: true,
        positionMs: 0,
        durationMs: 10000,
        generation: 1,
      ));
      controller.pumpForTest(0.2);
      expect(controller.state.song?.id, 's3', reason: '播放器没换曲，状态刷新不得覆盖选择');
      expect(controller.state.playing, isTrue);
      expect(controller.state.queueIndex, 0, reason: '播放位置仍是 s1');
    });

    test('播放器真的换曲时选择跟随（_playingSongId 只在曲目 id 变化时生效）', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.playSong(controller.state.songs[0]);
      await _settle();
      await controller.next();
      await _settle();
      expect(controller.state.song?.id, 's2', reason: 'next 换曲后选择跟随播放器');

      await controller.selectSong(controller.state.songs[0]);
      await _settle();
      expect(controller.state.song?.id, 's1');

      await controller.next();
      await _settle();
      expect(controller.state.song?.id, 's3', reason: '队列推进到 s3；旧选择 s1 不阻止跟随');
    });

    test('playSong 每次播放都 fresh 读 /api/song；openSong 是它的历史别名', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.openSong(controller.state.songs[0]);
      await _settle();
      await controller.playSong(controller.state.songs[0]);
      await _settle();

      expect(
        server.calls.where((Uri uri) => uri.path == '/api/song/s1').length,
        2,
        reason: '直链带时效签名，每次播放都要 fresh 读（siren.mjs:293-296）',
      );
      final List<String> prepares = audio.calls
          .where((String call) => call.startsWith('prepare:https://file.test/s1.flac:'))
          .toList();
      expect(prepares.length, 2, reason: 'openSong 别名与 playSong 各 prepare 一次');
      expect(
        prepares.map((String call) => call.split(':').last).toSet().length,
        2,
        reason: '两次播放的代数不同，证明播放器确实重新走了 prepare（不是复用同一 URL/同一代）',
      );
    });
  });

  group('歌词（lyrics_controller.dart:197-268；Qt LyricsController.cpp:281）', () {
    test('歌词就绪后 index 随 native position 变化', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openSong(controller.state.songs.firstWhere((SirenSong item) => item.id == 's1'));
      await _settle();

      expect(controller.state.lyricStatus, 'ready');
      expect(controller.state.lyrics.length, 3);
      expect(controller.state.lyricIndex, 0, reason: 'position 0 命中第一行');

      audio.emit(const BasicAudioState(playing: true, positionMs: 1500, durationMs: 10000, generation: 1));
      controller.pumpForTest(0.2);
      expect(controller.state.positionMs, 1500);
      expect(controller.state.lyricIndex, 1);

      audio.emit(const BasicAudioState(playing: true, positionMs: 6000, durationMs: 10000, generation: 1));
      controller.pumpForTest(0.3);
      expect(controller.state.lyricIndex, 2);

      audio.emit(const BasicAudioState(playing: true, positionMs: 9000, durationMs: 10000, generation: 1));
      controller.pumpForTest(0.4);
      expect(controller.state.lyricIndex, 2, reason: '最后一行保持到结束');
    });

    test('seekToFraction：下发 seek + 立即重算 index，但 position 仍等 native 回报', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openSong(controller.state.songs.firstWhere((SirenSong item) => item.id == 's1'));
      await _settle();

      audio.emit(const BasicAudioState(playing: true, positionMs: 0, durationMs: 10000, generation: 1));
      controller.pumpForTest(0.2);
      expect(controller.state.lyricIndex, 0);

      await controller.seekToFraction(0.5);

      expect(audio.calls, contains('seek:5000:1'), reason: '比例 × native 时长 = 5000ms');
      expect(controller.state.lyricIndex, 2, reason: 'seek 后立即按目标位置重算');
      expect(controller.state.positionMs, 0, reason: '本地绝不先把 position 改成 5000');

      audio.emit(const BasicAudioState(playing: true, positionMs: 5000, durationMs: 10000, generation: 1));
      controller.pumpForTest(0.3);
      expect(controller.state.positionMs, 5000);
    });

    test('歌词资源 500 → lyricStatus=empty，但 message 是真实错误而不是"暂无歌词"', () async {
      final _Server server = _Server()..lyricStatus = 500;
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openSong(controller.state.songs.first);
      await _settle();

      expect(controller.state.lyricStatus, 'empty');
      expect(controller.state.lyricMessage, '塞壬唱片资源请求失败（HTTP 500）');
      expect(controller.state.lyrics, isEmpty);
    });

    test('没有歌词地址 → empty + "暂无歌词"', () async {
      final _Server server = _Server()..lyricFor = ((String id) => '');
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openSong(controller.state.songs.first);
      await _settle();

      expect(controller.state.lyricStatus, 'empty');
      expect(controller.state.lyricMessage, sirenEmptyLyricsMessage);
      expect(controller.state.lyrics, isEmpty);
    });

    test('无时间轴文本 → plain（"此歌词没有时间信息"由域控制器给）', () async {
      final _Server server = _Server()..lyricText = '纯文本歌词';
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openSong(controller.state.songs.first);
      await _settle();

      expect(controller.state.lyricStatus, 'plain');
      expect(controller.state.lyrics, isEmpty);
      expect(controller.state.lyricIndex, -1);
    });

    test('换曲窗口：播放器已换 current、新歌词还没到，不得再发布上一首的歌词', () async {
      // Qt 在 MusicPlayer::play 内同步 current = track; lyrics.clear(); 之后才 emit
      // （Qt/src/MusicPlayer.cpp:282-290），所以 Qt 侧不存在"新标题 + 旧歌词"的窗口；
      // 本移植的歌词文档在控制器侧、取词异步，窗口在 play 与 _startPlayback 之间。
      final _Server server = _Server();
      final Completer<void> gate = Completer<void>();
      server.hold = (Uri uri) {
        if (uri.path.endsWith('s2.lrc')) {
          return gate.future;
        }
        return Future<void>.value();
      };
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.playSong(controller.state.songs[0]);
      await _settle();
      expect(controller.state.lyricTrackKey, 'siren:s1', reason: '文档身份 = provider:id');
      expect(controller.state.lyrics.length, 3);

      // 采样 play() 自己的同步发布窗口。真实次序是：play 先改队列
      // （queue.replace/selectTrack/select，lib/domain/player/music_player.dart:363-367），
      // 队列每次变更经 queue.addListener(_emit)（同文件 :210）同步发布——此刻
      // _player.current 还是 s1，而 playSong 已把 _song 写成 s2、queue.replace 又把
      // index 置 -1，所以 playingSong 退到 _song，投影标题已经是 s2；
      // 之后 :376/:381 才换 current 并再发布一次。被采样到的「s2 标题 + s1 三行」
      // 就出现在前一种发布里，门控必须同时比较投影身份（_publish 的 lyricsCurrent）。
      final List<BasicViewState> seen = <BasicViewState>[];
      void observe() => seen.add(controller.state);
      controller.addListener(observe);
      await controller.playSong(controller.state.songs[1]);
      controller.removeListener(observe);
      final List<BasicViewState> s2 = seen
          .where((BasicViewState state) => state.playingSong?.id == 's2')
          .toList();
      expect(s2, isNotEmpty, reason: 'play 换 current 时必须同步发布一次 s2 状态');
      expect(
        s2.where((BasicViewState state) => state.lyrics.isNotEmpty),
        isEmpty,
        reason: 's2 的标题下不得出现 s1 的三行（_lyricsModel 用 playingSong 取标题、state.lyrics 取行）',
      );
      expect(s2.first.lyricTrackKey, '');
      expect(s2.first.lyricStatus, 'idle');
      await _settle();

      expect(controller.state.song?.id, 's2');
      expect(controller.state.queueIndex, 1);
      expect(
        controller.state.lyrics,
        isEmpty,
        reason: 's1 的三行不得挂到 s2 的标题下（_lyricsModel 用 playingSong 取标题、state.lyrics 取行）',
      );
      expect(controller.state.lyricIndex, -1);
      expect(controller.state.lyricStatus, 'idle');
      expect(controller.state.lyricTrackKey, '');

      gate.complete();
      await _settle();
      expect(controller.state.lyricTrackKey, 'siren:s2');
      expect(controller.state.lyricStatus, 'ready');
      expect(controller.state.lyrics.length, 3);
    });

    test('选中不是播放：播放 s1 时选中 s2 不改歌词身份/面板（选择不碰播放器）', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.playSong(controller.state.songs[0]);
      await _settle();
      expect(controller.state.lyricTrackKey, 'siren:s1');

      await controller.selectSong(controller.state.songs[1]);
      await _settle();

      expect(controller.state.song?.id, 's2', reason: '选择推进到 s2');
      expect(controller.state.playingSong?.id, 's1', reason: '播放条仍读播放器当前行');
      expect(controller.state.lyricTrackKey, 'siren:s1', reason: '歌词仍属于正在播放的 s1');
      expect(controller.state.lyrics.length, 3);
      expect(controller.state.lyricStatus, 'ready');
    });

    test('next 的队列相位：新标题已上屏、current 还是上一首时不得发布旧歌词', () async {
      // 与上一条同源：play 先改队列再换 current
      // （lib/domain/player/music_player.dart:363-367，队列变更经 queue.addListener(_emit)
      // 同步发布，同文件 :210），而 next 走的是 queue.navigate → play 同一条路。
      // 只比较 _player.current 的门控在队列相位上会放过「s2 标题 + s1 三行」。
      final _Server server = _Server();
      final Completer<void> gate = Completer<void>();
      server.hold = (Uri uri) {
        if (uri.path.endsWith('s2.lrc')) {
          return gate.future;
        }
        return Future<void>.value();
      };
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.playSong(controller.state.songs[0]);
      await _settle();
      expect(controller.state.lyricTrackKey, 'siren:s1');
      expect(controller.state.lyrics.length, 3);

      final List<BasicViewState> seen = <BasicViewState>[];
      void observe() => seen.add(controller.state);
      controller.addListener(observe);
      await controller.next();
      controller.removeListener(observe);

      final List<BasicViewState> s2 = seen
          .where((BasicViewState state) => state.playingSong?.id == 's2')
          .toList();
      expect(s2, isNotEmpty, reason: '队列前进时 playingSong 必须已经指向 s2');
      expect(
        s2.where((BasicViewState state) => state.lyrics.isNotEmpty),
        isEmpty,
        reason: 's2 的标题下不得出现 s1 的三行（_lyricsModel 用 playingSong 取标题、state.lyrics 取行）',
      );
      expect(s2.first.lyricTrackKey, '');
      expect(s2.first.lyricStatus, 'idle');

      await _settle();
      expect(controller.state.song?.id, 's2');
      expect(controller.state.queueIndex, 1);
      expect(controller.state.lyrics, isEmpty);
      expect(controller.state.lyricTrackKey, '');

      gate.complete();
      await _settle();
      expect(controller.state.lyricTrackKey, 'siren:s2');
      expect(controller.state.lyricStatus, 'ready');
      expect(controller.state.lyrics.length, 3);
    });
  });

  group('导航（唯一 authority）', () {
    test('openLyrics 需要有当前曲；closeLyrics 回到 detail；back 回 library 但保留播放曲', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.openLyrics();
      expect(controller.state.phase, BasicPhase.library, reason: '没有当前曲目不允许进歌词页');

      await controller.openSong(controller.state.songs.first);
      await _settle();
      expect(controller.state.phase, BasicPhase.detail);

      await controller.openLyrics();
      expect(controller.state.phase, BasicPhase.lyrics);

      await controller.closeLyrics();
      expect(controller.state.phase, BasicPhase.detail);

      await controller.openLyrics();
      await controller.back();
      expect(controller.state.phase, BasicPhase.detail, reason: 'back 在歌词页等同 closeLyrics');

      await controller.back();
      expect(controller.state.phase, BasicPhase.library);
      expect(controller.state.album, isNull, reason: '专辑详情被关闭');
      expect(controller.state.song?.id, 's1', reason: '正在播放的歌不因返回而丢失');
    });
  });

  group('传输控制（MusicPlayer 状态机）', () {
    Future<BasicController> started(_Server server, _FakeAudio audio) async {
      final BasicController controller = _controller(server, audio);
      await controller.boot();
      await _settle();
      await controller.openSong(controller.state.songs.firstWhere((SirenSong item) => item.id == 's1'));
      await _settle();
      audio.emit(const BasicAudioState(playing: true, positionMs: 0, durationMs: 10000, generation: 1));
      controller.pumpForTest(0.2);
      return controller;
    }

    test('togglePlay 在播放中下发 pause，在暂停时下发 play', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = await started(server, audio);
      addTearDown(controller.dispose);
      audio.clearCalls();

      await controller.togglePlay();
      expect(audio.calls, contains('pause:1'));

      audio.emit(const BasicAudioState(playing: false, positionMs: 0, durationMs: 10000, generation: 1));
      controller.pumpForTest(0.3);
      await controller.togglePlay();
      expect(audio.calls, contains('play:1'));
    });

    test('next/previous 推进队列并重新 fresh 解析音源', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = await started(server, audio);
      addTearDown(controller.dispose);

      await controller.next();
      await _settle();
      expect(controller.state.queueIndex, 1);
      expect(controller.state.song?.id, 's2');
      expect(audio.calls, contains('prepare:https://file.test/s2.flac:2'));

      await controller.previous();
      await _settle();
      expect(controller.state.queueIndex, 0);
      expect(controller.state.song?.id, 's1');
    });

    test('dispose 后不再响应 native 状态，也不 dispose B 的音频端口', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = await started(server, audio);
      controller.dispose();

      expect(() {
        audio.emit(const BasicAudioState(playing: true, positionMs: 3000, durationMs: 10000, generation: 1));
      }, returnsNormally);
      expect(audio.calls, isNot(contains('dispose')), reason: 'BasicAudioPort 由组合根 lane D 持有');
    });

    test('dark 跟随构造参数（基础版不做主题切换）', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio, dark: false);
      addTearDown(controller.dispose);
      await controller.boot();
      expect(controller.state.dark, isFalse);
    });
  });

  group('世代丢弃（Qt/src/MusicApi.cpp:98-100：valid 失败不进 callback）', () {
    test('迟到的曲库响应整份丢弃，且 loading 保持（Qt MusicSiren.cpp:52-56）', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final List<Completer<SirenHttpResult>> songGates = <Completer<SirenHttpResult>>[];
      final List<Completer<SirenHttpResult>> albumGates = <Completer<SirenHttpResult>>[];
      server.override = (Uri uri) {
        final Completer<SirenHttpResult> gate = Completer<SirenHttpResult>();
        if (uri.path == '/api/songs') {
          songGates.add(gate);
        } else {
          albumGates.add(gate);
        }
        return gate.future;
      };
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      unawaited(controller.boot());
      await _settle();
      expect(songGates.length, 1);
      expect(albumGates.length, 1);

      // 第二次加载（retry）让第一代过期。
      unawaited(controller.retry());
      await _settle();
      expect(songGates.length, 2);
      expect(albumGates.length, 2);

      songGates[0].complete(_json(<String, Object?>{'code': 0, 'data': <Object?>[
        <String, Object?>{'cid': 'old', 'name': 'Old', 'albumCid': 'a1', 'artists': <Object?>['A']},
      ]}));
      albumGates[0].complete(_json(<String, Object?>{'code': 0, 'data': <Object?>[
        <String, Object?>{'cid': 'a1', 'name': 'Old Album', 'artistes': <Object?>['A']},
      ]}));
      await _settle();

      expect(controller.state.songs, isEmpty, reason: '迟到的一代不许写入状态');
      expect(controller.state.loading, isTrue, reason: 'Qt 的 valid 失败分支不复位 loading');

      songGates[1].complete(_json(<String, Object?>{'code': 0, 'data': <Object?>[
        <String, Object?>{'cid': 's1', 'name': 'Song One', 'albumCid': 'a1', 'artists': <Object?>['A']},
      ]}));
      albumGates[1].complete(_json(<String, Object?>{'code': 0, 'data': <Object?>[
        <String, Object?>{'cid': 'a1', 'name': 'Album One', 'artistes': <Object?>['A']},
      ]}));
      await _settle();

      expect(controller.state.songs.single.id, 's1');
      expect(controller.state.loading, isFalse);
      expect(controller.state.status, '已加载塞壬唱片曲库：1 首 / 1 张专辑');
    });

    test('迟到的专辑详情不覆盖后一次打开的结果', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      final List<Completer<SirenHttpResult>> gates = <Completer<SirenHttpResult>>[];
      server.override = (Uri uri) {
        final Completer<SirenHttpResult> gate = Completer<SirenHttpResult>();
        gates.add(gate);
        return gate.future;
      };

      final SirenAlbum a1 = controller.state.albums.firstWhere((SirenAlbum album) => album.id == 'a1');
      final SirenAlbum a2 = controller.state.albums.firstWhere((SirenAlbum album) => album.id == 'a2');

      unawaited(controller.openAlbum(a1));
      await _settle();
      unawaited(controller.openAlbum(a2));
      await _settle();
      expect(gates.length, 2);

      gates[0].complete(_json(<String, Object?>{'code': 0, 'data': <String, Object?>{
        'name': 'Album One (late)',
        'artistes': <Object?>['A'],
        'songs': <Object?>[],
      }}));
      await _settle();

      expect(controller.state.album?.id, 'a2', reason: '迟到的 a1 详情不许抢回页面');
      expect(controller.state.loading, isTrue);

      gates[1].complete(_json(<String, Object?>{'code': 0, 'data': <String, Object?>{
        'name': 'Album Two',
        'artistes': <Object?>['B'],
        'songs': <Object?>[
          <String, Object?>{'cid': 's3', 'name': 'Song Three', 'artistes': <Object?>['B']},
        ],
      }}));
      await _settle();

      expect(controller.state.album?.id, 'a2');
      expect(controller.state.album?.name, 'Album Two');
      expect(controller.state.songs.single.id, 's3');
      expect(controller.state.loading, isFalse);
    });
  });

  // Qt/src/MusicSiren.cpp:193-246（openSirenAllSongs）、MusicDirectory.cpp:302-319
  // （selectDirectory 先写 index 再 choose）、:417-452（leaveDirectory 返回父目录）。
  group('虚拟目录（全部歌曲）', () {
    test('openAllSirenSongs：只选中第一首，不 prepare、不 play、不动队列', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      audio.clearCalls();

      await controller.openAllSirenSongs();

      expect(controller.state.phase, BasicPhase.library);
      expect(controller.state.status, '已打开：全部歌曲');
      expect(controller.state.directory?.id, 'siren-all');
      expect(controller.state.directory?.songs.length, 3);
      expect(controller.state.directory?.index, 0);
      expect(controller.state.song?.id, 's1');
      expect(controller.state.albums, isEmpty);
      expect(controller.state.queue, isEmpty);
      expect(controller.state.playing, isFalse);
      expect(
        audio.calls,
        isEmpty,
        reason: 'Qt 这里只 choose：play() 只在用户按播放时才 replaceQueue（MusicLibrary.cpp:943-957）',
      );
    });

    test('目录内选曲：队列取目录顺序，directory.index 跟着选中行', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openAllSirenSongs();
      audio.clearCalls();

      await controller.openSong(controller.state.songs[1]);
      await _settle();

      expect(controller.state.phase, BasicPhase.detail);
      expect(
        controller.state.queue.map((SirenSong song) => song.id).toList(),
        <String>['s1', 's2', 's3'],
        reason: 'Qt directorySource()：目录内播放队列就是目录曲目（MusicLibrary.cpp:975-984）',
      );
      expect(controller.state.queueIndex, 1);
      expect(controller.state.directory?.index, 1, reason: 'selectDirectory 先写 index 再 choose');
      expect(audio.calls, contains('prepare:https://file.test/s2.flac:1'));
      expect(audio.calls, contains('play:1'));
      expect(controller.state.playerStatus, '正在播放：Song Two');
      expect(controller.state.playing, isFalse, reason: 'playing 只认 native 读数');
    });

    test('目录内返回上一级：回资料库根，队列不中断', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openAllSirenSongs();

      await controller.back();

      expect(controller.state.directory, isNull);
      expect(controller.state.phase, BasicPhase.library);
      expect(controller.state.status, '已返回：塞壬唱片');
      expect(controller.state.songs.length, 3);
      expect(controller.state.song?.id, 's1', reason: '返回不换当前曲目');
    });

    test('目录内搜索离开目录（Qt/src/MusicSiren.cpp:184-188）', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openAllSirenSongs();

      await controller.setQuery('Song Two');

      expect(controller.state.directory, isNull);
      expect(controller.state.songs.single.id, 's2');
      expect(controller.state.status, '找到 1 条结果');
    });

    test('未加载曲库时不造目录（Qt :194-197）', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.openAllSirenSongs();

      expect(controller.state.directory, isNull);
      expect(controller.state.songs, isEmpty);
      expect(controller.state.status, sirenLibraryUnloadedStatus);
      expect(audio.calls, isEmpty);
    });
  });

  group('播放身份（Qt/src/MusicDirectory.cpp:455-503 followPlayback）', () {
    test('没播放时 playingTrack 为 null；playingSong 的冻结回退不受影响', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.selectSong(controller.state.songs[1]);
      await _settle();

      expect(controller.state.song?.id, 's2');
      expect(
        controller.state.playingSong?.id,
        's2',
        reason: 'playingSong 的回退是 basic_selection_test.dart:632-646 冻结的历史语义，不在本 lane',
      );
      expect(
        controller.state.playingTrack,
        isNull,
        reason: '空队列时不许把浏览选区当成正在播放的曲目（124/121 只能用 playingTrack）',
      );
      expect(audio.calls, isEmpty, reason: 'selectSong 不取直链、不 prepare、不 play');

      // 纯模型：下标越界（replace/越界后的瞬态）同样是「没有在播放」。
      final BasicViewState invalidIndex = BasicViewState(
        song: controller.state.songs[1],
        queue: <SirenSong>[controller.state.songs[0]],
        queueIndex: 3,
      );
      expect(
        invalidIndex.playingTrack,
        isNull,
        reason: 'queueIndex 越界时也不许把浏览选区当成播放曲目',
      );
      expect(
        invalidIndex.playingSong?.id,
        's2',
        reason: '镜像 basic_selection_test.dart:638-646 的冻结回退（越界仍退回选中项）',
      );
    });

    test('openLyrics：没有真实播放时不进歌词页，也不带走选中项', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.selectSong(controller.state.songs.first);
      await _settle();
      await controller.openLyrics();

      expect(
        controller.state.phase,
        BasicPhase.detail,
        reason: 'Qt/src/NativeHudController.cpp:311 先判 player.current 非空',
      );
      expect(controller.state.song?.id, 's1');
      expect(controller.state.playingTrack, isNull);
      expect(controller.state.lyrics, isEmpty);
      expect(controller.state.directory, isNull);
    });

    test('openLyrics：播放 A、选中 B 时以 A 打开歌词，并建「播放队列」目录跟随', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.playSong(controller.state.songs[0]);
      await _settle();
      await controller.selectSong(controller.state.songs[1]);
      await _settle();
      expect(controller.state.song?.id, 's2', reason: '浏览选区已经是 s2');

      await controller.openLyrics();
      await _settle();

      expect(controller.state.phase, BasicPhase.lyrics);
      expect(controller.state.song?.id, 's1', reason: 'Qt :314 followPlayback 把选中带到播放曲目');
      expect(controller.state.playingTrack?.id, 's1');
      expect(
        controller.state.lyricTrackKey,
        'siren:s1',
        reason: '歌词文档身份与面板标题同源，不出现 titleB/lyricsA',
      );
      expect(controller.state.lyrics.length, 3);

      final BasicDirectory directory = controller.state.directory!;
      expect(directory.key, 'playback:queue', reason: 'Qt :476 key');
      expect(directory.id, '', reason: 'Qt :477 id 是空串');
      expect(directory.title, '播放队列');
      expect(directory.kind, 'playlist');
      expect(directory.virtual, isTrue);
      expect(
        <String>[for (final SirenSong song in directory.songs) song.id],
        <String>['s1', 's2', 's3'],
        reason: 'Qt :483-486 songs = player.queue.items()，顺序原样',
      );
      expect(
        directory.index,
        0,
        reason: 'Qt :496 selectDirectory(index) 把高亮落在播放曲目',
      );
      expect(controller.state.directoryInfo, isFalse);

      await controller.closeLyrics();
      expect(controller.state.phase, BasicPhase.detail);
      expect(controller.state.song?.id, 's1');
      expect(controller.state.directory?.key, 'playback:queue');
    });

    test('openLyrics：播放曲目已在目录里时只挪高亮，不新建目录', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.openAllSirenSongs();
      final BasicDirectory opened = controller.state.directory!;
      await controller.playSong(opened.songs[0]);
      await _settle();
      await controller.selectSong(controller.state.songs[2]);
      await _settle();
      expect(controller.state.song?.id, 's3');

      await controller.openLyrics();
      await _settle();

      expect(controller.state.directory?.key, opened.key, reason: '目录没被换成播放队列（Qt :464-465 命中分支）');
      expect(controller.state.directory?.songs.length, opened.songs.length);
      expect(controller.state.directory?.index, 0, reason: 'Qt :496 高亮落在播放曲目那一行');
      expect(controller.state.song?.id, 's1');
      expect(controller.state.phase, BasicPhase.lyrics);
      expect(controller.state.lyricTrackKey, 'siren:s1');
    });

    test('播放中迟到的详情只按 id 落地，不覆盖后一次选中（原 _songGeneration 的职责）', () async {
      // Qt 用 alive(token, &m_selectionGeneration) 决定要不要 current = value
      // （Qt/src/MusicLibrary.cpp:326-328 / :365）。本 lane 的 selectSong 不发详情
      // 请求，详情只能落到自己那一行，所以没有选择世代号也不会串标题。
      final _Server server = _Server();
      final Completer<void> gate = Completer<void>();
      server.hold = (Uri uri) {
        if (uri.path == '/api/song/s1') {
          return gate.future;
        }
        return Future<void>.value();
      };
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();

      await controller.playSong(controller.state.songs[0]);
      await _settle();
      await controller.selectSong(controller.state.songs[1]);
      await _settle();
      expect(controller.state.song?.id, 's2');
      expect(controller.state.queueIndex, 0, reason: '播放器仍在 s1 那一行');

      gate.complete();
      await _settle();

      expect(controller.state.song?.id, 's2', reason: '迟到的 s1 详情不许改写选择');
      expect(controller.state.queueIndex, 0);
      expect(controller.state.playingTrack?.id, 's1');
      expect(controller.state.lyricTrackKey, 'siren:s1', reason: '歌词属于正在播放的 s1');
      expect(controller.state.lyrics.length, 3);
      expect(audio.calls, contains('prepare:https://file.test/s1.flac:1'));
    });

    test('播放到结尾：ended 序号经 mediaState 驱动队列前进，歌词身份跟到下一首', () async {
      // "ended" 不是死字段：它由 _endedSerialFor 写进 _mediaState（Qt
      // AudioPlayer.cpp:430-443 的键集），MusicPlayer.tick 读到新序号后走
      // onEnd ?? next(1, true)（lib/domain/player/music_player.dart:397-414）。
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.playSong(controller.state.songs[0]);
      await _settle();
      expect(controller.state.lyricTrackKey, 'siren:s1');

      audio.emit(const BasicAudioState(
        playing: true,
        positionMs: 10000,
        durationMs: 10000,
        generation: 1,
        completed: true,
      ));
      controller.pumpForTest(0.2);
      controller.pumpForTest(0.2);
      await _settle();

      expect(controller.state.queueIndex, 1, reason: 'Qt MusicPlayer 队列自动前进');
      expect(controller.state.song?.id, 's2');
      expect(controller.state.playingTrack?.id, 's2');
      expect(audio.calls, contains('prepare:https://file.test/s2.flac:2'));
      expect(
        controller.state.lyricTrackKey,
        'siren:s2',
        reason: '歌词文档身份随真实播放换到 s2，不残留 s1 的三行',
      );
      expect(controller.state.lyrics.length, 3);
    });

    test('歌词页开着时换曲：「播放队列」目录的高亮跟到新行，关掉歌词页不落到旧行', () async {
      // Qt 的 followPlayback 每次换曲都会重算 index 并 selectDirectory
      // （Qt/src/MusicDirectory.cpp:492-499）；基础版把这一步放在
      // _refreshPlaybackFolder 里，否则合成的播放队列目录会停在打开时的行。
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);
      await controller.boot();
      await _settle();
      await controller.playSong(controller.state.songs[0]);
      await _settle();
      await controller.selectSong(controller.state.songs[1]);
      await controller.openLyrics();

      expect(controller.state.directory?.key, 'playback:queue');
      expect(controller.state.directory?.index, 0, reason: '打开歌词页时正在播放第 0 行');
      expect(controller.state.phase, BasicPhase.lyrics);

      audio.emit(const BasicAudioState(
        playing: true,
        positionMs: 10000,
        durationMs: 10000,
        generation: 1,
        completed: true,
      ));
      controller.pumpForTest(0.2);
      controller.pumpForTest(0.2);
      await _settle();

      expect(controller.state.phase, BasicPhase.lyrics, reason: '换曲不关闭歌词页');
      expect(controller.state.song?.id, 's2');
      expect(controller.state.directory?.index, 1, reason: '高亮必须跟到正在播放的那一行');
      expect(controller.state.directory?.songs[1].id, 's2');
      expect(controller.state.lyricTrackKey, 'siren:s2');

      await controller.closeLyrics();
      expect(controller.state.phase, BasicPhase.detail);
      expect(controller.state.song?.id, 's2');
      expect(controller.state.directory?.index, 1, reason: '关掉歌词页看到的是新详情 + 新高亮');
    });
  });
}
