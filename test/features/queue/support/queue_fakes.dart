/// 队列测试替身：批量取歌端口、延迟响应、固定曲目构造。
library;

import 'dart:async';

import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/queue/queue.dart';

/// 构造一首合法歌曲；id 直接作为曲目 id。
Track makeTrack(
  String id, {
  MusicProvider provider = MusicProvider.netease,
  String title = '曲目',
  String artist = '歌手',
  int durationMs = 180000,
}) =>
    Track(
      provider: provider.wire,
      id: id,
      title: title,
      artist: artist,
      duration: Duration(milliseconds: durationMs),
    );

List<Track> makeTracks(Iterable<String> ids, {MusicProvider provider = MusicProvider.netease}) =>
    ids.map((id) => makeTrack(id, provider: provider)).toList(growable: false);

/// 可配置的批量取歌端口：记录每次批次、支持指定批次失败与延迟。
class FakeQueueTrackFetcher implements QueueTrackFetcher {
  FakeQueueTrackFetcher({
    this.omit = const <String>{},
    this.failOnCall,
    this.delay,
    this.onFetch,
  });

  /// 这些 id 视为「查无此歌」，不出现在返回结果里。
  final Set<String> omit;

  /// 第几次调用（从 1 开始）抛错；null 表示永不失败。
  final int? failOnCall;

  final Duration? delay;

  final Future<List<Track>> Function(List<String> ids, MusicProvider provider)? onFetch;

  final List<List<String>> calls = <List<String>>[];
  final List<MusicProvider> providers = <MusicProvider>[];

  @override
  Future<List<Track>> fetchTracks(
    List<String> ids, {
    MusicProvider provider = MusicProvider.netease,
  }) async {
    calls.add(List<String>.unmodifiable(ids));
    providers.add(provider);
    final currentDelay = delay;
    if (currentDelay != null) {
      await Future<void>.delayed(currentDelay);
    }
    if (failOnCall != null && calls.length == failOnCall) {
      throw const MusicFailure(
        kind: MusicFailureKind.network,
        message: '模拟队列补全失败',
        retryable: true,
      );
    }
    final custom = onFetch;
    if (custom != null) {
      return custom(ids, provider);
    }
    return ids
        .where((id) => !omit.contains(id))
        .map((id) => makeTrack(id, provider: provider))
        .toList(growable: false);
  }
}

/// 手动控制响应时机的端口，用于验证迟到响应隔离。
class CompleterQueueTrackFetcher implements QueueTrackFetcher {
  final List<List<String>> calls = <List<String>>[];
  final List<Completer<List<Track>>> completers = <Completer<List<Track>>>[];

  @override
  Future<List<Track>> fetchTracks(
    List<String> ids, {
    MusicProvider provider = MusicProvider.netease,
  }) {
    calls.add(List<String>.unmodifiable(ids));
    final completer = Completer<List<Track>>();
    completers.add(completer);
    return completer.future;
  }
}
