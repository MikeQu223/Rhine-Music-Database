/// 歌词测试替身与文档构造器。
library;

import 'dart:async';

import 'package:rhine_music_database/domain/domain.dart';
import 'package:rhine_music_database/features/lyrics/lyrics.dart';

class FakeLyricsRepository implements LyricsRepository {
  FakeLyricsRepository({this.document, this.failure});

  LyricDocument? document;
  Object? failure;
  int calls = 0;
  final List<String> trackIds = <String>[];
  final List<String?> sources = <String?>[];
  Future<LyricDocument?> Function(Track track, String? source)? onFetch;

  @override
  Future<LyricDocument?> fetch(Track track, {String? source}) {
    calls++;
    trackIds.add(track.id);
    sources.add(source);
    final handler = onFetch;
    if (handler != null) {
      return handler(track, source);
    }
    final error = failure;
    if (error != null) {
      return Future<LyricDocument?>.error(error);
    }
    return Future<LyricDocument?>.value(document);
  }
}

class DeferredLyricsRepository implements LyricsRepository {
  final List<String> trackIds = <String>[];
  final List<Completer<LyricDocument?>> completers =
      <Completer<LyricDocument?>>[];

  @override
  Future<LyricDocument?> fetch(Track track, {String? source}) {
    trackIds.add(track.id);
    final completer = Completer<LyricDocument?>();
    completers.add(completer);
    return completer.future;
  }
}

LyricLine makeLine(
  int startMs, {
  int? endMs,
  String text = '',
  String translation = '',
}) {
  return LyricLine(
    start: Duration(milliseconds: startMs),
    end: endMs == null ? null : Duration(milliseconds: endMs),
    text: text,
    translation: translation,
  );
}

LyricDocument makeDocument({
  String source = 'netease',
  int offsetMs = 0,
  List<LyricLine>? lines,
  String plainText = '',
}) {
  final entries = lines ?? const <LyricLine>[];
  return LyricDocument(
    source: source,
    timing: entries.isEmpty ? LyricsTiming.none : LyricsTiming.line,
    offset: Duration(milliseconds: offsetMs),
    lines: entries,
    plainText: plainText,
  );
}

LyricDocument simpleDocument({int offsetMs = 0}) {
  return makeDocument(
    offsetMs: offsetMs,
    lines: <LyricLine>[
      makeLine(0, text: '第一句'),
      makeLine(5000, text: '第二句', translation: 'second line'),
      makeLine(10000, text: '第三句'),
    ],
  );
}

Future<void> settleLyrics() => Future<void>.delayed(Duration.zero);
