/// BASIC-89 lane A · BasicController 测试（唯一 authority / 歌词跟随 / 真实进度）。
///
/// 本文件**只编写、不执行**：RED/GREEN 均未运行（禁令：禁 dart test / flutter test / analyze /
/// format / pub get / 构建 / 设备运行）。
///
/// 审查要点（协调者 seq5 裁决）：
///  - 3a：ticker 由 boot()/retry() 共用的一次性启动拉起（只许一份，RUNTIME-93 C2）、dispose() 必 cancel；LyricsController 未建时 _pump 不做歌词调用。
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
  ///
  /// 返回 null = 这条路径不接管，落回下面的默认真形状实现：
  /// RUNTIME-93 C3 的迟到 songDetail 测试只拦 /api/song/*，其余照常。
  Future<SirenHttpResult>? Function(Uri uri)? override;

  final List<Uri> calls = <Uri>[];

  Future<SirenHttpResult> handle(Uri uri) async {
    calls.add(uri);
    final Future<SirenHttpResult>? Function(Uri uri)? custom = override;
    if (custom != null) {
      final Future<SirenHttpResult>? hit = custom(uri);
      if (hit != null) {
        return hit;
      }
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

  // ---------------------------------------------------------------------------
  // RUNTIME-93 · C1 四态 / C2 ticker 幂等 / C3 过期与错误诚实
  // ---------------------------------------------------------------------------

  group('RUNTIME-93 C2 · retry 在 boot 之前也必须拉起唯一 ticker', () {
    test('从未调用 boot，直接 retry：曲库能读到，且 ticker 恰好起了一次', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      // 构造刻意不启动（Lane U 负责在 App 启动时调 boot）。
      expect(controller.tickerStarts, 0, reason: '构造函数不许自己起轮询');
      expect(controller.tickerActive, isFalse);

      await controller.retry();
      await _settle();

      expect(controller.tickerStarts, 1, reason: 'retry 必须先 _ensureStarted，否则进度/歌词永不刷新');
      expect(controller.tickerActive, isTrue);
      expect(controller.state.catalogLoaded, isTrue);
      expect(controller.state.phase, BasicPhase.library);
      expect(controller.state.error, '');
      expect(controller.state.status, '已加载塞壬唱片曲库：3 首 / 2 张专辑');
    });

    test('失败后 retry-boot-retry 反复调用，ticker 仍只有一份（幂等）', () async {
      final _Server server = _Server()..songsStatus = 500;
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.retry();
      await _settle();
      expect(controller.state.catalogLoaded, isFalse);
      expect(controller.state.status, '塞壬唱片曲库读取失败：塞壬唱片请求失败（HTTP 500）');
      expect(controller.tickerStarts, 1);

      server.songsStatus = 200;
      await controller.boot();
      await _settle();
      expect(controller.state.catalogLoaded, isTrue, reason: 'boot 在失败态下必须补一次真实读取');
      expect(controller.tickerStarts, 1, reason: 'boot 不许第二次建 Timer');

      await controller.retry();
      await controller.boot();
      await _settle();
      expect(controller.tickerStarts, 1, reason: '任何启动路径都只有一个 100ms Timer');
      expect(controller.tickerActive, isTrue);
    });

    test('dispose 取消 ticker（不留 100ms 轮询）', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);

      await controller.boot();
      await _settle();
      expect(controller.tickerActive, isTrue);

      controller.dispose();
      expect(controller.tickerActive, isFalse, reason: 'dispose 必 cancel（Qt 的析构同义）');
      expect(controller.tickerStarts, 1);
    });
  });

  group('RUNTIME-93 C1 · 曲库四态：为空不是出错', () {
    test('成功但为空：catalogEmpty 为真、error 为空、catalogLoaded 为真', () async {
      final _Server server = _Server()..emptyCatalog = true;
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.boot();
      await _settle();

      expect(controller.state.catalogLoaded, isTrue);
      expect(controller.state.loading, isFalse);
      expect(controller.state.error, '', reason: '空列表走成功通道，不许写 error');
      expect(controller.state.status, '已加载塞壬唱片曲库：0 首 / 0 张专辑');
      expect(controller.state.songs, isEmpty);
      expect(controller.state.albums, isEmpty);
      expect(controller.catalogEmpty, isTrue, reason: 'UI 靠它区分空态与失败页');
    });

    test('有内容时 catalogEmpty 为假', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.boot();
      await _settle();

      expect(controller.catalogEmpty, isFalse);
    });

    test('格式无效：error 上屏、catalogLoaded 为假，且不冒充空态', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      // 只让 /api/songs 回错形状，/api/albums 正常——保证报错文案来自 /api/songs 而不是竞态。
      server.override = (Uri uri) {
        if (uri.path == '/api/songs') {
          return Future<SirenHttpResult>.value(
            _json(<String, Object?>{'code': 0, 'data': <String, Object?>{'nope': 1}}),
          );
        }
        if (uri.path == '/api/albums') {
          return Future<SirenHttpResult>.value(
            _json(<String, Object?>{'code': 0, 'data': <Object?>[]}),
          );
        }
        return null;
      };

      await controller.boot();
      await _settle();

      expect(controller.state.catalogLoaded, isFalse);
      expect(controller.state.error, '塞壬唱片响应格式无效：/api/songs 的 data 不是数组');
      expect(
        controller.state.status,
        '塞壬唱片曲库读取失败：塞壬唱片响应格式无效：/api/songs 的 data 不是数组',
      );
      expect(controller.catalogEmpty, isFalse, reason: '失败态不许被 UI 当成"上游为空"');
    });

    test('code 非 0：按 siren.mjs:105 文案上屏，不落成空曲库', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      server.override = (Uri uri) => Future<SirenHttpResult>.value(
            _json(<String, Object?>{'code': 1001, 'msg': '服务繁忙'}),
          );

      await controller.boot();
      await _settle();

      expect(controller.state.catalogLoaded, isFalse);
      expect(controller.state.error, '塞壬唱片返回 1001：服务繁忙');
      expect(controller.state.status, '塞壬唱片曲库读取失败：塞壬唱片返回 1001：服务繁忙');
    });

    test('读取失败后搜索不清空 error（review F1：敲键盘不许把失败擦成"尚未加载"）', () async {
      final _Server server = _Server()..songsStatus = 500;
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.boot();
      await _settle();
      expect(controller.state.error, '塞壬唱片请求失败（HTTP 500）');

      await controller.setQuery('siren');
      await _settle();

      expect(
        controller.state.error,
        '塞壬唱片请求失败（HTTP 500）',
        reason: '失败原因必须留在屏上，不能被一次输入清空',
      );
      expect(controller.state.status, '塞壬唱片曲库读取失败：塞壬唱片请求失败（HTTP 500）');
      expect(controller.catalogEmpty, isFalse, reason: '失败态不是空曲库');

      // 对照：还没开始读（新控制器、boot 之前）搜索仍写「尚未加载」，不报错。
      final BasicController fresh = _controller(_Server(), _FakeAudio());
      addTearDown(fresh.dispose);
      await fresh.setQuery('siren');
      await _settle();
      expect(fresh.state.status, sirenLibraryUnloadedStatus);
      expect(fresh.state.error, '');
    });
  });

  group('RUNTIME-93 C3 · 过期响应与错误诚实', () {
    test('迟到的旧 songDetail 不许启动旧音源（同一首歌连点两次）', () async {
      final _Server server = _Server();
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.boot();
      await _settle();

      final List<Completer<SirenHttpResult>> detailGates = <Completer<SirenHttpResult>>[];
      server.override = (Uri uri) {
        if (uri.path.startsWith('/api/song/')) {
          final Completer<SirenHttpResult> gate = Completer<SirenHttpResult>();
          detailGates.add(gate);
          return gate.future;
        }
        return null; // .lrc 走默认真实现
      };

      final SirenSong song = controller.state.songs.firstWhere((SirenSong item) => item.id == 's1');
      unawaited(controller.openSong(song));
      await _settle();
      unawaited(controller.openSong(song));
      await _settle();
      expect(detailGates.length, 2, reason: '两次播放各自 fresh 读一次详情（siren.mjs:293-296）');

      // 第一代的详情迟到：它的 generation 已被第二次 play 淘汰。
      detailGates[0].complete(_json(<String, Object?>{'code': 0, 'data': <String, Object?>{
        'name': 'Song s1 (stale)',
        'sourceUrl': 'https://file.test/stale.flac',
        'lyricUrl': 'https://file.test/s1.lrc',
      }}));
      await _settle();

      expect(
        audio.calls.where((String call) => call.startsWith('prepare:')).toList(),
        isEmpty,
        reason: '过期的 songDetail 不许把旧直链送进音源',
      );
      expect(controller.state.error, '');

      detailGates[1].complete(_json(<String, Object?>{'code': 0, 'data': <String, Object?>{
        'name': 'Song s1',
        'sourceUrl': 'https://file.test/s1.flac',
        'lyricUrl': 'https://file.test/s1.lrc',
      }}));
      await _settle();

      expect(
        audio.calls.where((String call) => call.startsWith('prepare:')).toList(),
        <String>['prepare:https://file.test/s1.flac:2'],
        reason: '只有最新一代的直链能进音源',
      );
      expect(audio.calls, contains('play:2'));
    });

    test('歌词失败不阻塞播放：prepare/play 已下发，歌词只标记 empty', () async {
      final _Server server = _Server()..lyricStatus = 500;
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.boot();
      await _settle();

      final SirenSong song = controller.state.songs.firstWhere((SirenSong item) => item.id == 's1');
      await controller.openSong(song);
      await _settle();

      expect(
        audio.calls.where((String call) => call.startsWith('prepare:')).toList(),
        <String>['prepare:https://file.test/s1.flac:1'],
        reason: '歌词 500 不许挡住音源准备',
      );
      expect(audio.calls, contains('play:1'));
      expect(controller.state.lyricStatus, 'empty');
      expect(controller.state.lyricMessage, '塞壬唱片资源请求失败（HTTP 500）');
      expect(controller.state.playbackError, '', reason: '歌词失败不是播放失败');
    });

    test('曲库失败后 error 不被随后的空曲库"清洗"成无错', () async {
      final _Server server = _Server()..songsStatus = 500;
      final _FakeAudio audio = _FakeAudio();
      final BasicController controller = _controller(server, audio);
      addTearDown(controller.dispose);

      await controller.boot();
      await _settle();
      expect(controller.state.error, '塞壬唱片请求失败（HTTP 500）');

      // 上游恢复但真的没有内容：这时 error 才该被清空，且状态是空而不是错。
      server.songsStatus = 200;
      server.emptyCatalog = true;
      await controller.retry();
      await _settle();

      expect(controller.state.error, '');
      expect(controller.state.catalogLoaded, isTrue);
      expect(controller.catalogEmpty, isTrue);
      expect(controller.state.status, '已加载塞壬唱片曲库：0 首 / 0 张专辑');
    });
  });
}
