/// 歌词文档模型，字段与 MusicBridge/lyrics-format.cjs 的 document 输出一致。
library;

import '../../core/json.dart';

enum LyricsTiming {
  none('none'),
  line('line'),
  word('word');

  const LyricsTiming(this.wire);

  final String wire;

  static LyricsTiming parse(Object? value) {
    for (final timing in LyricsTiming.values) {
      if (timing.wire == value) {
        return timing;
      }
    }
    return LyricsTiming.none;
  }
}

class LyricWord {
  const LyricWord({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;

  factory LyricWord.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    return LyricWord(
      start: Duration(milliseconds: asInt(map['startMs'])),
      end: Duration(milliseconds: asInt(map['endMs'])),
      text: asString(map['text']),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'startMs': start.inMilliseconds,
        'endMs': end.inMilliseconds,
        'text': text,
      };

  @override
  bool operator ==(Object other) =>
      other is LyricWord && other.start == start && other.end == end && other.text == text;

  @override
  int get hashCode => Object.hash(start, end, text);
}

class LyricLine {
  const LyricLine({
    required this.start,
    this.end,
    this.text = '',
    this.translation = '',
    this.words = const <LyricWord>[],
  });

  final Duration start;
  final Duration? end;
  final String text;
  final String translation;
  final List<LyricWord> words;

  factory LyricLine.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    final rawEnd = map['endMs'];
    final words = <LyricWord>[];
    for (final entry in asJsonList(map['words'])) {
      words.add(LyricWord.fromJson(entry));
    }
    return LyricLine(
      start: Duration(milliseconds: asInt(map['startMs'])),
      end: rawEnd == null ? null : Duration(milliseconds: asInt(rawEnd)),
      text: asString(map['text']),
      translation: asString(map['translation']),
      words: List<LyricWord>.unmodifiable(words),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'startMs': start.inMilliseconds,
        'endMs': end?.inMilliseconds,
        'text': text,
        'translation': translation,
        'words': words.map((word) => word.toJson()).toList(growable: false),
      };

  @override
  bool operator ==(Object other) =>
      other is LyricLine &&
      other.start == start &&
      other.end == end &&
      other.text == text &&
      other.translation == translation &&
      deepEquals(other.words, words);

  @override
  int get hashCode => Object.hash(start, end, text, translation, deepHash(words));
}

class LyricDocument {
  const LyricDocument({
    this.version = 1,
    required this.source,
    this.timing = LyricsTiming.none,
    this.offset = Duration.zero,
    this.lines = const <LyricLine>[],
    this.plainText = '',
  });

  final int version;
  final String source;
  final LyricsTiming timing;
  final Duration offset;
  final List<LyricLine> lines;
  final String plainText;

  /// 与 Qt 一致：歌词偏移只允许 ±10 秒。
  static const Duration maxOffset = Duration(seconds: 10);

  static const int schemaVersion = 1;

  factory LyricDocument.empty(String source) =>
      LyricDocument(source: source, plainText: '');

  factory LyricDocument.fromJson(Object? value) {
    final map = asJsonMap(value);
    if (map == null) {
      return LyricDocument.empty('');
    }
    final lines = <LyricLine>[];
    for (final entry in asJsonList(map['lines'])) {
      lines.add(LyricLine.fromJson(entry));
    }
    return LyricDocument(
      version: asInt(map['version'], schemaVersion),
      source: asString(map['source']),
      timing: LyricsTiming.parse(map['timing']),
      offset: _clampOffset(Duration(milliseconds: asInt(map['offsetMs']))),
      lines: List<LyricLine>.unmodifiable(lines),
      plainText: asString(map['plainText']),
    );
  }

  bool get isEmpty => lines.isEmpty && plainText.isEmpty;

  bool get hasTiming => timing != LyricsTiming.none && lines.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
        'version': version,
        'source': source,
        'timing': timing.wire,
        'offsetMs': offset.inMilliseconds,
        'lines': lines.map((line) => line.toJson()).toList(growable: false),
        'plainText': plainText,
      };

  LyricDocument withOffset(Duration value) =>
      LyricDocument(
        version: version,
        source: source,
        timing: timing,
        offset: _clampOffset(value),
        lines: lines,
        plainText: plainText,
      );

  /// 当前应高亮的行；偏移叠加后早于第一行返回 null。
  int? lineIndexAt(Duration position) {
    if (lines.isEmpty) {
      return null;
    }
    // 正向偏移与 Qt 一致：position + documentOffset，正值让歌词整体后移。
    final target = position + offset;
    var index = -1;
    for (var cursor = 0; cursor < lines.length; cursor++) {
      if (lines[cursor].start <= target) {
        index = cursor;
      } else {
        break;
      }
    }
    return index < 0 ? null : index;
  }

  static Duration _clampOffset(Duration value) {
    if (value < -maxOffset) {
      return -maxOffset;
    }
    if (value > maxOffset) {
      return maxOffset;
    }
    return value;
  }

  @override
  bool operator ==(Object other) =>
      other is LyricDocument &&
      other.version == version &&
      other.source == source &&
      other.timing == timing &&
      other.offset == offset &&
      deepEquals(other.lines, lines) &&
      other.plainText == plainText;

  @override
  int get hashCode => Object.hash(version, source, timing, offset, deepHash(lines), plainText);
}
