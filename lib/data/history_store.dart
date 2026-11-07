/// 播放历史与搜索历史；都按 JSON 数组持久化。
library;

import 'dart:convert';

import '../core/json.dart';
import '../domain/models/library_item.dart';
import 'key_value_store.dart';

class PlayHistoryStore {
  PlayHistoryStore(this._store);

  static const String key = 'play-history';
  static const int maxEntries = 200;
  static final RegExp _identifier = RegExp(r'^[a-zA-Z0-9_-]{1,80}$');

  final KeyValueStore _store;

  Future<List<Track>> load() async {
    final raw = await _store.read(key);
    if (raw == null || raw.isEmpty) {
      return const <Track>[];
    }
    try {
      final decoded = jsonDecode(raw);
      final result = <Track>[];
      final seen = <String>{};
      for (final entry in decoded is List ? decoded : const <Object?>[]) {
        final map = asJsonMap(entry);
        // 与 Qt MusicPlayer 的迁移校验一致：只接受 song，且 id 是安全标识符。
        if (map == null || asString(map['kind']) != 'song') {
          continue;
        }
        final id = asString(map['id']);
        if (!_identifier.hasMatch(id)) {
          continue;
        }
        final track = MediaItemCodec.track(entry);
        if (track != null && seen.add(track.key)) {
          result.add(track);
        }
      }
      return List<Track>.unmodifiable(result);
    } catch (_) {
      return const <Track>[];
    }
  }

  /// 新条目置顶；同 key 去重；最多 200 条，并清空 wiki/description 控制体积。
  Future<List<Track>> add(Track track) async {
    final current = await load();
    final compact = Track(
      provider: track.provider,
      id: track.id,
      title: track.title,
      artist: track.artist,
      artists: track.artists,
      creatorId: track.creatorId,
      albumId: track.albumId,
      album: track.album,
      cover: track.cover,
      date: track.date,
      duration: track.duration,
      trackCount: track.trackCount,
      extra: track.extra,
    );
    final next = <Track>[compact];
    for (final item in current) {
      if (item.key != compact.key) {
        next.add(item);
      }
      if (next.length >= maxEntries) {
        break;
      }
    }
    await _store.write(key, jsonEncode(next.map((item) => item.toJson()).toList()));
    return List<Track>.unmodifiable(next);
  }

  Future<void> clear() => _store.write(key, '[]');
}

class SearchHistoryStore {
  SearchHistoryStore(this._store);

  static const String key = 'search-history';
  static const int maxEntries = 20;

  final KeyValueStore _store;

  Future<List<String>> load() async {
    final raw = await _store.read(key);
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return List<String>.unmodifiable(decoded.whereType<String>());
      }
    } catch (_) {
      // 忽略损坏的历史。
    }
    return const <String>[];
  }

  Future<List<String>> add(String query) async {
    final value = query.trim();
    if (value.isEmpty) {
      return load();
    }
    final current = await load();
    final next = <String>[value];
    for (final item in current) {
      if (item != value && next.length < maxEntries) {
        next.add(item);
      }
    }
    await _store.write(key, jsonEncode(next));
    return List<String>.unmodifiable(next);
  }

  Future<void> clear() => _store.write(key, '[]');
}
