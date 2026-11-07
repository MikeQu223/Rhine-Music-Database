/// 播放历史写入接口：与 Qt 的 play-history 偏好对齐。
///
/// 语义：新写入的歌曲置顶、按 identity 去重、最多 200 条、清洗 wiki/description，
/// 只接受 id 为 [a-zA-Z0-9_-]{1,80} 的歌曲，避免脏数据进入持久层。
library;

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
    final result = <Track>[];
    final seen = <String>{};
    for (final entry in decoded) {
      final track = _sanitize(entry);
      if (track == null) {
        continue;
      }
      if (!seen.add(track.key)) {
        continue;
      }
      result.add(track);
      if (result.length >= limit) {
        break;
      }
    }
    return List<Track>.unmodifiable(result);
  }

  /// 记录一次播放：置顶、去重、截断到 [limit]，返回写入后的历史。
  @override
  Future<List<Track>> record(Track track) async {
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
    await write(result);
    return List<Track>.unmodifiable(result);
  }

  @override
  Future<void> clear() => write(const <Track>[]);

  @override
  Future<void> write(List<Track> tracks) async {
    final payload = jsonEncode(
      tracks.map((track) => track.toJson()).toList(growable: false),
    );
    await preferences.setString(storageKey, payload);
  }

  Track? _sanitize(Object? value) {
    final map = asJsonMap(value);
    if (map != null) {
      final kind = asString(map['kind']);
      if (kind.isNotEmpty && kind != MediaKind.song.wire) {
        return null;
      }
    }
    final track = MediaItemCodec.track(value);
    if (track == null || !track.isSong) {
      return null;
    }
    if (!_idPattern.hasMatch(track.id)) {
      return null;
    }
    return track.copyWith(wiki: '', description: '');
  }
}
