/// LRC/YRC/KRC 文本解析与歌词文档归一化。
///
/// 语义对齐 MusicBridge/lyrics-format.cjs：多时间标签展开、稳定排序、【】翻译、
/// 署名过滤、±10 秒 offset 与纯文本退化。真实抓取仍由仓库层负责，这里只处理
/// 已解码文本，便于本地文件与测试注入；归一化用于兜底外部来源的脏文档。
library;

import '../../domain/domain.dart';
import 'lyrics_repository.dart';

const int _maxContentLength = 1000000;
const int _maxLines = 5000;
const int _translationToleranceMs = 700;
const int _maxTimestampMs = 86400000;

/// 非负整数解析：越界或脏数据返回 null，避免 int.parse 抛 FormatException。
int? _boundedInt(String? raw, {int max = _maxTimestampMs}) {
  final value = int.tryParse(raw ?? '');
  if (value == null || value < 0 || value > max) {
    return null;
  }
  return value;
}

/// 已解码歌词文本的格式。
enum LyricTextFormat {
  /// 标准 LRC：[mm:ss.xxx]正文。
  lrc,

  /// 网易云 YRC：[行起点,行时长](词起点,词时长,0)词，词起点为绝对时间。
  yrc,

  /// 酷狗 KRC：[行起点,行时长]<词起点,词时长,0>词，词起点相对行起点。
  krc,
}

/// 把已解码文本解析为 M1 的 [LyricDocument]。
///
/// [translation] 是独立翻译文本（QQ/网易云附属歌词），按 700ms 容差对齐；
/// 行内【译文】也受支持。[title]/[artist] 用于识别「歌名 - 歌手」署名行。
LyricDocument parseLyricsText(
  String input, {
  String source = 'local',
  LyricTextFormat format = LyricTextFormat.lrc,
  String title = '',
  String artist = '',
  String translation = '',
  String? original,
}) {
  final content = _cleanText(input);
  // YRC/KRC 的 word 正文与 LRC 原文是两份文本：词级行从 content 解析，
  // 标签、纯文本退化和 LRC 兜底从 original 解析（对齐 MusicBridge）。
  final originalText = _cleanText(original ?? input);
  final wordLines = format == LyricTextFormat.lrc
      ? const <LyricLine>[]
      : _parseWordLines(content, format);
  final tagText = wordLines.isNotEmpty ? content : originalText;
  final tags = _parseTags(tagText);
  var lines = wordLines.isNotEmpty ? wordLines : _parseLrc(originalText);
  lines = _attachTranslation(lines, translation);
  lines = lines
      .where((line) => !_isCreditLine(line, tags, title, artist))
      .toList(growable: false);

  final ordered = _stableSort(lines);
  final limited = ordered.length > _maxLines
      ? ordered.sublist(0, _maxLines)
      : ordered;
  final offsetMs = _parseOffset(tags['offset']);
  final hasContent = limited.any(_hasContent);
  final timed = hasContent &&
      limited.map((line) => line.start.inMilliseconds).toSet().length > 1;
  final lyricsTiming = !timed
      ? LyricsTiming.none
      : wordLines.isNotEmpty
          ? LyricsTiming.word
          : LyricsTiming.line;

  return LyricDocument(
    source: source,
    timing: lyricsTiming,
    offset: Duration(milliseconds: offsetMs),
    lines: timed ? limited : const <LyricLine>[],
    plainText: timed ? '' : _plainText(originalText),
  );
}

/// 归一化外部来源的歌词文档：排序、去重、过滤坏行/坏词、夹取偏移。
///
/// 只修复结构，不改写文本；[source] 非空时用于覆盖来源标记。
LyricDocument normalizeLyricDocument(LyricDocument document, {String? source}) {
  final sorted = _stableSort(
    document.lines.where((line) => !line.start.isNegative).toList(growable: false),
  );
  final lines = <LyricLine>[];
  final seen = <String>{};
  for (final line in sorted) {
    final key = line.start.inMilliseconds.toString() + '\u0000' + line.text;
    if (!seen.add(key)) {
      continue;
    }
    final rawEnd = line.end;
    final end = rawEnd == null || rawEnd < line.start ? null : rawEnd;
    final words = <LyricWord>[];
    for (final word in line.words) {
      if (word.text.isEmpty || word.start.isNegative || word.end < word.start) {
        continue;
      }
      words.add(word);
    }
    words.sort((left, right) => left.start.compareTo(right.start));
    lines.add(LyricLine(
      start: line.start,
      end: end,
      text: line.text,
      translation: line.translation,
      words: List<LyricWord>.unmodifiable(words),
    ));
    if (lines.length >= _maxLines) {
      break;
    }
  }

  var timing = document.timing;
  if (lines.isEmpty) {
    timing = LyricsTiming.none;
  } else if (timing == LyricsTiming.none) {
    timing = lines.any((line) => line.words.isNotEmpty)
        ? LyricsTiming.word
        : LyricsTiming.line;
  } else if (timing == LyricsTiming.word &&
      !lines.any((line) => line.words.isNotEmpty)) {
    timing = LyricsTiming.line;
  }

  final maxOffset = LyricDocument.maxOffset.inMilliseconds;
  final offsetMs = document.offset.inMilliseconds;
  final safeOffset = offsetMs.clamp(-maxOffset, maxOffset);
  return LyricDocument(
    version: LyricDocument.schemaVersion,
    source: source ?? document.source,
    timing: timing,
    offset: Duration(milliseconds: safeOffset),
    lines: List<LyricLine>.unmodifiable(lines),
    plainText: document.plainText,
  );
}

/// 在仓库层外包一层归一化，避免脏文档直接进入同步状态机。
class NormalizingLyricsRepository implements LyricsRepository {
  NormalizingLyricsRepository(this._inner);

  final LyricsRepository _inner;

  @override
  Future<LyricDocument?> fetch(Track track, {String? source}) async {
    final document = await _inner.fetch(track, source: source);
    if (document == null) {
      return null;
    }
    return normalizeLyricDocument(document, source: source);
  }
}

String _cleanText(String value) {
  var text = value
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAllMapped(
        RegExp(r'&#(x[0-9a-f]+|\d+);', caseSensitive: false),
        (match) {
          final code = match.group(1)!;
          final point = code.toLowerCase().startsWith('x')
              ? int.tryParse(code.substring(1), radix: 16)
              : int.tryParse(code);
          if (point == null || point < 0 || point > 0x10ffff) {
            return match.group(0)!;
          }
          return String.fromCharCode(point);
        },
      )
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'\r\n?'), '\n');
  if (text.startsWith('\uFEFF')) {
    text = text.substring(1);
  }
  if (text.length > _maxContentLength) {
    text = text.substring(0, _maxContentLength);
    final lastBreak = text.lastIndexOf('\n');
    if (lastBreak > 0) {
      text = text.substring(0, lastBreak);
    } else if (text.isNotEmpty && text.codeUnitAt(text.length - 1) >= 0xd800 &&
        text.codeUnitAt(text.length - 1) <= 0xdbff) {
      text = text.substring(0, text.length - 1);
    }
  }
  return text;
}

Map<String, String> _parseTags(String content) {
  final tags = <String, String>{};
  for (final match in RegExp(
    r'^\s*\[([a-z]+):([^\]\n]*)\]\s*$',
    caseSensitive: false,
    multiLine: true,
  ).allMatches(content)) {
    tags.putIfAbsent(match.group(1)!.toLowerCase(), () => match.group(2)!.trim());
  }
  return tags;
}

List<LyricLine> _parseLrc(String content) {
  final lines = <LyricLine>[];
  final rowPattern = RegExp(r'^\s*((?:\[[-+]?\d+:\d+(?:[.:]\d+)?\])+)(.*)$');
  final stampPattern = RegExp(r'\[([-+]?\d+):(\d+)(?:[.:](\d+))?\]');
  final translationPattern = RegExp(r'【(.*)】$');
  for (final row in content.split('\n')) {
    final match = rowPattern.firstMatch(row);
    if (match == null) {
      continue;
    }
    final rest = match.group(2) ?? '';
    final translation = translationPattern.firstMatch(rest)?.group(1) ?? '';
    final text = rest.replaceFirst(RegExp(r'【.*】$'), '').trim();
    for (final stamp in stampPattern.allMatches(match.group(1)!)) {
      final minutes = int.tryParse(stamp.group(1)!);
      final seconds = int.tryParse(stamp.group(2)!);
      if (minutes == null || seconds == null) {
        continue;
      }
      if (minutes.abs() > 100000 || seconds.abs() > 100000) {
        continue;
      }
      final fraction = stamp.group(3) ?? '0';
      final startMs = ((minutes * 60 + seconds) * 1000 +
              double.parse('0.$fraction') * 1000)
          .round();
      if (startMs.abs() > _maxTimestampMs) {
        continue;
      }
      lines.add(LyricLine(
        start: Duration(milliseconds: startMs),
        text: text,
        translation: translation,
      ));
    }
  }
  return _stableSort(lines);
}

List<LyricLine> _parseWordLines(String content, LyricTextFormat format) {
  final lines = <LyricLine>[];
  final rowPattern = RegExp(r'^\s*\[(\d+),(\d+)\](.*)$');
  final tokenPattern = format == LyricTextFormat.krc
      ? RegExp(r'<(\d+),(\d+),\d+>([^<]*)')
      : RegExp(r'\((\d+),(\d+),\d+\)([^()]*)');
  for (final row in content.split('\n')) {
    final match = rowPattern.firstMatch(row);
    if (match == null) {
      continue;
    }
    final startMs = _boundedInt(match.group(1));
    final durationMs = _boundedInt(match.group(2));
    if (startMs == null || durationMs == null) {
      continue;
    }
    final words = <LyricWord>[];
    for (final token in tokenPattern.allMatches(match.group(3)!)) {
      final text = token.group(3)!;
      if (text.isEmpty) {
        continue;
      }
      final rawStart = _boundedInt(token.group(1));
      final wordDuration = _boundedInt(token.group(2));
      if (rawStart == null || wordDuration == null) {
        continue;
      }
      final wordStart =
          rawStart + (format == LyricTextFormat.krc ? startMs : 0);
      words.add(LyricWord(
        start: Duration(milliseconds: wordStart),
        end: Duration(milliseconds: wordStart + wordDuration),
        text: text,
      ));
    }
    if (words.isEmpty) {
      continue;
    }
    lines.add(LyricLine(
      start: Duration(milliseconds: startMs),
      end: Duration(milliseconds: startMs + durationMs),
      text: words.map((word) => word.text).join().trim(),
      words: List<LyricWord>.unmodifiable(words),
    ));
  }
  return _stableSort(lines);
}

List<LyricLine> _attachTranslation(
  List<LyricLine> lines,
  String translation,
) {
  if (translation.trim().isEmpty || lines.isEmpty) {
    return lines;
  }
  final translated = _parseLrc(_cleanText(translation));
  final candidates = translated.length > _maxLines
      ? translated.sublist(0, _maxLines)
      : translated;
  if (candidates.isEmpty) {
    return lines;
  }
  return [
    for (final line in lines) _translatedLine(line, candidates),
  ];
}

LyricLine _translatedLine(LyricLine line, List<LyricLine> translated) {
  if (line.text.isEmpty) {
    return line;
  }
  LyricLine? closest;
  var distance = _translationToleranceMs;
  for (final candidate in translated) {
    if (candidate.text.isEmpty) {
      continue;
    }
    final delta = (line.start - candidate.start).inMilliseconds.abs();
    if (delta < distance) {
      closest = candidate;
      distance = delta;
      if (distance == 0) {
        break;
      }
    }
  }
  if (closest == null) {
    return line;
  }
  return LyricLine(
    start: line.start,
    end: line.end,
    text: line.text,
    translation: closest.text,
    words: line.words,
  );
}

bool _isCreditLine(
  LyricLine line,
  Map<String, String> tags,
  String title,
  String artist,
) {
  final text = line.text.trim();
  final role = RegExp(
    r'^(作词|作曲|编曲|制谱|演唱|制作人|录音棚|录音师|混音师|母带制作|民谣吉他|电吉他|手风琴|第一小提琴|第二小提琴|中提琴|大提琴|词|曲|lyrics by|composed by|written by|produced by|arranged by)(?:\s+[^:：]+)?\s*[:：]',
    caseSensitive: false,
  );
  if (role.hasMatch(text)) {
    return true;
  }
  final resolvedTitle = tags['ti']?.trim().isNotEmpty == true
      ? tags['ti']!.trim()
      : title.trim();
  final resolvedArtist = tags['ar']?.trim().isNotEmpty == true
      ? tags['ar']!.trim()
      : artist.trim();
  return resolvedTitle.isNotEmpty &&
      resolvedArtist.isNotEmpty &&
      text == '$resolvedTitle - $resolvedArtist';
}

bool _hasContent(LyricLine line) {
  final text = line.text;
  if (text.isEmpty) {
    return false;
  }
  if (RegExp(r'^(作词|作曲|编曲|制作人|演唱|混音|录音)\s*[:：]').hasMatch(text)) {
    return false;
  }
  return !RegExp(r'^(纯音乐|此歌曲为没有填词的纯音乐)').hasMatch(text);
}

int _parseOffset(String? raw) {
  final value = double.tryParse(raw?.trim() ?? '');
  if (value == null || !value.isFinite || value.abs() > 10000) {
    return 0;
  }
  return value.round();
}

String _plainText(String content) {
  return content
      .replaceAll(RegExp(r'^\s*\{"t":\d+,"c":.*$', multiLine: true), '')
      .replaceAll(
        RegExp(r'^\[[a-z]+:.*\]\s*$', caseSensitive: false, multiLine: true),
        '',
      )
      .replaceAll(RegExp(r'\[[^\]\n]+\]'), '')
      .trim();
}

/// 稳定排序：Dart 的 List.sort 不保证稳定，用原始下标兜底。
List<LyricLine> _stableSort(List<LyricLine> lines) {
  final indexed = lines.indexed.toList(growable: false)
    ..sort((left, right) {
      final byStart = left.$2.start.compareTo(right.$2.start);
      return byStart != 0 ? byStart : left.$1.compareTo(right.$1);
    });
  return [for (final entry in indexed) entry.$2];
}
