/// 播放历史写入接口：与 Qt 的 play-history 偏好对齐。
///
/// 语义：新写入的歌曲置顶、按 identity 去重、最多 200 条、清洗 wiki/description，
/// 只接受 id 为 [a-zA-Z0-9_-]{1,80} 的歌曲，避免脏数据进入持久层。
library;

import 'dart:async';
import 'dart:convert';

import '../../core/json.dart';
import '../../domain/domain.dart';
import '../playback/preferences_store.dart';

/// 历史存储端口，便于替换为真实偏好或数据库实现。
abstract interface class PlaybackHistoryStore {
  List<Track> read();

  Future<void> write(List<Track> tracks);

  Future<List<Track>> record(Track track);

  Future<void> clear();
}

/// JSON 字符串实现：偏好值为 Track JSON 数组，键名与 Qt 相同。
class JsonPlaybackHistoryStore implements PlaybackHistoryStore {
  JsonPlaybackHistoryStore(this.preferences);

  /// 与 Qt 的偏好键一致。
  static const String storageKey = 'play-history';

  /// 与 Qt 的历史上限一致。
  static const int limit = 200;

  static final RegExp _idPattern = RegExp(r'^[a-zA-Z0-9_-]{1,80}$');

  final PreferencesStore preferences;

  /// 串行化写链：每次写入接在上一次之后，避免读-改-写交错丢记录。
  Future<void> _tail = Future<void>.value();

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  @override
  List<Track> read() {
    final raw = preferences.getString(storageKey);
    if (raw == null || raw.isEmpty) {
      return const <Track>[];
    }
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const <Track>[];
    }
    if (decoded is! List) {
      return const <Track>[];
    }
    return List<Track>.unmodifiable(_sanitizeAll(decoded));
  }

  /// 记录一次播放：置顶、去重、截断到 [limit]，返回写入后的历史。
  @override
  Future<List<Track>> record(Track track) => _enqueue(() async {
        final valid = _sanitize(track);
        if (valid == null) {
          return read();
        }
        final result = <Track>[valid];
        for (final item in read()) {
          if (item.key == valid.key) {
            continue;
          }
          result.add(item);
          if (result.length >= limit) {
            break;
          }
        }
        await _persist(result);
        return List<Track>.unmodifiable(result);
      });

  @override
  Future<void> clear() => _enqueue(() => _persist(const <Track>[]));

  @override
  Future<void> write(List<Track> tracks) {
    // 在调用点物化：延迟到队列回合再遍历会被调用方的后续修改影响。
    final cleaned = _sanitizeAll(tracks);
    return _enqueue(() => _persist(cleaned));
  }

  Future<void> _persist(List<Track> tracks) async {
    final payload = jsonEncode(
      tracks.map((track) => track.toJson()).toList(growable: false),
    );
    await preferences.setString(storageKey, payload);
  }

  List<Track> _sanitizeAll(Iterable<Object?> values) {
    final result = <Track>[];
    final seen = <String>{};
    for (final value in values) {
      final track = _sanitize(value);
      if (track == null || !seen.add(track.key)) {
        continue;
      }
      result.add(track);
      if (result.length >= limit) {
        break;
      }
    }
    return result;
  }

  Track? _sanitize(Object? value) {
    // 接受 Track/MediaItem 与 JSON：codec 只吃 Map，不能直接喂对象。
    final Track? track;
    if (value is Track) {
      track = value;
    } else if (value is MediaItem) {
      track = value.isSong ? Track.fromItem(value) : null;
    } else {
      final map = asJsonMap(value);
      if (map != null) {
        final kind = asString(map['kind']);
        if (kind.isNotEmpty && kind != MediaKind.song.wire) {
          return null;
        }
      }
      track = MediaItemCodec.track(value);
    }
    if (track == null || !track.isSong) {
      return null;
    }
    if (!_idPattern.hasMatch(track.id)) {
      return null;
    }
    return track.copyWith(wiki: '', description: '');
  }
}
