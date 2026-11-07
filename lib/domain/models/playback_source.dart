/// 播放地址模型；字段与各平台 playback operation 的返回一致。
library;

import '../../core/json.dart';

class PlaybackSource {
  const PlaybackSource({
    required this.url,
    this.size = 0,
    this.bitRate = 0,
    this.extension = '',
    this.sampleRate = 0,
    this.bitDepth = 0,
    this.qualityFallback = '',
    this.raw = const <String, Object?>{},
  });

  final String url;
  final int size;
  final int bitRate;
  final String extension;
  final int sampleRate;
  final int bitDepth;

  /// 平台降级时给出的实际音质说明（如「标准」「无损」）。
  final String qualityFallback;
  final Map<String, Object?> raw;

  bool get isPlayable => url.startsWith('http://') || url.startsWith('https://');

  factory PlaybackSource.fromJson(Object? value) {
    final map = asJsonMap(value) ?? const <String, Object?>{};
    return PlaybackSource(
      url: asString(map['url']),
      size: asInt(map['size']),
      bitRate: asInt(map['br']),
      extension: asString(map['extName']),
      sampleRate: asInt(map['sampleRate']),
      bitDepth: asInt(map['bitDepth']),
      qualityFallback: asString(map['qualityFallback']),
      raw: Map<String, Object?>.unmodifiable(map),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PlaybackSource &&
      other.url == url &&
      other.size == size &&
      other.bitRate == bitRate &&
      other.extension == extension &&
      other.sampleRate == sampleRate &&
      other.bitDepth == bitDepth &&
      other.qualityFallback == qualityFallback;

  @override
  int get hashCode => Object.hash(
        url,
        size,
        bitRate,
        extension,
        sampleRate,
        bitDepth,
        qualityFallback,
      );
}
